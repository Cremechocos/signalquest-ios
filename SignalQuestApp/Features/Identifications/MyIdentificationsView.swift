import SwiftUI

/// Textes communs aux corrections d'une identification (retrait, suppression, site, secteur).
enum IdentificationCorrectionText {
    /// Les routes de correction répondent 200 même quand aucune ligne ne correspond :
    /// on ne présente jamais comme faite une correction qui n'a rien changé (comme le web).
    static var nothingChanged: String {
        String(localized: "Rien n’a été modifié. Aucune de tes lignes ne correspond : elle a peut-être déjà été retirée ou déplacée.")
    }
    static var consensusChanged: String {
        String(localized: "Le support le plus validé a changé. Recharge la liste avant de déplacer.")
    }
    static var noConsensus: String {
        String(localized: "Aucun autre support n’est plus validé : rien à déplacer.")
    }

    /// Échec d'une correction, tel que le dit la maquette commune (planche 6) : jamais de
    /// code brut. Les corrections iOS partent sans file : hors ligne, rien n'est parti.
    static func failure(_ error: Error) -> String {
        guard let api = error as? APIError else { return error.userFacingMessage }
        switch api {
        case .http(401, _, _, _, _), .missingAuthToken:
            // Le refresh a déjà échoué : l'app repasse seule sur l'écran de connexion.
            return String(localized: "Ta session a expiré. Reconnecte-toi, puis refais la correction.")
        case .http(404, "IDENTIFICATION_NOT_FOUND"?, _, _, _):
            // edit-site après #954 : plus de 200 « moved: 0 », même échec qu'avant.
            return nothingChanged
        case .http(404, "TARGET_SITE_NOT_FOUND"?, _, _, _):
            return String(localized: "Ce support n’est plus sur la carte. Il a pu être retiré entre-temps : choisis-en un autre.")
        case .http(409, "CONSENSUS_TARGET_CHANGED"?, _, _, _):
            return consensusChanged
        case .http(409, "NO_CONSENSUS_CONFLICT"?, _, _, _):
            return noConsensus
        case let .http(status, code, message, _, retryAfter):
            // Le message du serveur s'il est lisible, sinon un texte propre à la correction.
            let readable = APIError.userFacingMessage(status: status, code: code, serverMessage: message, retryAfter: retryAfter)
            return readable == APIError.statusFallback(status)
                ? String(localized: "La correction n’a pas pu être enregistrée.") : readable
        case .transport where !api.isServerUnreachable:
            return String(localized: "Erreur réseau. Ta correction n’est pas partie. Elle reste ici : réessaie quand le réseau revient.")
        default:
            return api.userFacingMessage
        }
    }

    /// Échecs qui se règlent en relisant ses identifications, jamais en réessayant.
    static func needsReload(_ message: String?) -> Bool {
        guard let message else { return false }
        return [nothingChanged, consensusChanged, noConsensus].contains(message)
    }

    static var reload: String { String(localized: "Recharger mes identifications") }
}

@MainActor
final class MyIdentificationsViewModel: ObservableObject {
    @Published var items: [MyIdentification] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var withdrawingId: String?
    @Published var filter: Filter = .all { didSet { rebuild() } }
    @Published var toast: String?
    /// Filtre serveur `conflict=only` : seulement les nœuds en conflit.
    @Published private(set) var conflictOnly = false
    /// Page suivante (`nil` en fin de liste).
    @Published private(set) var nextCursor: String?
    @Published private(set) var isLoadingMore = false
    @Published private(set) var loadMoreError: String?
    /// Change à chaque page reçue : relance la demande de la suite même quand une
    /// première page rechargée a le même nombre de lignes.
    @Published private(set) var pagesReceived = 0
    /// La liste a changé pendant le parcours : on propose de recharger.
    @Published private(set) var restartAdvised = false
    /// Totaux de la première page : sur toute la liste, pas sur les pages chargées.
    @Published private(set) var totals: IdentificationTotals?
    @Published private(set) var checks = IdentificationChecks.unavailable
    /// « Mes déclarations » (OP-DECL-1 §2) : rien d'affiché tant qu'il n'y en a pas.
    @Published private(set) var declarations: [MyOperatorDeclaration] = []
    @Published private(set) var declarationsUnavailable = false
    @Published private(set) var withdrawingDeclarationId: String?

    // MARK: Revue (contrat identification-review-apps-v1, règle du web et d'Android, 21/12)

    /// Lignes à vérifier ; nil tant qu'elles n'ont pas été lues.
    @Published private(set) var reviewFlags: [IdentificationReviewFlag]?
    /// La liste à vérifier n'a pas pu être lue : un dossier peut sembler vérifié à tort.
    @Published private(set) var reviewFlagsFailed = false
    /// Onglet touché par le membre ; nil : « À vérifier » s'il reste un dossier, sinon « Toutes ».
    @Published var chosenReviewFilter: IdentificationReview.Filter? { didSet { rebuild() } }
    /// État de chaque dossier chargé, par identifiant de dossier.
    @Published private(set) var reviewed: [String: IdentificationReview.Reviewed] = [:]
    @Published private(set) var reviewCounts = IdentificationReview.Counts()
    /// Le serveur sert la revue (REV-OK) : progression, « Vérifiées » et « Tout est correct ».
    @Published private(set) var reviewSupported = false
    /// Total en supports (support et opérateur), comme l'e-mail.
    @Published private(set) var supportCount = 0
    @Published private(set) var keepingGroupId: String?
    private var groupsById: [String: IdentifiedNodeGroup] = [:]

    /// Onglet par défaut, figé une fois la première page et la liste à vérifier lues : une page
    /// suivante ne doit pas faire changer d'onglet sous le doigt.
    private var defaultReviewFilter: IdentificationReview.Filter?

    var reviewFilter: IdentificationReview.Filter {
        IdentificationReview.effectiveFilter(
            chosen: chosenReviewFilter, counts: reviewCounts, supported: reviewSupported, defaultFilter: defaultReviewFilter
        )
    }

    /// Les onglets de revue n'apparaissent que si le serveur sert la revue ou une ligne à vérifier.
    var showsReview: Bool { reviewSupported || reviewCounts.priority > 0 }

    enum Filter: String, CaseIterable, Identifiable {
        case all, lte, nr
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: return String(localized: "Toutes")
            case .lte: return "4G"
            case .nr: return "5G"
            }
        }
    }

    private let service: IdentifyServicing
    /// Une réponse d'un chargement remplacé (filtre changé, rechargement) est ignorée.
    private var generation = 0
    /// Une reprise automatique sur curseur périmé a eu lieu sans page réussie depuis.
    private var restartedForInvalidCursor = false
    init(service: IdentifyServicing) { self.service = service }

    var filtered: [MyIdentification] { items(for: filter) }
    var hasMore: Bool { nextCursor != nil }
    /// La première lecture a échoué : ni compteurs ni avis, l'erreur et « Réessayer » suffisent.
    var loadFailed: Bool { errorMessage != nil && items.isEmpty && !conflictOnly }

    private func items(for filter: Filter) -> [MyIdentification] {
        switch filter {
        case .all: return items
        case .lte: return items.filter { $0.kind == .enb || $0.techLabel == "4G" }
        case .nr: return items.filter { $0.kind == .gnb || $0.techLabel == "5G" }
        }
    }

    /// Regroupement en nœuds, CALCULÉ UNE FOIS par changement d'entrée.
    ///
    /// En propriété calculée, `IdentifiedNodeGroup.group` — qui construit un
    /// dictionnaire, agrège les cellules et trie deux fois — repartait à chaque
    /// évaluation du `body`, donc à chaque frappe, chaque retrait, chaque
    /// bascule de filtre, et plusieurs fois par passe (la liste ET son état vide
    /// le lisent).
    @Published private(set) var filteredGroups: [IdentifiedNodeGroup] = []
    /// Nombre d'antennes par filtre, affiché dans le segment (« 4G · 9 »).
    @Published private(set) var counts: [Filter: Int] = [:]

    /// Conflits de toute la liste ; `nil` quand la vérification est indisponible.
    var conflictCount: Int? {
        guard checks.conflict == .ok else { return nil }
        if let totals { return totals.conflicts }
        // Sans totaux, seule la liste entièrement chargée permet de compter.
        return hasMore ? nil : items.filter { $0.conflict }.count
    }

    /// Le contrôle de conflit a échoué : on le dit, sans jamais conclure « aucun conflit ».
    var conflictCheckUnavailable: Bool {
        checks.conflict == .unavailable || (totals != nil && totals?.conflicts == nil)
    }

    private func rebuild() {
        // La revue porte sur tous les dossiers chargés ; l'onglet 4G/5G ne fait que filtrer l'affichage.
        let all = IdentifiedNodeGroup.group(items)
        groupsById = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        reviewed = IdentificationReview.review(all, items: items, flags: reviewFlags ?? [])
        reviewCounts = IdentificationReview.counts(Array(reviewed.values))
        reviewSupported = IdentificationReview.reviewSupported(all)
        if defaultReviewFilter == nil, pagesReceived > 0, reviewFlags != nil || reviewFlagsFailed {
            defaultReviewFilter = IdentificationReview.effectiveFilter(chosen: nil, counts: reviewCounts, supported: reviewSupported)
        }
        supportCount = IdentificationReview.supportCount(all)
        let shown = IdentifiedNodeGroup.group(filtered)
        filteredGroups = showsReview ? IdentificationReview.ordered(shown, reviewed: reviewed, filter: reviewFilter) : shown
        if loadFailed {
            counts = [:]
        } else if showsReview, reviewFilter != .all {
            // Les segments suivent l'onglet de revue ; avant la dernière page, aucun nombre exact.
            counts = hasMore ? [:] : Self.tabCounts(items: items, reviewed: reviewed, reviewFilter: reviewFilter)
        } else if let totals, !conflictOnly {
            // Les totaux du serveur comptent toute la liste, même avant la dernière page.
            counts = [.all: totals.nodes, .lte: totals.enb, .nr: totals.gnb]
        } else if !hasMore {
            counts = Dictionary(uniqueKeysWithValues: Filter.allCases.map { filter in
                (filter, IdentifiedNodeGroup.group(items(for: filter)).filter { $0.kind != .unassigned }.count)
            })
        } else {
            counts = [:]
        }
    }

    /// Nombre de dossiers de chaque segment 4G / 5G, dans l'onglet de revue choisi.
    static func tabCounts(items: [MyIdentification], reviewed: [String: IdentificationReview.Reviewed],
                          reviewFilter: IdentificationReview.Filter) -> [Filter: Int] {
        Dictionary(uniqueKeysWithValues: Filter.allCases.map { filter in
            let scoped = items.filter { item in
                switch filter {
                case .all: return true
                case .lte: return item.kind == .enb || item.techLabel == "4G"
                case .nr: return item.kind == .gnb || item.techLabel == "5G"
                }
            }
            let groups = IdentificationReview.ordered(IdentifiedNodeGroup.group(scoped), reviewed: reviewed, filter: reviewFilter)
            return (filter, groups.filter { $0.kind != .unassigned }.count)
        })
    }

    func load() async {
        generation += 1
        let current = generation
        isLoading = true
        errorMessage = nil
        loadMoreError = nil
        defer { if current == generation { isLoading = false } }
        // La liste à vérifier se relit avec la première page, après chaque geste (contrat §1).
        let flags = Task { await loadReviewFlags() }
        defer { flags.cancel() }
        do {
            let page = try await service.minePage(cursor: nil, conflictOnly: conflictOnly, includeRelated: true, limit: nil)
            guard current == generation else { return }
            items = page.identifications
            nextCursor = page.nextCursor
            totals = page.totals
            checks = page.checks
            restartAdvised = page.restartAdvised
            pagesReceived += 1
            rebuild()
        } catch {
            guard current == generation else { return }
            if !error.isCancellation { errorMessage = error.userFacingMessage; rebuild() }
        }
        await flags.value
    }

    /// Lit la liste à vérifier. Un échec garde l'état d'avant et le dit ; une annulation (service
    /// sans revue) ne dit rien.
    func loadReviewFlags() async {
        do {
            reviewFlags = try await service.reviewFlags()
            reviewFlagsFailed = false
        } catch {
            guard !error.isCancellation else { return }
            reviewFlagsFailed = true
        }
        rebuild()
    }

    /// Dossier d'une ligne de la liste ou de la fiche.
    func group(for item: MyIdentification) -> IdentifiedNodeGroup? {
        groupsById[IdentifiedNodeGroup.node(of: item).key]
    }

    func review(for item: MyIdentification) -> IdentificationReview.Reviewed? {
        reviewed[IdentifiedNodeGroup.node(of: item).key]
    }

    /// « Tout est correct » : revue servie, dossier eNB/gNB d'un opérateur connu, pas encore vérifié.
    func canKeep(_ item: MyIdentification) -> Bool {
        guard reviewSupported, let group = group(for: item), group.kind == .enb || group.kind == .gnb,
              !(group.representative.operatorName ?? "").isEmpty else { return false }
        return reviewed[group.id]?.state != .verified
    }

    /// Garde le dossier tel quel, puis relit la liste. Vrai si le dossier est gardé.
    func keep(_ item: MyIdentification) async -> Bool {
        guard canKeep(item), let group = group(for: item), let operatorName = group.representative.operatorName else { return false }
        keepingGroupId = group.id
        defer { keepingGroupId = nil }
        do {
            _ = try await service.keepReview(
                siteId: group.representative.siteId, operatorName: operatorName,
                enb: group.kind == .enb ? group.nodeValue : nil, gnb: group.kind == .gnb ? group.nodeValue : nil
            )
            toast = String(localized: "Dossier vérifié")
            Haptics.success()
            await load()
            return true
        } catch APIError.http(404, "IDENTIFICATION_NOT_FOUND"?, _, _, _) {
            toast = String(localized: "Cette identification a changé : la liste est relue.")
            Haptics.error()
            await load()
            return false
        } catch {
            guard !error.isCancellation else { return false }
            // 429 : le quota des corrections, passager ; le message donne l'attente servie.
            if case APIError.http(429, _, _, _, _) = error {
                toast = error.userFacingMessage
            } else {
                toast = String(localized: "Impossible de garder cette identification telle quelle.")
            }
            Haptics.error()
            return false
        }
    }

    /// Page suivante, demandée quand la fin de la liste apparaît.
    func loadMore() async {
        guard let cursor = nextCursor, !isLoadingMore, !isLoading else { return }
        let current = generation
        isLoadingMore = true
        loadMoreError = nil
        defer { if current == generation { isLoadingMore = false } }
        do {
            let page = try await service.minePage(cursor: cursor, conflictOnly: conflictOnly, includeRelated: true, limit: nil)
            guard current == generation else { return }
            let known = Set(items.map(\.id))
            items += page.identifications.filter { !known.contains($0.id) }
            nextCursor = page.nextCursor
            checks = checks.merged(with: page.checks)
            restartAdvised = restartAdvised || page.restartAdvised
            restartedForInvalidCursor = false
            pagesReceived += 1
            rebuild()
        } catch APIError.http(400, "INVALID_CURSOR"?, _, _, _) {
            guard current == generation else { return }
            // Curseur périmé : on repart une fois de la première page, sans message. Un
            // second refus juste après la reprise s'affiche, pour ne pas boucler.
            guard !restartedForInvalidCursor else {
                loadMoreError = String(localized: "Impossible de charger la suite")
                return
            }
            restartedForInvalidCursor = true
            isLoadingMore = false
            await load()
        } catch {
            guard current == generation, !error.isCancellation else { return }
            loadMoreError = error.userFacingMessage
        }
    }

    /// Bascule le filtre serveur des conflits et recharge depuis la première page.
    func setConflictOnly(_ value: Bool) async {
        guard value != conflictOnly else { return }
        conflictOnly = value
        items = []
        nextCursor = nil
        rebuild()
        await load()
    }

    func withdraw(_ item: MyIdentification) async {
        withdrawingId = item.id
        defer { withdrawingId = nil }
        do {
            let result = try await service.withdraw(
                siteId: item.siteId,
                enb: item.enb, gnb: item.gnb,
                pci: item.pciValue,
                cellId: item.cellId, ci: item.ci,
                tech: item.tech, reason: nil
            )
            if result.changed {
                await load()
                toast = String(localized: "Identification retirée")
                Haptics.success()
            } else {
                toast = result.success ? IdentificationCorrectionText.nothingChanged : String(localized: "Retrait impossible")
                Haptics.error()
            }
        } catch {
            // En toast, visible à la fermeture de la fiche : la ligne d'erreur en
            // bas de liste passait inaperçue et laissait croire au retrait.
            toast = IdentificationCorrectionText.failure(error)
            Haptics.error()
        }
    }

    /// Une erreur garde la liste déjà reçue.
    func loadDeclarations() async {
        do {
            declarations = try await service.myOperatorDeclarations()
            declarationsUnavailable = false
        } catch {
            if !error.isCancellation { declarationsUnavailable = true }
        }
    }

    /// `DELETE` de l'auteur, puis la liste relue : la ligne passe à « Retirée ».
    func withdrawDeclaration(_ declaration: MyOperatorDeclaration) async {
        withdrawingDeclarationId = declaration.id
        defer { withdrawingDeclarationId = nil }
        let name = MyOperatorDeclarationText.operatorName(declaration.operatorKey)
        do {
            if try await service.withdrawOperatorDeclaration(siteId: declaration.siteId, id: declaration.id) {
                toast = String(localized: "\(name) est retiré de ce support.")
                Haptics.success()
            } else {
                toast = String(localized: "Cette déclaration n’est plus active.")
                Haptics.error()
            }
            await loadDeclarations()
        } catch {
            if error.isCancellation { return }
            toast = String(localized: "Le retrait n’a pas abouti. Réessaie.")
            Haptics.error()
        }
    }

    /// Suppression DÉFINITIVE (hard delete) des contributions solo de l'utilisateur.
    /// Les lignes confirmées par autrui sont seulement retirées (soft) côté serveur —
    /// on l'indique alors dans le toast pour ne pas laisser croire à un effacement total.
    func delete(_ item: MyIdentification) async {
        withdrawingId = item.id
        defer { withdrawingId = nil }
        do {
            let result = try await service.delete(
                siteId: item.siteId,
                enb: item.enb, gnb: item.gnb,
                pci: item.pciValue,
                cellId: item.cellId, ci: item.ci,
                tech: item.tech, reason: nil
            )
            if result.changed {
                await load()
                toast = (result.deleted == 0 && result.softWithdrawn > 0)
                    ? String(localized: "Retirée : des cellules sont confirmées par d’autres")
                    : String(localized: "Identification supprimée")
                Haptics.success()
            } else {
                toast = result.success ? IdentificationCorrectionText.nothingChanged : String(localized: "Suppression impossible")
                Haptics.error()
            }
        } catch {
            // En toast, visible à la fermeture de la fiche : la ligne d'erreur en
            // bas de liste passait inaperçue et laissait croire au retrait.
            toast = IdentificationCorrectionText.failure(error)
            Haptics.error()
        }
    }
}

/// « Mes identifications » — les cellules→sites que l'utilisateur a identifiées
/// (compte partagé : inclut celles faites sur Android). Consultation + retrait.
struct MyIdentificationsView: View {
    /// Faux dans « ton espace », où aucun dock ne se pose sous l'écran (relecture du 17/12).
    @Environment(\.sqHasDock) private var hasDock
    @StateObject private var model: MyIdentificationsViewModel
    @State private var pendingWithdraw: MyIdentification?
    @State private var selected: MyIdentification?
    @State private var pendingDeclarationWithdraw: MyOperatorDeclaration?

    init(service: IdentifyServicing) {
        _model = StateObject(wrappedValue: MyIdentificationsViewModel(service: service))
    }

    var body: some View {
        List {
            SQListPageTitle { header }
            Section {
                // Revue (21/12) : « À vérifier » d'abord, comme le web et Android.
                if model.showsReview && !model.loadFailed {
                    SQSegmentedFilter(
                        selection: Binding(get: { model.reviewFilter }, set: { model.chosenReviewFilter = $0 }),
                        options: reviewFilters.map { filter in
                            (value: filter, label: reviewSegmentLabel(filter), icon: String?.none)
                        }
                    )
                    .accessibilityIdentifier("identifications.review.filter")
                    .listRowInsets(EdgeInsets(top: SQSpace.xs, leading: -SQSpace.lg, bottom: SQSpace.xs, trailing: -SQSpace.lg))
                    .listRowBackground(Color.clear)
                }
                if !model.loadFailed {
                    SQSegmentedFilter(
                        selection: $model.filter,
                        options: MyIdentificationsViewModel.Filter.allCases.map { filter in
                            (value: filter, label: segmentLabel(filter), icon: String?.none)
                        }
                    )
                    .accessibilityIdentifier("identifications.filter")
                    // Le segment ajoute sa propre marge latérale de 16 pt : on la compense.
                    .listRowInsets(EdgeInsets(top: SQSpace.xs, leading: -SQSpace.lg, bottom: SQSpace.xs, trailing: -SQSpace.lg))
                    .listRowBackground(Color.clear)
                }

                Group {
                    // Échec de la première lecture : un seul message, celui de l'erreur plus bas, avec « Réessayer ».
                    if model.loadFailed {
                        EmptyView()
                    } else if model.conflictOnly {
                        conflictFilterNote
                    } else if let count = model.conflictCount, count > 0 {
                        conflictNote(count)
                    } else if model.conflictCheckUnavailable && !model.items.isEmpty {
                        notice(String(localized: "Vérification des conflits indisponible pour le moment."),
                               systemImage: "questionmark.circle", identifier: "identifications.conflictsUnavailable")
                    }
                    if model.restartAdvised && !model.loadFailed {
                        restartNote
                    }
                    if model.reviewFlagsFailed && !model.loadFailed {
                        notice(String(localized: "La liste à vérifier n’a pas pu être lue : un dossier peut sembler vérifié alors qu’un contrôle l’attend encore."),
                               systemImage: "questionmark.circle", identifier: "identifications.reviewUnavailable")
                    }
                    if model.declarationsUnavailable && model.declarations.isEmpty && !model.loadFailed {
                        notice(String(localized: "Déclarations d’opérateurs indisponibles pour le moment."),
                               systemImage: "questionmark.circle", identifier: "identifications.declarationsUnavailable")
                    }
                }
                .listRowInsets(EdgeInsets(top: SQSpace.xs, leading: 0, bottom: SQSpace.xs, trailing: 0))
                .listRowBackground(Color.clear)
            }
            .listRowSeparator(.hidden)

            // Toutes les déclarations, sous le seul filtre « Toutes » : elles ne sont ni 4G ni 5G
            // à elles seules, et aucune n'est en conflit.
            if model.filter == .all && !model.conflictOnly && !model.declarations.isEmpty
                && (!model.showsReview || model.reviewFilter == .all) {
                Section {
                    ForEach(model.declarations) { declaration in
                        MyOperatorDeclarationRow(
                            declaration: declaration,
                            isWithdrawing: model.withdrawingDeclarationId == declaration.id,
                            onWithdraw: { pendingDeclarationWithdraw = declaration }
                        )
                        .listRowBackground(SQColor.surface)
                        .listRowSeparatorTint(SQColor.separator)
                    }
                } header: {
                    Text("Mes déclarations").sqKicker()
                        .accessibilityIdentifier("identifications.declarations")
                }
            }

            if model.filteredGroups.isEmpty && !model.isLoading, let errorMessage = model.errorMessage {
                // Un échec n'est pas une liste vide : « Aucune identification »
                // au-dessus de l'erreur se contredisait (AF-RAD-16).
                ErrorStateView(title: "Identifications indisponibles", message: errorMessage) {
                    Task { await model.load() }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } else if model.filteredGroups.isEmpty && !model.isLoading && !model.hasMore {
                // Tant qu'il reste des pages, une liste vide ne conclut rien : la ligne « suite » les charge.
                Group {
                    if model.showsReview && model.reviewFilter == .priority {
                        reviewDoneState
                    } else if model.showsReview && model.reviewFilter == .verified {
                        EmptyStateView(title: "Aucun dossier vérifié", message: "Touche « Tout est correct » dans un dossier pour le marquer vérifié.",
                                       systemImage: "checkmark.seal")
                    } else {
                        emptyState
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } else {
                ForEach(model.filteredGroups) { group in
                    Section {
                        // Sans nœud, aucune ligne ne représente le groupe : seules ses
                        // cellules s'ouvrent et se retirent.
                        if group.kind != .unassigned {
                            Button {
                                selected = group.representative
                            } label: {
                                IdentificationNodeRow(group: group, isWithdrawing: model.withdrawingId == group.representative.id,
                                                      state: model.showsReview ? model.reviewed[group.id]?.state : nil)
                            }
                                .buttonStyle(.plain)
                                .listRowBackground(SQColor.surface)
                                .listRowSeparatorTint(SQColor.separator)
                                .contentShape(Rectangle())
                                .accessibilityHint("Ouvre le détail de cette identification")
                                .accessibilityIdentifier("identifications.node.\(group.id)")
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        pendingWithdraw = group.representative
                                    } label: {
                                        Label("Retirer", systemImage: "trash")
                                    }
                                }
                        }

                        ForEach(group.cells) { cell in
                            Button {
                                selected = cell.source
                            } label: {
                                IdentificationCellRow(
                                    cell: cell,
                                    isWithdrawing: model.withdrawingId == cell.source.id,
                                    indented: group.kind != .unassigned
                                )
                            }
                                .buttonStyle(.plain)
                                .listRowBackground(SQColor.surface)
                                .listRowSeparatorTint(SQColor.separator)
                                .contentShape(Rectangle())
                                .accessibilityHint("Ouvre le détail de cette cellule")
                                .accessibilityIdentifier("identifications.cell.\(cell.id)")
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        pendingWithdraw = cell.source
                                    } label: {
                                        Label("Retirer", systemImage: "trash")
                                    }
                                }
                        }

                        if group.cellsTruncated {
                            Text("Seules les 4 000 cellules les plus récentes de ce nœud sont affichées.")
                                .font(SQType.caption)
                                .foregroundStyle(SQColor.labelSecondary)
                                .padding(.leading, IdentificationNodeRow.textInset)
                                .listRowBackground(SQColor.surface)
                        }

                        if group.cells.isEmpty {
                            Text("Aucun identifiant de cellule (PCI/CI) associé à cette antenne.")
                                .font(SQType.caption)
                                .foregroundStyle(SQColor.labelSecondary)
                                .padding(.leading, IdentificationNodeRow.textInset)
                                .listRowBackground(SQColor.surface)
                        }
                    } header: {
                        if group.kind == .unassigned {
                            Text(group.title).sqKicker()
                        }
                    }
                }
            }

            if model.hasMore || model.loadMoreError != nil {
                loadMoreRow
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            if let errorMessage = model.errorMessage, !model.filteredGroups.isEmpty {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.dangerInk)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .modifier(CompactListMargins())
        .scrollContentBackground(.hidden)
        .sqReadableWidth()
        .signalQuestBackground()
        .navigationTitle("Mes identifications")
        .sqPageBar(title: "Mes identifications", backIdentifier: "identifications.back")
        .sqRefreshable {
            await model.load()
            await model.loadDeclarations()
        }
        .overlay {
            if model.isLoading && model.items.isEmpty { SQSpinner().tint(SQColor.brandRed) }
        }
        .task {
            // Banc : le message passager sans retirer d'identification.
            if AppEnvironment.showsBottomNoticesQA { model.toast = String(localized: "Identification retirée") }
            if model.items.isEmpty { await model.load() }
        }
        .task { await model.loadDeclarations() }
        .alert(
            Text(verbatim: pendingDeclarationWithdraw.map {
                String(localized: "Retirer \(MyOperatorDeclarationText.operatorName($0.operatorKey)) de ce support ?")
            } ?? ""),
            isPresented: Binding(get: { pendingDeclarationWithdraw != nil }, set: { if !$0 { pendingDeclarationWithdraw = nil } }),
            presenting: pendingDeclarationWithdraw
        ) { declaration in
            Button("Retirer", role: .destructive) {
                pendingDeclarationWithdraw = nil
                Task { await model.withdrawDeclaration(declaration) }
            }
            Button("Garder", role: .cancel) { pendingDeclarationWithdraw = nil }
        } message: { _ in
            Text("Il disparaît de la fiche. Tes identifications restent.")
        }
        .sqConfirmation(
            "Retirer cette identification ?",
            isPresented: Binding(get: { pendingWithdraw != nil }, set: { if !$0 { pendingWithdraw = nil } }),
            presenting: pendingWithdraw
        ) { item in
            SQAction("Retirer", role: .destructive) {
                Task { await model.withdraw(item); pendingWithdraw = nil }
            }
        } message: { item in
            Text("« \(item.nodeLabel) » ne te sera plus attribuée. Tu pourras la ré-identifier.")
        }
        .sqPresent(item: $selected) { item in
            IdentificationDetailSheet(
                item: item,
                checks: model.checks,
                isWithdrawing: model.withdrawingId == item.id,
                onWithdraw: {
                    Task {
                        await model.withdraw(item)
                        selected = nil
                    }
                },
                onDelete: {
                    Task {
                        await model.delete(item)
                        selected = nil
                    }
                },
                onChanged: {
                    selected = nil
                    Task { await model.load() }
                },
                onStale: { Task { await model.load() } },
                review: model.showsReview ? model.review(for: item) : nil,
                nodeCells: model.group(for: item)?.cells ?? [],
                canKeep: model.canKeep(item),
                isKeeping: model.keepingGroupId != nil && model.keepingGroupId == model.group(for: item)?.id,
                onKeep: {
                    Task { if await model.keep(item) { selected = nil } }
                }
            )
        }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                Text(toast)
                    .font(SQFont.body(13, .semibold))
                    .foregroundStyle(SQColor.onInk)
                    .padding(.horizontal, SQSpace.md).padding(.vertical, SQSpace.sm)
                    .sqGlassFill(SQColor.label, tint: SQColor.label, in: Capsule(style: .continuous), interactive: false)
                    .sqHaloShadowCard()
                    // Posé après le fond de page, il se calait derrière le dock.
                    .padding(.bottom, SQDock.floatingOverlayInset(SQSpace.lg, hasDock: hasDock))
                    .accessibilityIdentifier("identifications.toast")
                    .sqAnnounce(toast)
                    // Un message qui en remplace un autre relance la minuterie.
                    .task(id: toast) {
                        guard !AppEnvironment.showsBottomNoticesQA,
                              (try? await Task.sleep(nanoseconds: 2_200_000_000)) != nil else { return }
                        model.toast = nil
                    }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            SQPageTitle(title: "Mes identifications",
                        subtitle: Text("Les antennes que tu as reliées à un site, ici et sur Android."),
                        identifier: "identifications.title")
            if model.showsReview {
                Text(verbatim: reviewSummary)
                    .font(SQType.caption(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("identifications.review.summary")
            }
        }
    }

    /// « Toutes · 14 » : le nombre n'apparaît qu'une fois la liste chargée. Sous les onglets de
    /// revue, « Toutes » y devient « 4G et 5G » : deux « Toutes » se seraient confondus.
    private func segmentLabel(_ filter: MyIdentificationsViewModel.Filter) -> String {
        let label = filter == .all && model.showsReview ? String(localized: "4G et 5G") : filter.label
        guard let count = model.counts[filter] else { return label }
        return "\(label) · \(count.formatted())"
    }

    /// « Vérifiées » n'existe qu'avec la revue servie.
    private var reviewFilters: [IdentificationReview.Filter] {
        model.reviewSupported ? [.priority, .all, .verified] : [.priority, .all]
    }

    /// « À vérifier · 3 », compté en dossiers.
    private func reviewSegmentLabel(_ filter: IdentificationReview.Filter) -> String {
        let counts = model.reviewCounts
        switch filter {
        case .priority: return "\(String(localized: "À vérifier")) · \(counts.priority.formatted())"
        case .all: return "\(String(localized: "Toutes")) · \(counts.total.formatted())"
        case .verified: return "\(String(localized: "Vérifiées")) · \(counts.verified.formatted())"
        }
    }

    /// « Supports : 12 · Vérifiées : 5 sur 20 » ; la progression attend la revue servie.
    private var reviewSummary: String {
        var parts = [String(localized: "Supports : \(model.supportCount)")]
        if model.reviewSupported {
            parts.append(String(localized: "Vérifiées : \(model.reviewCounts.verified) sur \(model.reviewCounts.total)"))
        }
        return parts.joined(separator: " · ")
    }

    /// Plus rien à vérifier : un merci, et le chemin vers toute la liste.
    private var reviewDoneState: some View {
        VStack(spacing: SQSpace.md) {
            EmptyStateView(title: "Tout est vérifié, merci", message: "Tu peux revenir ici à tout moment.",
                           systemImage: "checkmark.seal")
            GradientButton("Voir toutes mes identifications", systemImage: "list.bullet", style: .secondary) {
                model.chosenReviewFilter = .all
            }
            .accessibilityIdentifier("identifications.review.showAll")
        }
    }

    /// Compte tous les conflits (totaux du serveur) ; le toucher n'affiche qu'eux.
    private func conflictNote(_ count: Int) -> some View {
        Button {
            Haptics.selection()
            Task { await model.setConflictOnly(true) }
        } label: {
            HStack(alignment: .top, spacing: SQSpace.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(OutageTint.degradedInk)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    // AttributedString : le gras d'une variante plurielle n'est pas interprété par Text.
                    Text(AttributedString(localized: "**\(count) identification en conflit** : un autre site a plus de validations sur cette antenne. Vérifie-la ou retire-la."))
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.label)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Afficher seulement les conflits")
                        .font(SQFont.body(13, .semibold, relativeTo: .caption))
                        .foregroundStyle(SQColor.accentInk)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
            .padding(SQSpace.md)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(SQColor.warningSoft, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("identifications.conflicts")
    }

    /// Filtre des conflits actif : on le dit, et on permet d'en sortir.
    private var conflictFilterNote: some View {
        HStack(spacing: SQSpace.sm) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .foregroundStyle(OutageTint.degradedInk)
                .accessibilityHidden(true)
            Text("Seulement les antennes en conflit")
                .font(SQType.caption)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Tout afficher") {
                Haptics.selection()
                Task { await model.setConflictOnly(false) }
            }
            .font(SQFont.body(13, .semibold, relativeTo: .caption))
            .foregroundStyle(SQColor.accentInk)
            .frame(minHeight: 44)
            .accessibilityIdentifier("identifications.showAll")
        }
        .padding(.horizontal, SQSpace.md)
        .padding(.vertical, SQSpace.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SQColor.warningSoft, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .accessibilityIdentifier("identifications.conflictFilter")
    }

    /// La liste a bougé pendant le chargement : rien n'est perdu, mais il faut recharger.
    private var restartNote: some View {
        HStack(spacing: SQSpace.sm) {
            Image(systemName: "arrow.clockwise.circle")
                .foregroundStyle(SQColor.ink2)
                .accessibilityHidden(true)
            Text("Ta liste a changé pendant le chargement. Recharge-la pour tout voir.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Recharger") {
                Task { await model.load() }
            }
            .font(SQFont.body(13, .semibold, relativeTo: .caption))
            .foregroundStyle(SQColor.accentInk)
            .frame(minHeight: 44)
            .accessibilityIdentifier("identifications.restart")
        }
        .padding(.horizontal, SQSpace.md)
        .padding(.vertical, SQSpace.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqCardBackground(SQColor.surface, cornerRadius: SQRadius.md, elevation: .rest)
    }

    private func notice(_ text: String, systemImage: String, identifier: String) -> some View {
        Label {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage).accessibilityHidden(true)
        }
        .font(SQType.caption)
        .foregroundStyle(SQColor.labelSecondary)
        .padding(.horizontal, SQSpace.xs)
        .accessibilityIdentifier(identifier)
    }

    /// Fin de liste : la page suivante se charge dès que cette ligne apparaît.
    @ViewBuilder
    private var loadMoreRow: some View {
        if let error = model.loadMoreError {
            VStack(spacing: SQSpace.xs) {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.dangerInk)
                Button("Réessayer") { Task { await model.loadMore() } }
                    .font(SQFont.body(13, .semibold, relativeTo: .caption))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("identifications.loadMoreRetry")
            }
            .frame(maxWidth: .infinity)
        } else {
            SQSpinner()
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityLabel(Text("Chargement de la suite"))
                .accessibilityIdentifier("identifications.loadMore")
                .task(id: model.pagesReceived) { await model.loadMore() }
        }
    }

    private var emptyState: some View {
        EmptyStateView(
            title: "Aucune identification",
            message: "Identifie une antenne depuis une session ou la carte. Tes identifications, y compris depuis Android, apparaîtront ici.",
            systemImage: "checkmark.seal"
        )
    }
}

/// Pastille de génération (« 4G », « 5G ») aux couleurs de la carte et des fiches.
private struct GenerationTile: View {
    let label: String
    var size: CGFloat = 44

    @Environment(\.colorScheme) private var colorScheme

    private var color: Color { SQBrand.techColor(label == "5G" ? "5G" : "4G") }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: SQRadius.sm, style: .continuous)
                .fill(color)
            // Tuile de taille fixe : en très grand texte, « 4G » ne tenait plus et devenait « … »
            // (audit QA iOS, IOS-104). La taille du texte est plafonnée, puis il se réduit.
            Text(label)
                .font(SQFont.display(size > 48 ? 14 : 12, .bold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 3)
                .foregroundStyle(SQBrand.operatorBadgeForeground(for: color, colorScheme: colorScheme))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Pastille de signal (« Conflit », « Contesté »…) : point de couleur et mot,
/// comme les statuts du lot.
struct SignalPill: View {
    let text: LocalizedStringKey

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(SQColor.warning).frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(text)
        }
        .font(SQFont.body(12, .bold, relativeTo: .caption))
        .foregroundStyle(OutageTint.degradedInk)
        .padding(.horizontal, SQSpace.sm)
        .padding(.vertical, 3)
        .background(SQColor.warning.opacity(0.14), in: Capsule(style: .continuous))
        .fixedSize()
    }
}

private struct IdentificationNodeRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let group: IdentifiedNodeGroup
    let isWithdrawing: Bool
    /// État de revue du dossier ; nil sans revue (serveur ancien, liste non lue).
    var state: IdentificationReview.State? = nil

    /// Retrait des cellules : leur pastille s'aligne sur le texte du nœud.
    static let textInset: CGFloat = 44 + SQSpace.md

    var body: some View {
        HStack(spacing: SQSpace.md) {
            // Très grand texte : la tuile laisse sa place au texte, qui se coupait au milieu des
            // mots ; le titre (« eNB … », « gNB … ») dit déjà la génération (IOS-104).
            if !dynamicTypeSize.isAccessibilitySize {
                GenerationTile(label: group.kind == .gnb ? "5G" : "4G")
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: SQSpace.sm) {
                    Text(group.title)
                        .font(SQFont.body(15, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(SQColor.label)
                        .sqSingleLine()
                    if group.conflict {
                        SignalPill(text: "Conflit")
                    } else if group.contested {
                        SignalPill(text: "Contesté")
                    }
                }
                Text(group.subtitle)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .lineLimit(2)
                // Empilées en très grand texte : sur une ligne, elles finissaient tronquées (DEV-01).
                (dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                    : AnyLayout(HStackLayout(spacing: SQSpace.md))) {
                    if let state { ReviewStateLabel(state: state) }
                    // Aucune validation : rien, la coche ne dit pas « 0 ».
                    if group.validations > 0 {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.seal.fill").accessibilityHidden(true)
                            Text("Validée \(group.validations) fois")
                        }
                        .foregroundStyle(OutageTint.resolvedInk)
                    }
                    if !group.sectorsUnion.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "dot.radiowaves.right").accessibilityHidden(true)
                            Text("\(group.sectorsUnion.count) secteurs")
                        }
                    }
                }
                .font(SQType.micro)
                .foregroundStyle(SQColor.labelSecondary)
                // Le texte passe à la ligne plutôt que d'être coupé (IOS-104, RID-13).
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if isWithdrawing { SQSpinner() }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(SQColor.labelTertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, SQSpace.xs)
        .accessibilityElement(children: .combine)
    }
}

/// « ◆ À vérifier », « ○ Non vérifiée », « ✓ Vérifiée » : le glyphe double le mot, jamais seul.
private struct ReviewStateLabel: View {
    let state: IdentificationReview.State

    var body: some View {
        switch state {
        case .priority:
            Text(verbatim: "◆ " + String(localized: "À vérifier")).foregroundStyle(SQColor.accentInk).fontWeight(.semibold)
        case .unchecked:
            Text(verbatim: "○ " + String(localized: "Non vérifiée")).foregroundStyle(SQColor.labelSecondary)
        case .verified:
            Text(verbatim: "✓ " + String(localized: "Vérifiée")).foregroundStyle(OutageTint.resolvedInk)
        }
    }
}

private struct IdentificationCellRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let cell: IdentifiedCell
    let isWithdrawing: Bool
    var indented = true

    /// « Secteur 2 · CI 160466202 » ; plusieurs secteurs restent listés.
    private var detail: Text? {
        var parts: [Text] = []
        if cell.sectors.count == 1, let sector = cell.sectors.first {
            parts.append(Text("Secteur \(sector)"))
        } else if !cell.sectors.isEmpty {
            parts.append(Text("Secteurs \(cell.sectors.map(String.init).joined(separator: ", "))"))
        }
        if let ci = cell.ci { parts.append(Text(verbatim: "CI \(ci)").monospacedDigit()) }
        guard var line = parts.first else { return nil }
        for part in parts.dropFirst() { line = line + Text(verbatim: " · ") + part }
        return line
    }

    var body: some View {
        HStack(spacing: SQSpace.sm2) {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: "dot.radiowaves.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(SQColor.ink2)
                    .frame(width: 30, height: 30)
                    .background(SQColor.chip, in: RoundedRectangle(cornerRadius: SQRadius.sm, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: SQSpace.sm) {
                    Text(cell.label)
                        .font(SQFont.body(14, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(SQColor.label)
                    if cell.source.sectorStatus == nil, cell.source.sectorCheck?.status == .mismatch {
                        SignalPill(text: "Secteur à vérifier")
                    } else if let conflict = cell.source.cellConflict {
                        switch conflict.reason {
                        case .otherSite: SignalPill(text: "Autre support")
                        case .pciMismatch: SignalPill(text: "Autre PCI")
                        }
                    }
                }
                if let detail {
                    // Sans plafond : en très grand texte, « Secteur 2 · CI 31604737 » finissait en
                    // « CI 3… » sur deux lignes (IOS-104).
                    detail
                        .font(SQType.micro)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // SECTOR-ORIGIN : l'étiquette remplace « Secteur à vérifier » ; l'attendu reste dessous.
                if let status = cell.source.sectorStatus {
                    SectorStatusLine(status: status,
                                     expected: cell.source.sectorCheck?.status == .mismatch ? cell.source.sectorCheck?.expected : nil,
                                     own: cell.source.ownConfirmation)
                }
            }
            Spacer(minLength: 0)
            if isWithdrawing { SQSpinner() }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(SQColor.labelTertiary)
                .accessibilityHidden(true)
        }
        // Sans tuile ni icône en très grand texte, plus de retrait à aligner.
        .padding(.leading, indented && !dynamicTypeSize.isAccessibilitySize ? IdentificationNodeRow.textInset : 0)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Ce que « Corriger le secteur » ouvre : la ligne de la fiche, ou une cellule du dossier en revue.
private struct SectorCorrection: Identifiable {
    let item: MyIdentification
    /// Les lignes du même PCI, corrigées ensemble ; vide : la ligne seule.
    var cells: [MyIdentification] = []
    /// Secteur proposé à l'ouverture (écart de règle) ; le membre reste libre de choisir autre chose.
    var prefill: Int?
    var id: String { item.id }
}

/// Fiche détaillée d'une identification : tous les identifiants radio + retrait.
private struct IdentificationDetailSheet: View {
    let item: MyIdentification
    /// Contrôles de la liste : un contrôle indisponible ne vaut jamais « rien à signaler ».
    let checks: IdentificationChecks
    let isWithdrawing: Bool
    let onWithdraw: () -> Void
    var onDelete: () -> Void = {}
    var onChanged: () -> Void = {}
    /// Le consensus a bougé : la liste se recharge, la fiche reste ouverte avec le message.
    var onStale: () -> Void = {}
    /// Revue du dossier (21/12) ; nil sans revue.
    var review: IdentificationReview.Reviewed? = nil
    /// Cellules du dossier : un problème de secteur s'y corrige depuis sa ligne.
    var nodeCells: [IdentifiedCell] = []
    var canKeep = false
    var isKeeping = false
    var onKeep: () -> Void = {}
    @EnvironmentObject private var services: AppServices
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingWithdraw = false
    @State private var confirmingDelete = false
    @State private var showRemap = false
    @State private var sectorCorrection: SectorCorrection?
    @State private var adoptBusy = false
    @State private var adoptError: String?

    private var is5G: Bool { item.kind == .gnb || item.techLabel == "5G" }
    /// Ré-attribution de site : seulement pour les nœuds eNB/gNB.
    private var canRemapSite: Bool { (item.kind == .enb || item.kind == .gnb) && (item.enb != nil || item.gnb != nil) }
    /// Correction de secteur : pour les cellules (PCI/CellID).
    private var canEditSector: Bool { item.kind == .pci || item.kind == .cellid }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                header
                reviewSection
                if item.conflict {
                    conflictSection
                }
                signalsSection
                detailsCard
                if canEditSector {
                    SectorConfirmSection(item: item, expected: sectorMismatch, service: services.identify,
                                         isOnline: services.networkPath.isOnline, onChanged: onChanged)
                }
                editSection
                withdrawBlock
                dangerZone
            }
            .padding(SQSpace.lg)
        }
        .background { SQPageSurface().ignoresSafeArea() }
        // En-tête fixe : titre compact à gauche, croix à droite.
        .sqSheetBar(Text(verbatim: "Identification"), closeIdentifier: "identification.close")
        .sqPresent(isPresented: $showRemap) {
            SiteRemapSheet(
                item: item,
                antennas: services.antennas,
                identify: services.identify,
                location: services.location,
                markets: services.markets,
                onReload: { onChanged(); dismiss() },
                onDone: { _ in onChanged(); dismiss() }
            )
        }
        .sqPresent(item: $sectorCorrection) { correction in
            SectorEditSheet(
                item: correction.item,
                cells: correction.cells,
                antennas: services.antennas,
                identify: services.identify,
                prefilledSector: correction.prefill,
                onReload: { onChanged(); dismiss() },
                onDone: { onChanged(); dismiss() }
            )
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// Revue (contrat identification-review-apps-v1) : l'état du dossier, ce qu'il demande, puis
    /// « Tout est correct ». Un secteur contredit se corrige depuis sa ligne ; « Adopter ce site » reste
    /// plus bas, dans le bloc du conflit.
    @ViewBuilder
    private var reviewSection: some View {
        if let review, review.state != .verified || !review.issues.isEmpty {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                ReviewStateLabel(state: review.state)
                    .font(SQType.subhead(.semibold))
                ForEach(Array(shownIssues.enumerated()), id: \.offset) { _, issue in
                    if let correction = sectorCorrection(for: issue) {
                        Button { sectorCorrection = correction } label: {
                            issueLine(issue, action: Text("Corriger le secteur"))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("identification.review.sector")
                    } else {
                        issueLine(issue)
                    }
                }
                if canKeep {
                    GradientButton("Tout est correct", systemImage: "checkmark", isBusy: isKeeping, style: .secondary) {
                        onKeep()
                    }
                    .accessibilityIdentifier("identification.review.keep")
                    Text("Le nœud et ses cellules restent tels quels sur ce support.")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(SQSpace.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sqNoticeBackground(review.state == .priority ? SQColor.warningSoft : SQColor.fill)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("identification.review")
        }
    }

    /// Une ligne du dossier ; avec un geste, elle se touche en entier et le nomme sous la phrase.
    private func issueLine(_ issue: IdentificationReview.Issue, action: Text? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
            Image(systemName: Self.issueSymbol(issue))
                .foregroundStyle(SQColor.labelSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                Text(verbatim: Self.issueText(issue))
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                if let action {
                    action
                        .font(SQType.subhead(.semibold))
                        .foregroundStyle(SQColor.accentInk)
                }
            }
            if action != nil {
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: action == nil ? nil : 44)
        .contentShape(Rectangle())
    }

    private var shownIssues: [IdentificationReview.Issue] {
        let issues = review?.issues ?? []
        return canEditSector ? IdentificationReview.shown(issues, openedOn: item.id, in: nodeCells) : IdentificationReview.shown(issues)
    }

    /// La correction qu'ouvre une ligne de secteur.
    private func sectorCorrection(for issue: IdentificationReview.Issue) -> SectorCorrection? {
        guard case .sector(let cellId, _, _, let expected) = issue,
              let target = IdentificationReview.sectorCorrection(cellId: cellId, in: nodeCells) else { return nil }
        return SectorCorrection(item: target.item, cells: target.cells, prefill: expected)
    }

    static func issueSymbol(_ issue: IdentificationReview.Issue) -> String {
        switch issue {
        case .conflict: return "mappin.and.ellipse"
        case .sector: return "dot.radiowaves.right"
        case .audit: return "exclamationmark.circle"
        }
    }

    /// Le problème en une phrase ; le motif d'audit arrive déjà rédigé par le serveur.
    static func issueText(_ issue: IdentificationReview.Issue) -> String {
        switch issue {
        case .conflict:
            return String(localized: "Un autre support est proposé pour ce nœud.")
        case .sector(_, let pci, let current, let expected):
            let cell = pci.map { "PCI \($0)" } ?? String(localized: "Cellule")
            let stored = current.isEmpty ? String(localized: "aucun") : current.map(String.init).joined(separator: ", ")
            return String(localized: "\(cell) : secteur \(stored) enregistré. D’après la règle de l’opérateur, ce serait le secteur \(expected).")
        case .audit(let reason, _, _):
            return reason.isEmpty ? String(localized: "Une vérification est demandée.") : reason
        }
    }

    /// Conflit de consensus (MYID-TELECOM-02) : avertissement + bloc « Site communautaire »
    /// avec bouton « Adopter ce site » (parité Android).
    @ViewBuilder
    private var conflictSection: some View {
        // L'icône a sa colonne : le site communautaire et le bouton s'alignent sur le texte.
        HStack(alignment: .top, spacing: SQSpace.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(OutageTint.degradedInk)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                Text(AttributedString(localized: "**Conflit** : un autre site a plus de validations sur cette antenne."))
                    .font(SQType.subhead(.regular))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                if let consensusId = item.conflictSiteId {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Site communautaire · \(consensusId)")
                            .font(SQFont.body(14, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(SQColor.label)
                        if let line = consensusLine {
                            Text(line)
                                .font(SQType.caption)
                                .foregroundStyle(SQColor.labelSecondary)
                        }
                    }
                    // Halo ne remplit jamais un bouton de carmin : pilule carte et filet.
                    GradientButton("Adopter ce site", systemImage: "checkmark.seal", isBusy: adoptBusy, style: .secondary) {
                        Task { await adoptConsensus(toSiteId: consensusId) }
                    }
                    .accessibilityIdentifier("identification.adopt")
                    if let adoptError {
                        Text(adoptError).font(SQType.micro).foregroundStyle(SQColor.dangerInk)
                    }
                } else {
                    Text("Retire cette identification si elle est erronée.")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                }
            }
        }
        .padding(SQSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqNoticeBackground(SQColor.warningSoft)
        .accessibilityIdentifier("identification.conflict")
    }

    /// « Quai Claude-Bernard · 6 validations ».
    private var consensusLine: String? {
        let parts = [
            item.conflictSiteAddress,
            item.conflictSiteValidations.map { String(localized: "\($0) validations") }
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func adoptConsensus(toSiteId: String) async {
        adoptBusy = true
        adoptError = nil
        defer { adoptBusy = false }
        do {
            // Le serveur recalcule le consensus ; `toSiteId` est celui affiché ici.
            let result = try await services.identify.adoptConsensus(
                fromSiteId: item.siteId, toSiteId: toSiteId,
                enb: item.enb, gnb: item.gnb, operatorName: item.operatorName
            )
            if result.changed {
                Haptics.success()
                onChanged()
                dismiss()
            } else {
                adoptError = result.success ? IdentificationCorrectionText.nothingChanged : String(localized: "Adoption non appliquée.")
                Haptics.error()
            }
        } catch APIError.http(409, "CONSENSUS_TARGET_CHANGED"?, _, _, _) {
            adoptError = IdentificationCorrectionText.consensusChanged
            Haptics.error()
            onStale()
        } catch APIError.http(409, "NO_CONSENSUS_CONFLICT"?, _, _, _) {
            adoptError = IdentificationCorrectionText.noConsensus
            Haptics.error()
            onStale()
        } catch {
            adoptError = IdentificationCorrectionText.failure(error)
            Haptics.error()
        }
    }

    private var isNode: Bool { item.kind == .enb || item.kind == .gnb }

    /// Signaux v2 : contrôle indisponible, support contesté, cellule déclarée
    /// ailleurs, secteur à vérifier, nœud tronqué. Chacun en une phrase.
    @ViewBuilder
    private var signalsSection: some View {
        let notes = signalNotes
        // La revue montre déjà le secteur de cette cellule, avec sa correction : pas de second bouton.
        let reviewed = shownIssues.contains { IdentificationReview.corrects($0, itemId: item.id, in: nodeCells) }
        let mismatch = reviewed ? nil : sectorMismatch
        if !notes.isEmpty || mismatch != nil {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                ForEach(notes, id: \.self) { text in
                    HStack(alignment: .top, spacing: SQSpace.sm) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(SQColor.ink2)
                            .accessibilityHidden(true)
                        Text(verbatim: text)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let expected = mismatch {
                    HStack(alignment: .top, spacing: SQSpace.sm) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(OutageTint.degradedInk)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: SQSpace.sm) {
                            Text("D’après la règle de l’opérateur, cette cellule serait le secteur \(expected).")
                                .font(SQType.caption)
                                .foregroundStyle(SQColor.label)
                                .fixedSize(horizontal: false, vertical: true)
                            GradientButton("Corriger le secteur", style: .secondary) {
                                sectorCorrection = SectorCorrection(item: item, prefill: expected)
                            }
                            .accessibilityIdentifier("identification.sectorMismatch")
                        }
                    }
                }
            }
            .padding(SQSpace.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sqNoticeBackground(SQColor.warningSoft)
            .accessibilityIdentifier("identification.signals")
        }
    }

    /// Secteur attendu par la règle, seulement sur un écart.
    private var sectorMismatch: Int? {
        guard canEditSector, checks.sectorCheck == .ok, item.sectorCheck?.status == .mismatch else { return nil }
        return item.sectorCheck?.expected
    }

    private var signalNotes: [String] {
        var notes: [String] = []
        if isNode, !item.conflict, checks.conflict == .unavailable || item.conflictCheckUnavailable {
            notes.append(String(localized: "Vérification des conflits indisponible pour le moment."))
        }
        if isNode, let contested = item.contested {
            switch contested.reason {
            case .tie:
                notes.append(String(localized: "Ce nœud est aussi déclaré sur un autre support, à égalité de validations."))
            case .minorityElsewhere:
                notes.append(String(localized: "Ce nœud est aussi déclaré ailleurs, mais ton support reste le plus validé."))
            case nil:
                notes.append(String(localized: "Ce nœud est aussi déclaré sur un autre support."))
            }
            for site in contested.otherSites {
                notes.append("\(String(localized: "Support \(site.siteId)")) · \(String(localized: "\(site.validations) validations"))")
            }
        }
        if isNode, item.cellsTruncated {
            notes.append(String(localized: "Seules les 4 000 cellules les plus récentes de ce nœud sont affichées."))
        }
        if canEditSector {
            // Le contrôle des doublons ne porte que sur les cellules avec ECI/NCI.
            if checks.cellConflict == .unavailable, item.ci != nil {
                notes.append(String(localized: "Vérification des doublons indisponible pour le moment."))
            } else if let conflict = item.cellConflict {
                switch conflict.reason {
                case .otherSite:
                    notes.append(String(localized: "Cette cellule est déclarée sur un autre support."))
                    if let siteId = conflict.siteId {
                        notes.append(String(localized: "Support \(siteId)"))
                    }
                case .pciMismatch:
                    if let pci = conflict.pci {
                        notes.append(String(localized: "Sur ce support, cette cellule est aussi déclarée avec un autre PCI (\(pci))."))
                    } else {
                        notes.append(String(localized: "Sur ce support, cette cellule est aussi déclarée avec un autre PCI."))
                    }
                }
            }
            if checks.sectorCheck == .unavailable {
                notes.append(String(localized: "Vérification du secteur indisponible pour le moment."))
            } else if item.sectorCheck?.status == .unknown {
                notes.append(String(localized: "Le secteur ne peut pas encore être vérifié pour ce support."))
            }
        }
        if item.orphan {
            notes.append(String(localized: "Aucune de tes identifications de nœud actives ne porte cette cellule."))
        }
        return notes
    }

    @ViewBuilder
    private var editSection: some View {
        if canRemapSite || canEditSector {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                Text("Corriger").sqKicker().accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    if canRemapSite {
                        editRow(
                            title: "Corriger le site",
                            subtitle: "Choisir le bon site sur la carte",
                            icon: "mappin.and.ellipse",
                            identifier: "identification.remap"
                        ) { showRemap = true }
                    }
                    if canRemapSite && canEditSector {
                        Divider().overlay(SQColor.separator).padding(.leading, 64)
                    }
                    if canEditSector {
                        editRow(
                            title: "Corriger le secteur",
                            subtitle: "Toucher le bon secteur sur le radar",
                            icon: "dot.radiowaves.right",
                            identifier: "identification.sector"
                        ) { sectorCorrection = SectorCorrection(item: item) }
                    }
                }
                .sqCardBackground(SQColor.surface, cornerRadius: SQRadius.lg, elevation: .rest)
            }
        }
    }

    private func editRow(title: LocalizedStringKey, subtitle: LocalizedStringKey, icon: String,
                         identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: SQSpace.md) {
                IdentificationIconTile(systemImage: icon)
                VStack(alignment: .leading, spacing: SQSpace.xxs) {
                    Text(title).font(SQType.subhead(.semibold)).foregroundStyle(SQColor.label)
                    Text(subtitle).font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, SQSpace.md)
            .padding(.vertical, SQSpace.sm)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityIdentifier(identifier)
    }

    private var header: some View {
        HStack(spacing: SQSpace.md) {
            GenerationTile(label: is5G ? "5G" : "4G", size: 52)
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                Text(item.operatorDisplayName ?? String(localized: "Opérateur inconnu"))
                    .font(SQFont.display(20, .bold))
                    .foregroundStyle(SQColor.label)
                Text(item.nodeLabel)
                    .font(SQType.subhead)
                    .monospacedDigit()
                    .foregroundStyle(SQColor.labelSecondary)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    private var detailsCard: some View {
        VStack(spacing: SQSpace.sm) {
            SQFactRow(label: "Validations", value: item.validations.formatted())
            if !item.sectors.isEmpty {
                SQFactRow(label: "Secteurs", value: item.sectors.map(String.init).joined(separator: ", "))
            }
            if let band = item.band { SQFactRow(label: "Bande", value: SQUnits.band(band, technology: item.tech ?? (item.type == "gnb" ? "NR" : nil))) }
            if let ci = item.ci { SQFactRow(label: "CI / ECI", value: ci) }
            if let mcc = mccMnc { SQFactRow(label: "MCC / MNC", value: mcc) }
            if let market = item.marketCode { SQFactRow(label: "Marché", value: market) }
            if let source = sourceLabel { SQFactRow(label: "Source", value: source) }
            SQFactRow(label: "Identifiant site", value: item.siteId)
            if let created = item.createdAt { SQFactRow(label: "Créée le", value: created.sqFormatted(date: .medium)) }
            if let validated = item.lastValidated { SQFactRow(label: "Dernière validation", value: validated.sqFormatted(date: .medium)) }
        }
        .padding(.horizontal, SQSpace.md)
        .padding(.vertical, SQSpace.md)
        .sqCardBackground(SQColor.surface, cornerRadius: SQRadius.lg, elevation: .rest)
        .accessibilityIdentifier("identification.details")
    }

    private var mccMnc: String? {
        guard item.operatorMcc != nil || item.operatorMnc != nil else { return nil }
        let mcc = item.operatorMcc.map(String.init) ?? "—"
        let mnc = item.operatorMnc.map(String.init) ?? "—"
        return "\(mcc) / \(mnc)"
    }

    /// « iPhone », « Manuelle »… plutôt que la valeur brute du serveur. La source se
    /// lit sur chaque ligne : un nœud peut porter des cellules de sources différentes.
    private var sourceLabel: String? {
        guard let source = item.source, !source.isEmpty else { return nil }
        switch source.lowercased() {
        case "ios", "iphone": return "iPhone"
        case "android": return "Android"
        case "manual", "manuel": return String(localized: "Manuelle")
        case "auto": return String(localized: "Automatique")
        case "auto_capture": return String(localized: "Capture automatique")
        // Imports de logs externes (NetMonster, eNB Analytics…) : provenance honnête.
        case let value where value.contains("sync") || value.contains("import"): return "Import"
        default: return source
        }
    }

    private var withdrawBlock: some View {
        VStack(spacing: SQSpace.xs) {
            GradientButton(
                "Retirer cette identification",
                systemImage: "trash",
                isBusy: isWithdrawing,
                style: .destructive
            ) {
                confirmingWithdraw = true
            }
            .accessibilityIdentifier("identification.withdraw")
            .sqConfirmation("Retirer cette identification ?", isPresented: $confirmingWithdraw) {
                SQAction("Retirer", role: .destructive, action: onWithdraw)
            } message: {
                Text("« \(item.nodeLabel) » ne te sera plus attribuée. Tu pourras la ré-identifier.")
            }
            Text("Réversible : tu peux ré-identifier ce site.")
                .font(SQType.micro)
                .foregroundStyle(SQColor.labelSecondary)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
        }
    }

    /// Geste irréversible (hard delete owner-scoped), à part du retrait : le serveur
    /// n'efface que les lignes solo et retire en soft celles confirmées par d'autres.
    private var dangerZone: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text("Zone sensible").sqKicker().accessibilityAddTraits(.isHeader)
            Button {
                confirmingDelete = true
            } label: {
                HStack(spacing: SQSpace.md) {
                    IdentificationIconTile(systemImage: "trash.slash", tint: SQColor.dangerInk, fill: SQColor.dangerSoft)
                    VStack(alignment: .leading, spacing: SQSpace.xxs) {
                        Text("Supprimer définitivement")
                            .font(SQType.subhead(.semibold))
                            .foregroundStyle(SQColor.dangerInk)
                        Text("Irréversible. Les cellules confirmées par d’autres sont seulement retirées.")
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if isWithdrawing { SQSpinner().tint(SQColor.danger) }
                }
                .padding(.horizontal, SQSpace.md)
                .padding(.vertical, SQSpace.sm)
                .frame(minHeight: 56)
                .contentShape(Rectangle())
                .sqCardBackground(SQColor.surface, cornerRadius: SQRadius.lg, elevation: .rest)
            }
            .buttonStyle(SQPressButtonStyle())
            .disabled(isWithdrawing)
            .accessibilityIdentifier("identification.delete")
            .sqConfirmation("Supprimer définitivement ?", isPresented: $confirmingDelete) {
                SQAction("Supprimer définitivement", role: .destructive, action: onDelete)
            } message: {
                Text("« \(item.nodeLabel) » sera effacée définitivement. Les cellules confirmées par d’autres seront seulement retirées.")
            }
        }
        .padding(.top, SQSpace.md)
    }
}

/// Tuile d'icône d'une rangée Halo (`ListRow`) : 38 pt, coins de tuile, icône à l'encre
/// secondaire sur la puce ; le carmin reste à l'identité et à la sélection.
private struct IdentificationIconTile: View {
    let systemImage: String
    var tint: Color = SQColor.ink2
    var fill: Color = SQColor.chip

    var body: some View {
        Image(systemName: systemImage)
            .font(SQFont.body(16, .semibold, relativeTo: .body))
            .foregroundStyle(tint)
            .frame(width: 38, height: 38)
            .background(fill, in: RoundedRectangle(cornerRadius: SQRadius.iconTile, style: .continuous))
            .accessibilityHidden(true)
    }
}

private extension View {
    /// Fond d'un encadré Halo (`Notice`) : 14 pt de coins, ton doux, filet en « Noir intense ».
    func sqNoticeBackground(_ fill: Color) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
                    .strokeBorder(SQOledPalette.cardStroke, lineWidth: 1)
            }
    }
}
