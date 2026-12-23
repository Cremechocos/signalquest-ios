import SwiftUI

/// Sentinelle — l'état de la connexion fixe, vu depuis la sonde serveur.
///
/// Trois niveaux, du plus général au plus précis :
///
///  1. l'ACCUEIL liste les box surveillées — sauf s'il n'y en a qu'une, auquel
///     cas sa page EST l'accueil : une liste à un seul élément n'est qu'un écran
///     de plus à traverser ;
///  2. la page d'une BOX répond à « est-ce que ma connexion est tombée », et
///     surtout montre CHACUNE de ses adresses avec son état propre ;
///  3. la page d'une ADRESSE dit « quel maillon », « depuis quand » et « qu'est-ce
///     que j'oppose à mon opérateur », pour cette famille seulement.
///
/// Ce découpage n'est pas un rangement : en IPv6 il n'y a pas de NAT, donc une
/// box peut répondre parfaitement en IPv4 pendant que son IPv6 est morte.
/// Fondues dans une moyenne unique, ces pannes-là restent invisibles.
@MainActor
final class SentinelleViewModel: ObservableObject {
    @Published private(set) var targets: [SentinelleTarget] = []
    @Published private(set) var incidents: [String: [SentinelleIncident]] = [:]
    /// Coupures comptées par le serveur, par box : la liste `incidents` est plafonnée.
    @Published private(set) var outageCounts: [String: Int] = [:]
    @Published private(set) var points: [String: [SentinelleSeriesPoint]] = [:]
    @Published private(set) var quota: SentinelleQuota?
    /// Quotas du palier (`quotas.sentinelle`), nuls sur un serveur plus ancien.
    @Published private(set) var tierQuotas: SentinelleTierQuotas?
    @Published private(set) var isLoading = true
    @Published private(set) var accessDenied = false
    /// Les connexions suivies. Chargées à part de `targets` — voir `load`.
    @Published private(set) var following: [SentinelleFollowedBox] = []
    /// Box désignée par un lien reçu, tant qu'on ne la suit pas. Une fois
    /// suivie, elle rejoint `following` et l'invitation disparaît d'elle-même.
    @Published private(set) var sharedInvite: SentinelleSharedBox?
    /// Jeton porté par le lien d'arrivée, s'il y en a un.
    /// Le lien à consulter, effacé dès la PREMIÈRE lecture : sans ça, la requête
    /// repartait toutes les vingt secondes pour un lien déjà traité, à vie.
    var pendingShareSlug: String?
    /// Le même jeton, conservé pour l'action « suivre » de l'invitation affichée.
    private(set) var inviteSlug: String?
    /// Un lien invalide ou expiré doit se DIRE : sinon l'app s'ouvre et il ne se
    /// passe rien, ce qui est le pire retour pour qui vient de cliquer un lien.
    @Published var shareLinkError: String?
    @Published private(set) var errorMessage: String?

    /// Cadence d'une nouvelle connexion : celle du palier, servie par le serveur.
    /// Un serveur plus ancien n'en sert pas, et sondait alors chaque minute.
    var newTargetIntervalSec: Int { tierQuotas?.defaultIntervalSec ?? 60 }
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var isBusy = false
    /// Échec d'une action de l'utilisateur (création, correction, retrait). Il se
    /// dit tout de suite et à part : le confondre avec une erreur de chargement
    /// remplacerait un écran de données valides par un message d'échec.
    @Published var actionError: String?

    private var loadGeneration = UUID()
    /// Fenêtre relue pour chaque box à chaque cycle (TRB-4).
    private var seriesPlanner = SentinelleSeriesPlanner()

    let service: SentinelleServicing

    init(service: SentinelleServicing) {
        self.service = service
    }

    func target(_ id: String) -> SentinelleTarget? {
        targets.first { $0.id == id }
    }

    /// - Parameter silently: rafraîchissement de fond. Une erreur passagère ne
    ///   doit alors PAS remplacer un écran de données valides par un message
    ///   d'échec : perdre le réseau une seconde effacerait ce que l'utilisateur
    ///   est en train de lire. On garde l'affichage précédent et on retentera.
    func load(silently: Bool = false) async {
        let generation = UUID()
        loadGeneration = generation
        if !silently { isLoading = true }
        defer { if loadGeneration == generation { isLoading = false } }
        // Chargé à part et AVANT le reste : la liste de mes box exige Premium,
        // mes abonnements non. Les enchaîner ferait disparaître les connexions
        // suivies d'un utilisateur Free derrière un 403 qui ne les concerne pas.
        if let response = try? await service.following() {
            guard loadGeneration == generation, !Task.isCancelled else { return }
            following = response.following
        }
        guard loadGeneration == generation, !Task.isCancelled else { return }

        // Le lien reçu ne se consulte qu'UNE fois. Il n'était jamais oublié :
        // la requête repartait toutes les vingt secondes, à vie, pour un lien
        // déjà traité. Et un lien invalide ou expiré ne disait RIEN — l'app
        // s'ouvrait et il ne se passait simplement rien, ce qui est le pire
        // retour possible pour quelqu'un qui vient de cliquer un lien reçu.
        if let slug = pendingShareSlug {
            pendingShareSlug = nil
            inviteSlug = slug
            do {
                let box = try await service.sharedBox(slug: slug)
                guard inviteSlug == slug, pendingShareSlug == nil, !Task.isCancelled else { return }
                shareLinkError = nil
                // Déjà suivie ou déjà à soi : rien à proposer. Un bouton « suivre »
                // qui répondrait par une erreur n'a pas sa place.
                sharedInvite = (box.isFollowing || box.isOwner) ? nil : box
            } catch {
                guard inviteSlug == slug, pendingShareSlug == nil, !Task.isCancelled, !error.isCancellation else { return }
                shareLinkError = String(localized: "Ce lien de partage n’est plus valide. Demandes-en un nouveau à la personne qui te l’a envoyé.")
            }
        }

        guard loadGeneration == generation, !Task.isCancelled else { return }
        do {
            let response = try await loadTargets()
            guard loadGeneration == generation, !Task.isCancelled else { return }
            accessDenied = false
            targets = response.targets
            quota = response.quota
            tierQuotas = response.tierQuotas

            // Les détails partent EN PARALLÈLE. Enchaînés, ils faisaient sept
            // allers-retours en série pour trois box — plusieurs secondes d'écran
            // vide avant le premier chiffre. Ils sont indépendants les uns des
            // autres : rien ne justifiait de les attendre l'un après l'autre.
            var collectedIncidents: [String: [SentinelleIncident]] = [:]
            var collectedOutageCounts: [String: Int] = [:]
            var collectedPoints: [String: [SentinelleSeriesPoint]] = [:]
            // Lecture au vol (non silencieuse) : toujours les 24 h entières.
            let requestedAt = Date()
            var nextPlanner = seriesPlanner

            await withTaskGroup(of: (String, [SentinelleIncident]?, Int?, [SentinelleSeriesPoint]?, SentinelleWindow).self) { group in
                for target in response.targets {
                    let window = nextPlanner.window(
                        for: target.id, now: requestedAt, forceFull: !silently || points[target.id] == nil
                    )
                    group.addTask { [service] in
                        // Les deux requêtes d'une même box partent elles aussi
                        // ensemble : la série ne dépend pas du détail.
                        async let detail = try? await service.detail(targetId: target.id)
                        async let series = try? await service.series(
                            targetId: target.id, window: window, family: nil
                        )
                        let loaded = await detail
                        return (target.id, loaded?.incidents, loaded?.outageCount, await series?.points, window)
                    }
                }
                for await (id, incidents, outageCount, points, window) in group {
                    // Une requête en échec laisse la clé ABSENTE, et l'écran se
                    // tait. Retomber sur un tableau vide ferait dire « aucune
                    // coupure enregistrée » à une simple perte de réseau — une
                    // affirmation que la donnée ne soutient pas.
                    if let incidents { collectedIncidents[id] = incidents }
                    else if let previous = self.incidents[id] { collectedIncidents[id] = previous }
                    if let outageCount { collectedOutageCounts[id] = outageCount }
                    else if incidents == nil, let previous = self.outageCounts[id] { collectedOutageCounts[id] = previous }
                    if let points {
                        // La dernière heure se fond dans ce qu'on a déjà ; les 24 h le remplacent.
                        collectedPoints[id] = window == .h24
                            ? points : SentinelleSeriesPlanner.merged(previous: self.points[id] ?? [], recent: points)
                        nextPlanner.recordRead(targetId: id, window: window, at: requestedAt)
                    } else if let previous = self.points[id] { collectedPoints[id] = previous }
                }
            }

            guard loadGeneration == generation, !Task.isCancelled else { return }
            incidents = collectedIncidents
            outageCounts = collectedOutageCounts
            points = collectedPoints
            nextPlanner.retain(Set(response.targets.map(\.id)))
            seriesPlanner = nextPlanner
            errorMessage = nil
            // Écrit UNIQUEMENT en cas de succès, pour deux raisons.
            //
            // C'est d'abord la vérité : « dernière mise à jour » doit dater le
            // dernier chargement RÉUSSI, pas la dernière tentative. Une API
            // injoignable affichait « à l'instant » sur des données figées.
            //
            // C'est ensuite une question de coût : `lastRefresh` sert de clé aux
            // `.task(id:)` de la page d'une box et de celle d'une adresse. Le
            // réécrire à chaque cycle relançait ces tâches toutes les vingt
            // secondes — avec trois box et une adresse ouverte, huit requêtes
            // par cycle au lieu d'une.
            lastRefresh = Date()
        } catch is SentinelleAccessDenied {
            guard loadGeneration == generation, !Task.isCancelled else { return }
            accessDenied = true
            targets = []
            quota = nil
            tierQuotas = nil
            incidents = [:]
            outageCounts = [:]
            points = [:]
            errorMessage = nil
        } catch {
            guard loadGeneration == generation, !Task.isCancelled, !error.isCancellation else { return }
            if !silently { errorMessage = error.userFacingMessage }
        }
    }

    /// Charge la liste, avec UNE seconde tentative.
    ///
    /// Au démarrage, cet écran partait avant que la session ne soit rétablie :
    /// l'appel échouait, « Chargement impossible » s'affichait, et un appui sur
    /// « Réessayer » réussissait aussitôt — la preuve que l'échec était de
    /// timing, pas de fond. Une seule reprise suffit donc, et un second échec
    /// reste annoncé : on ne masque pas une panne réelle sous des reprises.
    private func loadTargets() async throws -> SentinelleTargetsResponse {
        do {
            return try await service.targets()
        } catch is SentinelleAccessDenied {
            throw SentinelleAccessDenied()
        } catch {
            if error.isCancellation { throw error }
            try await Task.sleep(for: .milliseconds(400))
            return try await service.targets()
        }
    }

    func followedSeries(_ box: SentinelleFollowedBox, window: SentinelleWindow) async throws -> [SentinelleSeriesPoint] {
        try await service.followedSeries(followId: box.followId, window: window).points
    }

    /// Suivre ne demande aucun abonnement (c'est le propriétaire qui paie) :
    /// l'échec se dit, il ne bascule jamais l'écran vers l'offre Premium.
    func followPendingShare() async {
        // Le jeton se lit sur l'invitation affichée et non sur `pendingShareSlug`,
        // qui est effacé dès la première lecture pour ne pas relancer la requête
        // à chaque cycle.
        guard let slug = inviteSlug else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await service.follow(shareInput: slug)
            // Suivie : l'invitation a fait son office.
            sharedInvite = nil
            inviteSlug = nil
            await load(silently: true)
        } catch {
            actionError = error.userFacingMessage
        }
    }

    func follow(shareInput: String) async throws {
        try await service.follow(shareInput: shareInput)
        await load(silently: true)
    }

    func unfollow(_ box: SentinelleFollowedBox) async {
        await mutate { try await self.service.unfollow(followId: box.followId) }
    }

    /// - Returns: le message d'échec, à afficher dans la feuille de saisie.
    func create(label: String, address: String, ownerLabel: String? = nil, ownerEmoji: String? = nil) async -> String? {
        await mutateFromSheet {
            try await self.service.create(
                label: label, address: address, ownerLabel: ownerLabel, ownerEmoji: ownerEmoji
            )
        }
    }

    /// - Returns: le message d'échec, à afficher dans la feuille de saisie.
    func setAddress(targetId: String, family: SentinelleFamily, address: String) async -> String? {
        await mutateFromSheet { try await self.service.setAddress(targetId: targetId, family: family, address: address) }
    }

    /// - Returns: vrai quand la cible a bien été retirée, pour que la page
    ///   ouverte sur cette cible puisse se refermer plutôt que rester vide.
    @discardableResult
    func delete(targetId: String) async -> Bool {
        await mutate { try await self.service.delete(targetId: targetId) }
    }

    func currentIp() async -> SentinelleCurrentIp? {
        try? await service.currentIp()
    }

    /// Toute écriture suit le même chemin : occupée, relecture, et l'échec se
    /// dit — une correction d'adresse avalée en silence est la pire des issues,
    /// l'utilisateur croirait sa box de nouveau surveillée.
    @discardableResult
    private func mutate(_ action: @escaping () async throws -> Void) async -> Bool {
        isBusy = true
        defer { isBusy = false }
        do {
            try await action()
            await load(silently: true)
            return true
        } catch is SentinelleAccessDenied {
            accessDenied = true
            return false
        } catch {
            actionError = error.userFacingMessage
            return false
        }
    }

    /// Écriture lancée depuis une feuille de saisie : l'erreur revient à la
    /// feuille, qui reste ouverte avec ce qui a été tapé. L'alerte de la page
    /// ne peut pas paraître tant qu'une feuille est présentée.
    private func mutateFromSheet(_ action: @escaping () async throws -> Void) async -> String? {
        isBusy = true
        defer { isBusy = false }
        do {
            try await action()
            await load(silently: true)
            return nil
        } catch is SentinelleAccessDenied {
            accessDenied = true
            return String(localized: "Sentinelle nécessite un abonnement Premium.")
        } catch {
            return error.userFacingMessage
        }
    }
}

struct SentinelleView: View {
    @StateObject private var model: SentinelleViewModel
    @EnvironmentObject private var services: AppServices
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var showCreate = false
    @State private var showSettings = false
    @State private var showFollow = false
    @State private var showPremiumPaywall = false
    @State private var showQuotaUpsell = false
    // Réglages purement locaux : un ordre d'affichage est une préférence de
    // lecture du moment, pas une propriété de la connexion.
    @State private var sort: SentinelleListOrder.Sort = .state
    @State private var group: SentinelleListOrder.Group = .operatorKey
    /// Jeton du lien d'arrivée : rendu une seule fois (AG5-3).
    @State private var shareLinkOnce = SentinelleOneShot()

    /// Box à ouvrir d'emblée, quand on arrive depuis une notification de coupure.
    private let initialTargetId: String?
    /// Jeton d'un lien de partage : on propose alors de suivre, en tête de page.
    private let initialShareSlug: String?

    init(service: SentinelleServicing, initialTargetId: String? = nil, initialShareSlug: String? = nil) {
        _model = StateObject(wrappedValue: SentinelleViewModel(service: service))
        self.initialTargetId = initialTargetId
        self.initialShareSlug = initialShareSlug
    }

    /// La justification d'origine — « la sonde mesure au mieux une fois par
    /// minute » — n'est plus vraie : la cadence est réglable par cible
    /// (60/30/10 s) et descend à 5 s pendant une coupure. À 60 s, le ping
    /// affiché retardait sur la mesure réelle, et une adresse ajoutée depuis
    /// le web ou Android mettait jusqu'à une minute à apparaître ici.
    private static let refreshSeconds: TimeInterval = 20

    var body: some View {
        Group {
            if model.isLoading && model.targets.isEmpty {
                withActionBar { loadingState }
            } else if model.sharedInvite != nil {
                // L'invitation venue d'un lien passe avant l'offre Premium, l'état
                // vide et la box unique : suivre ne demande ni abonnement ni box.
                boxList
            } else if model.accessDenied && model.following.isEmpty {
                withActionBar {
                    if services.entitlements.confirmedServerTier == .premium {
                        premiumActivationPending
                    } else {
                        premiumUpsell
                    }
                }
            } else if let errorMessage = model.errorMessage, model.targets.isEmpty {
                withActionBar {
                    // Le retour reste fixe, même si le message et le bouton de relance
                    // dépassent ensemble la hauteur disponible en très grand texte.
                    GeometryReader { viewport in
                        ScrollView {
                            ErrorStateView(title: "Sentinelle indisponible", message: errorMessage) {
                                Task { await model.load() }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(SQSpace.lg)
                            .frame(minHeight: viewport.size.height)
                        }
                    }
                }
            } else if model.targets.isEmpty && model.following.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: SQSpace.lg) {
                        listHeader
                        EmptyStateView(
                            title: "Aucune connexion surveillée",
                            message: String(localized: "Ajoute l’adresse publique de ta box : Sentinelle l’interrogera \(SentinelleWording.cadence(model.newTargetIntervalSec)) depuis nos serveurs, téléphone éteint compris."),
                            systemImage: "wifi.router"
                        )
                        SentinelleFollowInvite { showFollow = true }
                    }
                    .padding(.horizontal, SQSpace.lg)
                    .padding(.top, SQSpace.sm)
                    .padding(.bottom, SQSpace.huge)
                    .sqReadableWidth()
                }
            } else if let root = rootTarget {
                // Une liste à un seul élément n'apporte rien : la box unique EST
                // l'accueil. Une box désignée par une notification l'est aussi —
                // on réutilise le même chemin, déjà éprouvé.
                SentinelleBoxView(model: model, targetId: root.id, isRoot: true,
                                  rootActions: AnyView(rootActionButtons))
            } else {
                boxList
            }
        }
        .navigationTitle(title)
        .toolbar(.hidden, for: .navigationBar)
        // Barre masquée : le balayage retour est rétabli, comme sur les autres écrans Halo.
        .sqKeepsSwipeBack()
        .signalQuestBackground()
        .sqRefreshable { await model.load(silently: true) }
        // La boucle est attachée à la PHASE, pas au simple cycle de vie de la vue.
        //
        // Elle testait `scenePhase` à l'intérieur d'une `.task` lancée une seule
        // fois : `scenePhase` étant un `@Environment` lu sur la valeur capturée à
        // la création de la tâche, le test ne voyait jamais le changement et le
        // sondage continuait en arrière-plan — l'inverse exact de ce que le
        // commentaire affirmait. En mettant la phase en `id:`, SwiftUI annule et
        // relance la tâche à chaque bascule, ce qui arrête vraiment la boucle.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            // Le lien d'arrivée ne se consulte qu'une fois par ouverture de la page, pas à chaque
            // retour au premier plan (AG5-3).
            if let slug = shareLinkOnce.take(initialShareSlug) { model.pendingShareSlug = slug }
            // Un passage par le Centre de contrôle ne recharge rien si les données sont fraîches.
            var wait = SentinelleRefreshPolicy.delayBeforeNextLoad(lastRefresh: model.lastRefresh, now: Date(),
                                                                    interval: Self.refreshSeconds)
            // Un lien qui attend d'être consulté ne patiente pas.
            if model.pendingShareSlug != nil { wait = 0 }
            if wait == 0 {
                await model.load()
                wait = Self.refreshSeconds
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { break }
                await model.load(silently: true)
                wait = Self.refreshSeconds
            }
        }
        .sqPresent(isPresented: $showSettings) {
            SentinelleAlertSettingsSheet(service: model.service)
        }
        .sqPresent(isPresented: $showFollow) {
            SentinelleFollowSheet { input in try await model.follow(shareInput: input) }
        }
        .sqPresent(isPresented: $showCreate) {
            SentinelleCreateSheet(quota: model.quota, intervalSec: model.newTargetIntervalSec, currentIp: { await model.currentIp() }) { label, address, ownerLabel, ownerEmoji in
                await model.create(label: label, address: address, ownerLabel: ownerLabel, ownerEmoji: ownerEmoji)
            }
        }
        .sqPresent(isPresented: $showPremiumPaywall, onDismiss: {
            // Un achat abouti ne rafraîchit pas cet écran tout seul : le droit
            // vient de changer côté serveur, mais `accessDenied` date du
            // chargement précédent. Sans ce rechargement, l'abonné reste devant
            // l'écran qui lui vend ce qu'il vient d'acheter.
            Task { await model.load() }
        }) {
            NavigationStack {
                PaywallView(store: services.entitlements, entryPoint: .premiumFeature("Sentinelle"))
            }
            .presentationDetents([.large])
        }
        .alert(
            "Action impossible",
            isPresented: Binding(
                get: { model.actionError != nil },
                set: { if !$0 { model.actionError = nil } }
            )
        ) {
            Button("Fermer", role: .cancel) { model.actionError = nil }
        } message: {
            Text(model.actionError ?? "")
        }
        .alert(
            "Nombre de connexions atteint",
            isPresented: $showQuotaUpsell
        ) {
            Button("Découvrir Premium") { showPremiumPaywall = true }
            Button("Fermer", role: .cancel) {}
        } message: {
            Text(quotaUpsellMessage)
        }
        // Un lien invalide ou expiré doit se dire : sinon l'app s'ouvre et il
        // ne se passe rien.
        .alert(
            "Lien de partage",
            isPresented: Binding(
                get: { model.shareLinkError != nil },
                set: { if !$0 { model.shareLinkError = nil } }
            )
        ) {
            Button("Fermer", role: .cancel) { model.shareLinkError = nil }
        } message: {
            Text(model.shareLinkError ?? "")
        }
    }

    // MARK: En-tête

    /// Retour, puis les actions de l'accueil.
    private var actionBar: some View {
        HStack(spacing: SQSpace.sm) {
            SQIconButton("chevron.left", label: "Retour", identifier: "sentinelle.back") { dismiss() }
            Spacer(minLength: 0)
            rootActionButtons
        }
    }

    /// L'ajout n'existe qu'au niveau ACCUEIL, y compris quand celui-ci prend la
    /// forme de la box unique : le masquer dans ce cas rendrait la deuxième
    /// connexion impossible à créer. Il crée toujours une NOUVELLE box —
    /// compléter une box existante se fait sur sa page. Les réglages d'alerte
    /// vivaient uniquement sur le web. Or c'est en mobilité qu'on découvre
    /// n'avoir pas été prévenu, donc là qu'on veut corriger.
    @ViewBuilder
    private var rootActionButtons: some View {
        if !model.accessDenied {
            SQIconButton("bell.badge", label: "Réglages des alertes", identifier: "sentinelle.settings") {
                showSettings = true
            }
        }
        // Dès DEUX box : au-dessous il n'y a rien à ordonner, mais à deux la
        // fonction doit être VISIBLE — la cacher donnerait l'impression
        // qu'elle n'existe pas.
        if rootTarget == nil, model.targets.count + model.following.count >= 2 {
            orderMenu
        }
        if canAttemptCreate {
            SQIconButton("plus", label: "Ajouter une connexion", identifier: "sentinelle.add") {
                if model.quota?.isFull == true {
                    // Le « + » ne disparaît pas sans rien dire : on explique pourquoi.
                    // Hors Premium, la limite se lève avec Premium (D14) : on le dit.
                    if services.entitlements.serverState.snapshot != nil,
                       services.entitlements.confirmedServerTier != .premium {
                        showQuotaUpsell = true
                    } else {
                        model.actionError = String(localized: "Tu as atteint le nombre maximal de connexions surveillées. Retire-en une pour en ajouter une autre.")
                    }
                } else {
                    showCreate = true
                }
            }
        }
    }

    /// Regrouper et trier : des réglages de lecture, rangés dans un menu plutôt
    /// qu'en deux rangées de segments au-dessus de la liste.
    private var orderMenu: some View {
        SQMenu("Regrouper et trier") {
            SQActionSection("Regrouper") {
                ForEach(SentinelleListOrder.Group.allCases) { option in
                    SQActionCheck(option.label, isOn: group == option) { group = option }
                }
            }
            SQActionSection("Trier") {
                // La disponibilité n'est connue que des connexions suivies :
                // sans elles, l'option ne trierait rien.
                ForEach(SentinelleListOrder.Sort.allCases.filter { $0 != .uptime || !model.following.isEmpty }) { option in
                    SQActionCheck(option.label, isOn: sort == option) { sort = option }
                }
            }
        } label: {
            SQIconButtonLabel(systemImage: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Regrouper et trier")
        .accessibilityValue(Text("\(group.label), \(sort.label)"))
        .accessibilityIdentifier("sentinelle.order")
    }

    /// Barre fixe des états sans liste (chargement, offre, erreur) : le retour
    /// doit rester à portée, la barre de navigation étant masquée.
    private func withActionBar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            actionBar
                .padding(.horizontal, SQSpace.lg)
                .padding(.top, SQSpace.sm)
            content()
                .frame(maxHeight: .infinity)
        }
    }

    private var listHeader: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            actionBar
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text("Sentinelle")
                    .font(SQFont.display(28, .bold, relativeTo: .largeTitle))
                    .foregroundStyle(SQColor.label)
                    .sqHeader()
                    .accessibilityIdentifier("sentinelle.title")
                Text("Ta connexion surveillée depuis nos serveurs, téléphone éteint compris.")
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let summary = listSummary {
                Text(verbatim: summary)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .padding(.horizontal, SQSpace.xs)
                    .accessibilityIdentifier("sentinelle.summary")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Le nombre vient du quota servi, jamais d'une constante de l'app.
    private var quotaUpsellMessage: String {
        guard let max = model.quota?.max else {
            return String(localized: "Premium permet de surveiller davantage de connexions, mesurées plus souvent.")
        }
        return String(localized: "Hors Premium : \(SentinelleWording.monitored(max)) à la fois. Premium en surveille davantage, mesurées plus souvent.")
    }

    /// « 3 connexions sur 5 · 1 ne répond plus » : le quota, puis ce qui presse.
    private var listSummary: String? {
        guard !model.targets.isEmpty else { return nil }
        var parts: [String] = []
        if let quota = model.quota {
            parts.append(quota.used == 1
                ? String(localized: "1 connexion sur \(quota.max)")
                : String(localized: "\(quota.used) connexions sur \(quota.max)"))
        }
        let down = model.targets.filter { $0.displayStatus == "down" }.count
        if down > 0 { parts.append(String(localized: "\(down) ne répond plus")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func groupTitle(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(SQType.heading)
            .foregroundStyle(SQColor.label)
            .sqHeader()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SQSpace.xs)
            .padding(.top, SQSpace.sm)
    }

    private func operatorTitle(_ key: String) -> some View {
        Text(verbatim: SentinelleListOrder.displayOperator(key))
            .sqKicker()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SQSpace.xs)
    }

    private var singleTarget: SentinelleTarget? {
        model.targets.count == 1 ? model.targets.first : nil
    }

    /// La box qui tient lieu d'accueil : celle que la notification désigne si on
    /// arrive par là et qu'elle existe encore, sinon l'unique box s'il n'y en a
    /// qu'une. Une cible supprimée entre-temps retombe donc sur la liste plutôt
    /// que sur un écran vide.
    private var rootTarget: SentinelleTarget? {
        if let id = initialTargetId, let target = model.target(id) { return target }
        // Une box unique n'EST l'accueil que s'il n'y a rien d'autre à montrer.
        // Avec des connexions suivies, la liste reprend ses droits — sinon elles
        // seraient invisibles pour qui n'a qu'une box à lui.
        return model.following.isEmpty ? singleTarget : nil
    }

    /// Le titre suit le niveau affiché : sur la box unique, c'est son nom qui
    /// situe, pas le nom de la fonctionnalité.
    private var title: String {
        rootTarget?.label ?? String(localized: "Sentinelle")
    }

    private var canAttemptCreate: Bool {
        !model.accessDenied && !model.isLoading
    }

    private var boxList: some View {
        ScrollView {
            VStack(spacing: SQSpace.md2) {
                listHeader
                // L'invitation venue d'un lien passe AVANT tout : c'est ce qu'on
                // vient de faire, et elle disparaît dès qu'on a suivi.
                if let invite = model.sharedInvite {
                    SentinelleShareInvite(box: invite) {
                        await model.followPendingShare()
                    }
                }

                // Les deux groupes ne se distinguent que s'il y a les deux : un
                // seul en-tête au-dessus d'une liste homogène serait du bruit.
                if !model.targets.isEmpty && !model.following.isEmpty {
                    groupTitle("Mes connexions")
                }

                ForEach(SentinelleListOrder.grouped(model.targets, by: group, sort: sort)) { bucket in
                if let key = bucket.key { operatorTitle(key) }
                ForEach(bucket.boxes) { target in
                    NavigationLink {
                        SentinelleBoxView(model: model, targetId: target.id)
                    } label: {
                        SentinelleBoxCard(
                            target: target,
                            points: model.points[target.id] ?? [],
                            incidents: model.incidents[target.id],
                            outageCount: model.outageCounts[target.id]
                        )
                    }
                    .buttonStyle(SQPressButtonStyle())
                }
                }

                // Hors Premium, l'offre vient sous ses propres box (maquette R10, D27).
                if !model.targets.isEmpty {
                    SentinellePremiumOffer(store: services.entitlements, style: .card) {
                        await model.load()
                    }
                }

                // Les connexions suivies viennent APRÈS les siennes : on regarde
                // d'abord ce dont on est responsable.
                if !model.following.isEmpty {
                    groupTitle("Connexions partagées")

                    ForEach(SentinelleListOrder.grouped(model.following, by: group, sort: sort)) { bucket in
                        if let key = bucket.key { operatorTitle(key) }
                        ForEach(bucket.boxes) { followed in
                            SentinelleFollowedCard(
                                box: followed,
                                onUnfollow: { Task { await model.unfollow(followed) } },
                                loadSeries: { window in try await model.followedSeries(followed, window: window) }
                            )
                        }
                    }
                }

                SentinelleFollowInvite { showFollow = true }

                SentinelleFreshness(date: model.lastRefresh)
            }
            .padding(.horizontal, SQSpace.lg)
            // Rien ne sépare visuellement la barre de navigation du contenu :
            // une marge pleine y creusait un vide que l'utilisateur a signalé.
            // Même valeur qu'Android.
            .padding(.top, SQSpace.sm)
            .padding(.bottom, SQSpace.huge)
            .sqReadableWidth()
        }
        .onChange(of: model.following.isEmpty) { empty in
            if empty, sort == .uptime { sort = .state }
        }
    }

    private var loadingState: some View {
        VStack(spacing: SQSpace.lg) {
            SQSpinner().tint(SQColor.brandRed)
            Text("Lecture de la surveillance…")
                .font(SQType.subhead)
                .foregroundStyle(SQColor.labelSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Refus de DROIT : l'écran doit PROPOSER l'abonnement, pas seulement
    /// constater le manque — c'est ce que `SentinelleService` annonce depuis le
    /// début en distinguant le 403 d'une vraie erreur. L'explication était bien
    /// là, mais sans aucun chemin vers l'offre : Sentinelle est justement le
    /// principal contenu de Premium, donc l'écran qui la refuse est le meilleur
    /// endroit pour la vendre.
    ///
    /// Le bouton est composé ici plutôt qu'ajouté à `EmptyStateView` : ce
    /// composant sert une trentaine d'écrans, l'élargir pour un seul appelant
    /// ferait porter une action optionnelle à tous les autres.
    private var premiumUpsell: some View {
        VStack(spacing: SQSpace.lg) {
            EmptyStateView(
                title: "Réservé aux membres Premium",
                message: "Sentinelle surveille ta connexion en continu : disponibilité, latence, perte de paquets et historique daté de chaque coupure.",
                systemImage: "crown.fill"
            )
            GradientButton("Découvrir Premium", systemImage: "crown.fill") {
                showPremiumPaywall = true
            }
            // Suivre la connexion d'un proche reste gratuit : la personne qu'on
            // invite est souvent un compte sans abonnement.
            SentinelleFollowInvite { showFollow = true }
        }
        .padding(SQSpace.lg)
        .sqReadableWidth()
    }

    /// Un droit Apple déjà détecté peut précéder de quelques secondes l'accès
    /// effectif à l'API. Ne pas revendre Premium pendant cette propagation.
    private var premiumActivationPending: some View {
        ErrorStateView(
            title: "Accès Sentinelle en cours d’activation",
            message: "Ton droit Premium est détecté. Sentinelle ne l’a pas encore pris en compte.",
            retry: { Task { await model.load() } }
        )
        .padding(SQSpace.lg)
    }
}

/// Une box dans la liste : son verdict, ses familles en raccourci, ses coupures.
struct SentinelleBoxCard: View {
    let target: SentinelleTarget
    let points: [SentinelleSeriesPoint]
    let incidents: [SentinelleIncident]?
    var outageCount: Int? = nil

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                HStack(alignment: .top, spacing: SQSpace.sm2) {
                    SentinelleStatusDot(color: SentinelleWording.statusColor(target.displayStatus))
                        .padding(.top, 6)
                    // L'emoji AVANT le verdict : dans une liste, c'est lui qui
                    // distingue une box d'une autre avant même qu'on lise la
                    // phrase.
                    if let emoji = target.ownerEmoji, !emoji.isEmpty {
                        Text(emoji)
                            .font(.title3)
                            .padding(.top, 1)
                            .sqDecorative()
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(SentinelleWording.verdict(target))
                            .font(SQType.heading)
                            .foregroundStyle(SQColor.label)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(subtitle)
                            .font(.system(.caption, design: .monospaced, weight: .medium))
                            .foregroundStyle(SQColor.labelSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        // L'attribution complète la ligne d'adresses, elle ne
                        // la remplace pas : les deux disent des choses
                        // différentes.
                        if let owner = target.ownerLabel, !owner.isEmpty {
                            Text(owner)
                                .font(SQFont.body(12))
                                .foregroundStyle(SQColor.labelSecondary)
                                .sqSingleLine()
                        }
                    }
                    Spacer(minLength: SQSpace.sm)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SQColor.labelTertiary)
                        .sqDecorative()
                }

                SentinelleDeadFamilyNote(target: target, points: points)
                SentinelleSuspendedNote(target: target)
                SentinelleOutagesLine(incidents: incidents, total: outageCount)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sqCard(
            label: SentinelleWording.verdict(target),
            value: subtitle,
            hint: NSLocalizedString("Ouvrir le détail de cette connexion", comment: "")
        )
    }

    private var subtitle: String {
        if let hostname = target.hostname { return hostname }
        let families = target.addresses.map(\.familyLabel)
        return families.isEmpty
            ? String(localized: "en attente d’adresse")
            : families.joined(separator: " · ")
    }
}

/// Une famille morte pendant que l'autre répond ne se voit dans AUCUNE moyenne :
/// c'est la seule ligne de la liste qui la signale.
struct SentinelleDeadFamilyNote: View {
    let target: SentinelleTarget
    let points: [SentinelleSeriesPoint]

    var body: some View {
        // Sans mesure récente, on ne dit pas « ne répond plus » sur du passé.
        let dead = target.addresses.filter {
            points.inFamily($0.family).currentState(staleAfter: target.staleAfter) == .down
        }
        if !dead.isEmpty, target.status != "down" {
            Text("\(ListFormatter.localizedString(byJoining: dead.map(\.familyLabel))) ne répond plus, l’autre famille tient la connexion.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.dangerInk)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, SQSpace.xs)
        }
    }
}

struct SentinelleSuspendedNote: View {
    let target: SentinelleTarget

    var body: some View {
        if target.suspendedReason != nil {
            Text("Surveillance suspendue : l’adresse a changé de réseau. Vérifie depuis le site qu’elle t’appartient toujours.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.dangerInk)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, SQSpace.xs)
        } else if target.isPaused {
            // `plan` : le palier a mis la connexion en pause (D14) ; elle reprend
            // seule (contrat abonnements v1.12). Aucune mesure n'est gardée d'ici là.
            Text(target.isPausedByPlan
                ? String(localized: "En pause : hors Premium, le nombre de connexions surveillées est limité. Rien n’a été effacé, et elle reprendra seule dès qu’une place se libère ou au retour de Premium.")
                : String(localized: "En pause : plus aucune mesure n’est prise."))
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, SQSpace.xs)
        }
    }
}

/// Le décompte des coupures — ou rien du tout.
///
/// `incidents` vaut `nil` tant que le journal n'a pas été lu : on ne dit alors
/// RIEN, plutôt que d'annoncer « aucune coupure enregistrée » pour une lecture
/// qui n'a simplement pas abouti.
struct SentinelleOutagesLine: View {
    let incidents: [SentinelleIncident]?
    /// Total compté par le serveur : le journal est plafonné et mêle d'autres incidents.
    var total: Int? = nil

    /// Le compteur du serveur prime : la liste, plafonnée, ne sert qu'à dater la dernière.
    static func count(total: Int?, incidents: [SentinelleIncident]) -> Int {
        total ?? incidents.filter(\.isOutage).count
    }

    var body: some View {
        if let incidents {
            let outages = incidents.filter(\.isOutage)
            let number = Self.count(total: total, incidents: incidents)
            let count = SentinelleWording.outages(number)
            Text(number == 0
                ? String(localized: "Aucune coupure enregistrée.")
                : outages.isEmpty
                ? count
                : String(localized: "\(count) · la dernière \(SentinelleWording.date(outages.first?.startedAt))"))
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, SQSpace.xs)
        }
    }
}

/// Horodatage de la dernière relecture. Discret par nature : il ne compte que
/// quand on se demande si ce qu'on lit est vieux.
struct SentinelleFreshness: View {
    let date: Date?

    var body: some View {
        if let date {
            Text("Mesures relues à \(date.sqFormatted(date: .none))")
                .font(SQType.micro)
                .foregroundStyle(SQColor.labelSecondary)
                .frame(maxWidth: .infinity)
                .padding(.top, SQSpace.sm)
        }
    }
}
