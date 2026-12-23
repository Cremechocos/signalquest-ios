import CoreLocation
import SwiftUI

// Exploration du réseau social : hashtags tendance (flux filtré),
// suggestions d'utilisateurs à suivre et recherche d'utilisateurs.

@MainActor
final class ExploreViewModel: ObservableObject {
    @Published var trending: [TrendingHashtag] = []
    @Published var suggestions: [SocialFeedAuthor] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    /// Échec d'une action (suivre, page suivante) : bandeau passager, pas
    /// « Exploration indisponible » (SOC-14).
    @Published var actionError: String?

    // Recherche d'utilisateurs
    @Published var searchText = ""
    @Published var searchResults: [SocialUserSearchResult] = []
    /// Publications correspondant à la recherche — jusqu'ici jamais peuplées.
    @Published var searchPosts: [UnifiedSocialFeedItem] = []
    /// Publications classées par pertinence (/api/social/search, choix d'Alexandre du 01/12) ;
    /// nil quand la recherche classée ne s'applique pas ou a échoué : `searchPosts` prend le relais.
    @Published var searchHits: [SocialSearchHit]?
    /// Lieux et antennes trouvés en même temps (plan 3, vague 2) : la même
    /// recherche mène aussi à la carte.
    @Published var searchPlaces: [PlaceResult] = []
    @Published var searchSites: [AntennaSite] = []
    /// Recherche unique (lot 3, 16/12) : les conversations par leur nom, puis les messages qui
    /// contiennent le mot (hors conversations chiffrées). Pour un membre connecté seulement.
    @Published var searchConversations: [MessageConversation] = []
    @Published var searchMessageHits: [MessageSearchResult] = []
    /// Posé par la vue : la messagerie vit dans l'environnement.
    var messages: MessagesServicing?
    /// Posé par la vue : le compte connecté ; nil pour un invité, qui ne cherche pas dans les messages.
    var memberId: String?
    /// Conversations lues une fois par ouverture de la recherche, filtrées ensuite à chaque frappe.
    private var conversationsCache: [MessageConversation]?
    @Published var isSearching = false
    /// Échec de LA recherche en cours, distinct de l'échec de la page : il
    /// s'efface à la recherche suivante (AF-FIL-08).
    @Published var searchError: String?
    /// Posé par la vue : le service des antennes vit dans l'environnement.
    var antennas: AntennasServicing?
    /// Posé par la vue : borne la recherche de lieux autour de l'utilisateur.
    var location: LocationService?

    // Flux filtré par hashtag
    @Published var selectedHashtag: String?
    @Published var hashtagItems: [UnifiedSocialFeedItem] = []
    @Published var hashtagCursor: String?
    @Published var isLoadingHashtag = false
    /// Hashtags suivis (sans `#`), lus une fois : Suivre n'existait nulle part
    /// alors que les Préférences y renvoient (AF-FIL-09).
    @Published private(set) var followedHashtags: Set<String>?
    @Published private(set) var isTogglingHashtagFollow = false
    @Published var isLoadingMoreHashtag = false

    // Etat optimiste des follows déclenchés depuis les suggestions
    // (surcharge locale par-dessus author.isFollowing).
    @Published var followOverrides: [String: Bool] = [:]
    @Published var followBusyIds: Set<String> = []

    private let service: SocialFeedServicing
    private var searchTask: Task<Void, Never>?

    init(service: SocialFeedServicing) {
        self.service = service
    }

    /// Publications ouvertes hors des listes de l'écran (résultat classé absent des cartes, post
    /// cité) : leur fiche suit aussi les actions ; sans elles, un « j'aime » donné dans la fiche
    /// n'y apparaissait pas et le toucher suivant le retirait sans rien montrer (IOS-113).
    @Published private(set) var openedPosts: [UnifiedSocialFeedItem] = []

    /// Garde une publication ouverte hors des listes (les 20 dernières).
    func remember(_ item: UnifiedSocialFeedItem) {
        openedPosts.removeAll { $0.id == item.id }
        openedPosts.append(item)
        if openedPosts.count > 20 { openedPosts.removeFirst(openedPosts.count - 20) }
    }

    /// Reporte des interactions confirmées par le serveur sur les listes affichées.
    func accept(_ item: UnifiedSocialFeedItem) {
        searchPosts = searchPosts.map { $0.id == item.id ? $0.adoptingInteractions(from: item) : $0 }
        hashtagItems = hashtagItems.map { $0.id == item.id ? $0.adoptingInteractions(from: item) : $0 }
        openedPosts = openedPosts.map { $0.id == item.id ? $0.adoptingInteractions(from: item) : $0 }
    }

    /// Élément tel qu'il est maintenant dans les listes de l'écran (la fiche
    /// ouverte suit ainsi les votes et la sourdine).
    func currentItem(_ item: UnifiedSocialFeedItem) -> UnifiedSocialFeedItem {
        searchPosts.first { $0.id == item.id } ?? hashtagItems.first { $0.id == item.id }
            ?? openedPosts.first { $0.id == item.id } ?? item
    }

    /// Un commentaire publié depuis la feuille compte aussitôt sur la carte.
    func commentPosted(on item: UnifiedSocialFeedItem) {
        update(item.id) { var copy = $0; copy.commentsCount += 1; return copy }
    }

    /// Un commentaire supprimé depuis la feuille se retire aussi du compteur de la carte.
    func commentDeleted(on item: UnifiedSocialFeedItem) {
        update(item.id) { var copy = $0; copy.commentsCount = max(0, $0.commentsCount - 1); return copy }
    }

    private func update(_ id: String, _ transform: (UnifiedSocialFeedItem) -> UnifiedSocialFeedItem) {
        searchPosts = searchPosts.map { $0.id == id ? transform($0) : $0 }
        hashtagItems = hashtagItems.map { $0.id == id ? transform($0) : $0 }
        openedPosts = openedPosts.map { $0.id == id ? transform($0) : $0 }
    }

    // Mêmes actions que le fil principal (`FeedViewModel`) : les boutons des
    // cartes d'Explorer ne faisaient rien (AF-FIL-01).

    /// Bascules en cours, par publication et par geste (« 42|react|❤️ ») : un second toucher
    /// pendant la requête ne part pas, sinon deux réponses se croisaient (comme le fil, COM-03).
    private var interactionsInFlight: Set<String> = []

    func react(_ item: UnifiedSocialFeedItem, emoji: String = "❤️") {
        interact(item, key: "react|\(emoji)", toggle: { current in
            var copy = current
            // État propre à chaque emoji : `likedByMe` ne suit que le ❤️.
            let selected = !current.hasReacted(with: emoji)
            if emoji == "❤️" { copy.likedByMe = selected }
            copy.reactions = Self.updatedReactions(current.reactions, emoji: emoji, selected: selected)
            return copy
        }, rollback: { current, previous in
            // Seuls les champs de ce geste reviennent : une autre action faite entre-temps reste.
            var copy = current
            copy.likedByMe = previous.likedByMe
            copy.reactions = previous.reactions
            return copy
        }, request: { [service] in try await service.react(postId: item.backendPostId, emoji: emoji) })
    }

    func repost(_ item: UnifiedSocialFeedItem) {
        guard item.allowsRepost else { return }
        interact(item, key: "repost", toggle: { current in
            var copy = current
            copy.repostedByMe.toggle()
            copy.repostsCount = max(0, current.repostsCount + (copy.repostedByMe ? 1 : -1))
            return copy
        }, rollback: { current, previous in
            var copy = current
            copy.repostedByMe = previous.repostedByMe
            copy.repostsCount = previous.repostsCount
            return copy
        }, request: { [service] in try await service.repost(postId: item.backendPostId) })
    }

    func favorite(_ item: UnifiedSocialFeedItem) {
        interact(item, key: "favorite", toggle: { current in
            var copy = current
            copy.favoritedByMe.toggle()
            copy.favoritesCount = max(0, current.favoritesCount + (copy.favoritedByMe ? 1 : -1))
            return copy
        }, rollback: { current, previous in
            var copy = current
            copy.favoritedByMe = previous.favoritedByMe
            copy.favoritesCount = previous.favoritesCount
            return copy
        }, request: { [service] in try await service.favorite(postId: item.backendPostId) })
    }

    /// Bascule optimiste : l'état change tout de suite, la réponse du serveur fait foi, et un
    /// échec ne remet que les champs de ce geste (SOC-17, IOS-113).
    private func interact(
        _ item: UnifiedSocialFeedItem,
        key: String,
        toggle: (UnifiedSocialFeedItem) -> UnifiedSocialFeedItem,
        rollback: @escaping @MainActor (UnifiedSocialFeedItem, UnifiedSocialFeedItem) -> UnifiedSocialFeedItem,
        request: @escaping @MainActor () async throws -> ReactionResponse
    ) {
        // Par post, pas par carte : un post et son repartage partagent le même geste en cours.
        let flightKey = "\(item.backendPostId)|\(key)"
        guard interactionsInFlight.insert(flightKey).inserted else { return }
        let previous = currentItem(item)
        update(item.id, toggle)
        Task {
            defer { interactionsInFlight.remove(flightKey) }
            do {
                let response = try await request()
                update(item.id) { $0.applying(response) }
            } catch {
                update(item.id) { rollback($0, previous) }
                if !error.isCancellation { actionError = error.userFacingMessage }
            }
        }
    }

    nonisolated private static func updatedReactions(_ reactions: [SocialReactionSummary], emoji: String, selected: Bool) -> [SocialReactionSummary] {
        var result = reactions
        if let index = result.firstIndex(where: { $0.emoji == emoji }) {
            let count = max(0, result[index].count + (selected ? 1 : -1))
            result[index] = SocialReactionSummary(emoji: emoji, count: count, reactedByMe: selected)
        } else if selected {
            result.append(SocialReactionSummary(emoji: emoji, count: 1, reactedByMe: true))
        }
        return result
    }

    /// Lit une publication hors des listes pour l'ouvrir ; le modèle la garde, pour que sa fiche
    /// suive les actions qu'on y fait (IOS-113). Quand elle ne s'ouvre pas, l'écran dit pourquoi.
    func openablePost(id: String) async -> UnifiedSocialFeedItem? {
        do {
            if let post = try await service.post(id: id) {
                remember(post)
                return post
            }
            actionError = String(localized: "Publication introuvable ou supprimée.")
        } catch {
            if !error.isCancellation { actionError = Self.openFailureMessage(for: error) }
        }
        return nil
    }

    /// Une publication absente (404) ne se dit pas comme un réseau coupé.
    nonisolated static func openFailureMessage(for error: Error) -> String {
        if case .http(let status, _, _, _, _)? = error as? APIError, status == 404 || status == 410 {
            return String(localized: "Publication introuvable ou supprimée.")
        }
        return error.userFacingMessage
    }

    func votePoll(_ item: UnifiedSocialFeedItem, option: FeedPoll.Option) {
        guard let poll = item.poll, poll.isOpen else { return }
        let removing = option.votedByMe
        Task {
            do {
                guard let updated = try await service.votePoll(postId: item.backendPostId, optionId: option.id, removing: removing) else { return }
                update(item.id) { current in var copy = current; copy.poll = updated; return copy }
            } catch {
                if !error.isCancellation { actionError = error.userFacingMessage }
            }
        }
    }

    func muteNotifications(_ item: UnifiedSocialFeedItem) {
        Task {
            do {
                _ = try await service.muteNotifications(postId: item.backendPostId)
                update(item.id) { current in
                    var copy = current
                    copy.notificationsMutedByMe = !(current.notificationsMutedByMe ?? false)
                    return copy
                }
            } catch {
                if !error.isCancellation { actionError = error.userFacingMessage }
            }
        }
    }

    // Options de l'auteur, comme dans le fil et le profil : Explorer n'offrait que la sourdine
    // sur ses propres publications (demande d'Alexandre du 25/11).

    /// Épingle ou détache ; le serveur n'en garde qu'un par auteur, l'autre se détache ici aussi.
    func togglePin(_ item: UnifiedSocialFeedItem) {
        let willPin = !item.isPinned
        Task {
            do {
                try await service.setPinned(postId: item.backendPostId, pinned: willPin)
                let transform: (UnifiedSocialFeedItem) -> UnifiedSocialFeedItem = { current in
                    var copy = current
                    if current.id == item.id { copy.pinnedAt = willPin ? Date() : nil }
                    else if willPin, current.author.id == item.author.id { copy.pinnedAt = nil }
                    return copy
                }
                searchPosts = searchPosts.map(transform)
                hashtagItems = hashtagItems.map(transform)
                openedPosts = openedPosts.map(transform)
            } catch {
                if !error.isCancellation { actionError = error.userFacingMessage }
            }
        }
    }

    /// Lieu montré aux autres (`city` ou `none`) : appliqué tout de suite, remis si le serveur refuse.
    func setLocationPrecision(_ item: UnifiedSocialFeedItem, to precision: String) {
        let previous = item.locationPrecision
        update(item.id) { var copy = $0; copy.locationPrecision = precision; return copy }
        Task {
            do { try await service.setLocationPrecision(postId: item.backendPostId, precision: precision) }
            catch {
                update(item.id) { var copy = $0; copy.locationPrecision = previous; return copy }
                if !error.isCancellation { actionError = error.userFacingMessage }
            }
        }
    }

    /// Appliquée tout de suite, remise en place si le serveur refuse.
    func setVisibility(_ item: UnifiedSocialFeedItem, to visibility: SocialVisibility) {
        let previous = item.visibility
        update(item.id) { var copy = $0; copy.visibility = visibility.rawValue; return copy }
        Task {
            do { _ = try await service.setVisibility(postId: item.backendPostId, visibility: visibility.rawValue) }
            catch {
                update(item.id) { var copy = $0; copy.visibility = previous; return copy }
                if !error.isCancellation { actionError = error.userFacingMessage }
            }
        }
    }

    /// Places d'origine des publications retirées en attente de leur suppression ; `hit` : sa ligne
    /// de résultat classé, qui restait affichée après la suppression (IOS-113).
    private var deferredDeletions: [String: (search: Int?, hashtag: Int?, hit: (index: Int, hit: SocialSearchHit)?)] = [:]
    /// File partagée des suppressions ; remplaçable en test.
    var deletions = PendingPostDeletions.shared

    /// Retire la publication des deux listes ; la suppression part au terme du délai « Annuler »,
    /// comme dans le fil. Elle revient à sa place si l'auteur annule ou si le serveur refuse.
    func deletePost(_ item: UnifiedSocialFeedItem, after delay: Duration = PendingPostDeletions.undoDelay) {
        guard deferredDeletions[item.id] == nil else { return }
        let hit = searchHits?.firstIndex { $0.id == item.backendPostId }.flatMap { index in searchHits.map { (index, $0[index]) } }
        deferredDeletions[item.id] = (searchPosts.firstIndex { $0.id == item.id },
                                      hashtagItems.firstIndex { $0.id == item.id }, hit)
        searchPosts.removeAll { $0.id == item.id }
        hashtagItems.removeAll { $0.id == item.id }
        searchHits?.removeAll { $0.id == item.backendPostId }
        deletions.schedule(postId: item.id, after: delay, service: service) { [weak self] result in
            guard let self, let places = self.deferredDeletions.removeValue(forKey: item.id),
                  case .failure(let error) = result else { return }
            self.reinsert(item, at: places)
            if !error.isCancellation { self.actionError = error.userFacingMessage }
        }
    }

    /// « Annuler » : rien n'est parti, la publication reprend sa place.
    func undoDeletion(_ item: UnifiedSocialFeedItem) {
        guard let places = deferredDeletions[item.id], deletions.cancel(item.id) else { return }
        deferredDeletions[item.id] = nil
        reinsert(item, at: places)
    }

    private func reinsert(_ item: UnifiedSocialFeedItem, at places: (search: Int?, hashtag: Int?, hit: (index: Int, hit: SocialSearchHit)?)) {
        if let index = places.search, !searchPosts.contains(where: { $0.id == item.id }) {
            searchPosts.insert(item, at: min(index, searchPosts.count))
        }
        if let index = places.hashtag, !hashtagItems.contains(where: { $0.id == item.id }) {
            hashtagItems.insert(item, at: min(index, hashtagItems.count))
        }
        if let place = places.hit, var hits = searchHits, !hits.contains(where: { $0.id == place.hit.id }) {
            hits.insert(place.hit, at: min(place.index, hits.count))
            searchHits = hits
        }
    }

    /// Des publications à montrer : classées si la recherche classée a répondu, sinon celles d'Explorer.
    var hasPostResults: Bool {
        if let searchHits { return !searchHits.isEmpty }
        return !searchPosts.isEmpty
    }

    /// Membre bloqué ou mis en sourdine : ses publications quittent les listes d'Explorer.
    func removeAuthor(_ userId: String) {
        searchPosts.removeAll { $0.author.id == userId }
        searchHits?.removeAll { $0.authorId == userId }
        hashtagItems.removeAll { $0.author.id == userId }
    }

    /// Relit la publication après l'éditeur : le texte modifié remplace l'ancien.
    func reload(_ item: UnifiedSocialFeedItem) async {
        guard let fresh = try? await service.post(id: item.backendPostId) else { return }
        update(item.id) { _ in fresh }
    }

    /// Renvoie l'id du message créé, nil si échec (la feuille affiche l'échec).
    func share(_ item: UnifiedSocialFeedItem, to conversation: MessageConversation) async -> String? {
        do {
            let messageId = try await service.share(postId: item.backendPostId, conversationId: conversation.id)
            Haptics.success()
            return messageId
        } catch {
            Haptics.error()
            return nil
        }
    }

    func load() async {
        if AppEnvironment.usesDemoData {
            loadDemo()
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let trends = service.trendingHashtags()
            async let people = service.suggestedUsers()
            trending = try await trends
            suggestions = try await people
            // Les tendances portent « Suivre » : il faut savoir lesquelles le sont.
            if followedHashtags == nil { await loadFollowedHashtags() }
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    /// Requête planifiée, en cours ou finie sans échec. La touche « Rechercher », touchée après la
    /// frappe, relançait la même recherche : chaque requête partait deux fois (IOS-117).
    private var searchedQuery: String?

    /// Recherche avec un léger debounce pour ne pas marteler l'API.
    func scheduleSearch() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Même texte, sans échec à reprendre : la recherche déjà lancée suffit.
        if !query.isEmpty, query == searchedQuery, searchError == nil { return }
        searchTask?.cancel()
        searchedQuery = query.isEmpty ? nil : query
        guard !query.isEmpty else {
            searchResults = []
            searchPosts = []
            searchHits = nil
            searchError = nil
            searchPlaces = []
            searchSites = []
            searchConversations = []
            searchMessageHits = []
            isSearching = false
            return
        }
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            await self?.performSearch(query: query)
        }
    }

    private func performSearch(query: String) async {
        searchError = nil
        if AppEnvironment.usesDemoData {
            searchPosts = []
            searchHits = nil
            searchResults = Self.demoSearchResults.filter {
                $0.displayName.localizedCaseInsensitiveContains(query) ||
                ($0.handle?.localizedCaseInsensitiveContains(query) ?? false)
            }
            searchPlaces = Self.demoPlaces.filter { $0.name.localizedCaseInsensitiveContains(query) }
            searchSites = []
            // Les mêmes conversations que la liste de démonstration de Messages.
            searchConversations = memberId == nil ? [] : Self.matchingConversations(
                [MessageConversation].demo + [MessageConversation].demoSenderRequests,
                query: query, currentUserId: memberId)
            searchMessageHits = []
            return
        }
        isSearching = true
        // Une recherche remplacée en cours de route ne remet pas le drapeau à faux.
        defer { if !Task.isCancelled { isSearching = false } }
        let antennasService = antennas
        let center = Self.placesCenter(location: location)
        async let map = Self.mapResults(for: query, antennas: antennasService, near: center)
        // En parallèle : les publications par pertinence ; un échec rend la main aux cartes d'Explorer.
        let feedService = service
        let ranks = SocialSearchQuery.usesRankedSearch(query)
        async let ranked: [SocialSearchHit]? = ranks ? (try? await feedService.searchPosts(query: query, limit: 20)) : nil
        async let inbox = messageResults(for: query)
        do {
            // UN appel au lieu de deux, et surtout : la recherche renvoie enfin
            // des PUBLICATIONS. `searchUsers` n'en rapportait aucune, si bien
            // qu'un mot-clé ne trouvait jamais le post qui le contenait.
            let result = try await service.explore(query: query)
            searchResults = result.peopleAsSearchResults
            let deleting = deletions.pendingPostIds
            searchPosts = result.posts.filter { !deleting.contains($0.id) }
        } catch {
            // Une frappe rapide annule la recherche précédente : URLSession lève
            // alors `URLError(.cancelled)` ou `APIError.cancelled`, pas
            // `CancellationError`. Elle s'affichait « Requête annulée » (SOC-15).
            if !error.isCancellation {
                searchError = error.userFacingMessage
                // Les résultats de la requête précédente ne répondent pas à celle-ci.
                searchResults = []
                searchPosts = []
            }
        }
        let found = await map
        let hits = await ranked
        let messageFound = await inbox
        guard !Task.isCancelled else { return }
        searchHits = hits
        searchConversations = messageFound.conversations
        searchMessageHits = messageFound.hits
        searchPlaces = Self.placesToShow(found.places, query: query, members: searchResults, center: center)
        searchSites = found.sites
    }

    /// Conversations et messages pour la recherche unique ; rien pour un invité, et un échec
    /// laisse la section vide (la messagerie a sa propre recherche).
    private func messageResults(for query: String) async -> (conversations: [MessageConversation], hits: [MessageSearchResult]) {
        guard let messages, let userId = memberId else { return ([], []) }
        if conversationsCache == nil { conversationsCache = try? await messages.conversations() }
        let named = Self.matchingConversations(conversationsCache ?? [], query: query, currentUserId: userId)
        // Comme la recherche de Messages : trois caractères au moins, et jamais un message chiffré.
        guard query.count >= 3 else { return (named, []) }
        let found = (try? await messages.searchMessages(query: query, filters: .empty, take: 10)) ?? []
        return (named, Self.searchableHits(found))
    }

    /// Les messages montrables, cinq au plus. Comme dans la recherche de Messages : jamais un message
    /// chiffré ou supprimé, ni une conversation protégée par Face ID, dont le texte se lirait sans
    /// déverrouiller (FIN-14).
    nonisolated static func searchableHits(
        _ found: [MessageSearchResult], isProtected: (String) -> Bool = { ProtectedConversationList.contains($0) }
    ) -> [MessageSearchResult] {
        Array(found.filter { hit in
            guard let id = hit.conversation?.id, !id.isEmpty else { return false }
            return !hit.message.isEncrypted && hit.message.deletedAt == nil && !isProtected(id)
        }.prefix(5))
    }

    /// Les conversations dont le nom contient le mot, sans tenir compte des accents ni de la casse ;
    /// quatre au plus, jamais une demande reçue en attente (l'expéditeur n'en apprend rien).
    nonisolated static func matchingConversations(
        _ conversations: [MessageConversation], query: String, currentUserId: String?, limit: Int = 4
    ) -> [MessageConversation] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        return Array(conversations.filter { conversation in
            conversation.request?.isIncomingPending != true
                && conversation.displayTitle(excluding: currentUserId).localizedStandardContains(needle)
        }.prefix(limit))
    }

    /// Trois lieux et trois antennes au plus : la carte garde sa propre
    /// recherche, plus complète. Un échec laisse la section vide.
    ///
    /// Un @pseudo ou un #hashtag ne part pas chez Apple : la recherche de lieux
    /// ne reçoit que ce qui peut être un lieu, de trois caractères au moins.
    /// Sans centre, aucun lieu : une recherche mondiale proposait « Noah QLD,
    /// Australie » pour un prénom, lu comme la position du membre (F-46).
    nonisolated static func mapResults(
        for query: String, antennas: AntennasServicing?, near center: CLLocationCoordinate2D?
    ) async -> (places: [PlaceResult], sites: [AntennaSite]) {
        guard query.count >= 2, let first = query.first, first != "@", first != "#" else { return ([], []) }
        let searchesPlaces = query.count >= 3 && center != nil
        async let places: [PlaceResult] = searchesPlaces ? await MapExplorerViewModel.geocodePlaces(query, near: center) : []
        async let sites = (try? await antennas?.quickSearch(
            query: query, market: MapMarketStore.initialMarketCode(), department: nil
        )) ?? []
        return (Array(await places.prefix(3)), Array(await sites.prefix(3)))
    }

    /// Rayon au-delà duquel un lieu n'a plus rien à faire dans Explorer : la
    /// France métropolitaine tient dedans depuis n'importe quelle ville.
    nonisolated static let placesRadiusMeters: CLLocationDistance = 1_000_000

    /// Centre de la recherche de lieux : la position déjà connue si elle est
    /// autorisée (aucune demande ici), sinon la dernière zone vue sur la carte.
    static func placesCenter(location: LocationService?) -> CLLocationCoordinate2D? {
        if let location, LocationFixPolicy.isAuthorized(location.authorizationStatus),
           let fix = location.lastLocation {
            return fix.coordinate
        }
        return MapRegionStore.lastRegion()?.center
    }

    /// Lieux à montrer : proches du centre, et aucun quand la requête désigne
    /// exactement un membre trouvé — un lieu qui porte son nom passerait pour
    /// sa position.
    nonisolated static func placesToShow(
        _ places: [PlaceResult], query: String, members: [SocialUserSearchResult],
        center: CLLocationCoordinate2D?
    ) -> [PlaceResult] {
        guard let center else { return [] }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let handleNeedle = needle.hasPrefix("@") ? String(needle.dropFirst()) : needle
        let namesMember = members.contains { member in
            member.displayName.compare(needle, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                || (member.handle.map { $0.compare(handleNeedle, options: .caseInsensitive) == .orderedSame } ?? false)
        }
        guard !namesMember else { return [] }
        let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
        return places.filter {
            origin.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) <= placesRadiusMeters
        }
    }

    static let demoPlaces = [
        PlaceResult(id: "demo-place-lyon", name: "Lyon", subtitle: "Auvergne-Rhône-Alpes, France",
                    latitude: 45.764, longitude: 4.8357)
    ]

    func selectHashtag(_ tag: String?) {
        guard selectedHashtag != tag else {
            selectedHashtag = nil
            hashtagItems = []
            hashtagCursor = nil
            return
        }
        selectedHashtag = tag
        hashtagItems = []
        hashtagCursor = nil
        guard let tag else { return }
        Task { await loadHashtagFeed(tag: tag) }
        if followedHashtags == nil, !AppEnvironment.usesDemoData {
            Task { await loadFollowedHashtags() }
        }
    }

    private func loadFollowedHashtags() async {
        guard let follows = try? await service.followedHashtags() else { return }
        followedHashtags = Set(follows.map { $0.hashtag.normalizedHashtag })
    }

    func isFollowing(hashtag tag: String) -> Bool {
        followedHashtags?.contains(tag.normalizedHashtag) == true
    }

    func toggleHashtagFollow(_ tag: String) async {
        guard !isTogglingHashtagFollow else { return }
        let normalized = tag.normalizedHashtag
        let following = !isFollowing(hashtag: tag)
        isTogglingHashtagFollow = true
        defer { isTogglingHashtagFollow = false }
        do {
            try await service.setHashtagFollowed(tag, following: following)
            var set = followedHashtags ?? []
            if following { set.insert(normalized) } else { set.remove(normalized) }
            followedHashtags = set
            Haptics.success()
        } catch {
            if !error.isCancellation { actionError = error.userFacingMessage }
        }
    }

    private func loadHashtagFeed(tag: String) async {
        if AppEnvironment.usesDemoData {
            hashtagItems = SocialFeedPage.demo.items.filter { $0.hashtags.contains(tag) }
            return
        }
        isLoadingHashtag = true
        defer { isLoadingHashtag = false }
        do {
            let page = try await service.loadFeedItems(cursor: nil, hashtag: tag, tab: nil)
            guard selectedHashtag == tag else { return }
            let deleting = deletions.pendingPostIds
            hashtagItems = page.items.filter { !deleting.contains($0.id) }
            hashtagCursor = page.nextCursor
        } catch {
            // Passager : il ne doit pas remplacer la page d'exploration.
            if !error.isCancellation { actionError = error.userFacingMessage }
        }
    }

    func loadMoreHashtagFeed() async {
        guard !AppEnvironment.usesDemoData,
              let tag = selectedHashtag,
              let cursor = hashtagCursor,
              !isLoadingMoreHashtag else { return }
        isLoadingMoreHashtag = true
        defer { isLoadingMoreHashtag = false }
        do {
            let page = try await service.loadFeedItems(cursor: cursor, hashtag: tag, tab: nil)
            guard selectedHashtag == tag else { return }
            let known = Set(hashtagItems.map(\.id)).union(deletions.pendingPostIds)
            hashtagItems.append(contentsOf: page.items.filter { !known.contains($0.id) })
            hashtagCursor = page.nextCursor
        } catch {
            if !error.isCancellation { actionError = error.userFacingMessage }
        }
    }

    func isFollowed(_ author: SocialFeedAuthor) -> Bool {
        followOverrides[author.id] ?? (author.isFollowing == true)
    }

    func toggleFollow(_ author: SocialFeedAuthor) {
        guard !followBusyIds.contains(author.id) else { return }
        Haptics.medium()
        let wasFollowed = isFollowed(author)
        // Bascule optimiste, corrigée par la réponse serveur.
        followOverrides[author.id] = !wasFollowed
        if AppEnvironment.usesDemoData { return }
        followBusyIds.insert(author.id)
        Task {
            defer { followBusyIds.remove(author.id) }
            do {
                let result = try await service.toggleFollow(userId: author.id)
                followOverrides[author.id] = result.following
            } catch {
                followOverrides[author.id] = wasFollowed
                if !error.isCancellation { actionError = error.userFacingMessage }
                Haptics.error()
            }
        }
    }

    // MARK: Démo

    private func loadDemo() {
        trending = [
            TrendingHashtag(tag: "ios", postCount: 32),
            TrendingHashtag(tag: "5g", postCount: 21),
            TrendingHashtag(tag: "paris", postCount: 17),
            TrendingHashtag(tag: "photos", postCount: 15)
        ]
        suggestions = [
            SocialFeedAuthor(id: "u1", name: "Camille", handle: "camille", avatarUrl: nil, isFriend: false, isFollowing: false, liveRadio: nil),
            SocialFeedAuthor(id: "u2", name: "Nora", handle: "nora", avatarUrl: nil, isFriend: false, isFollowing: false, liveRadio: nil),
            SocialFeedAuthor(id: "u3", name: "Mehdi", handle: "mehdi", avatarUrl: nil, isFriend: false, isFollowing: true, liveRadio: nil)
        ]
        followedHashtags = ["5g"]
        errorMessage = nil
    }

    private static let demoSearchResults: [SocialUserSearchResult] = [
        SocialUserSearchResult(id: "u1", name: "Camille", handle: "camille", avatarUrl: nil, isFriend: false),
        SocialUserSearchResult(id: "u2", name: "Nora", handle: "nora", avatarUrl: nil, isFriend: true),
        SocialUserSearchResult(id: "u3", name: "Mehdi", handle: "mehdi", avatarUrl: nil, isFriend: false)
    ]
}

struct ExploreView: View {
    @StateObject private var model: ExploreViewModel
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var inAppNotifications: SQInAppNotificationCenter
    @EnvironmentObject private var session: AuthSessionViewModel

    private let service: SocialFeedServicing

    @State private var profileAuthor: SocialFeedAuthor?
    /// Une seule présentation : la fiche détail cède ainsi la place aux
    /// commentaires, au signalement ou au partage (AF-FIL-02).
    @State private var presentedSheet: ExploreSheet?
    /// Membre à bloquer depuis le ⋯ d'une de ses publications, en attente de l'alerte.
    @State private var blockingAuthor: SocialFeedAuthor?
    /// Salons publics (ROOM-1) : la liste de tous les salons, ou un salon.
    @State private var roomsRoute: RoomsRoute?

    private enum ExploreSheet: Identifiable {
        case detail(UnifiedSocialFeedItem)
        case comments(UnifiedSocialFeedItem)
        case report(UnifiedSocialFeedItem)
        case share(UnifiedSocialFeedItem)
        case edit(UnifiedSocialFeedItem)
        case quote(UnifiedSocialFeedItem)
        var id: String {
            switch self {
            case .edit(let i): return "edit-\(i.id)"
            case .quote(let i): return "quote-\(i.id)"
            case .detail(let i): return "detail-\(i.id)"
            case .comments(let i): return "comments-\(i.id)"
            case .report(let i): return "report-\(i.id)"
            case .share(let i): return "share-\(i.id)"
            }
        }
    }
    /// Profils consultés récemment sur cet appareil (plan 3, vague 1).
    @State private var recentProfiles: [RecentlyViewedStore.Item] = []
    @ScaledMetric(relativeTo: .caption) private var recentTileWidth: CGFloat = 76

    init(service: SocialFeedServicing) {
        self.service = service
        _model = StateObject(wrappedValue: ExploreViewModel(service: service))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                // La recherche unique (lot 3, 16/12) : « Rechercher », messages compris pour un membre.
                SQSearchField(text: $model.searchText, placeholder: searchPlaceholder) {
                    model.scheduleSearch()
                }
                .onChangeCompat(of: model.searchText) { _, _ in
                    model.scheduleSearch()
                }
                .onChangeCompat(of: model.actionError) { _, message in
                    guard let message else { return }
                    inAppNotifications.showError(message)
                    model.actionError = nil
                }

                if let error = model.errorMessage {
                    ErrorStateView(title: "Exploration indisponible", message: error) {
                        Task { await model.load() }
                    }
                }

                if !model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    searchSection
                } else if model.isLoading && model.trending.isEmpty && model.suggestions.isEmpty {
                    LoadingSkeleton().sqShimmer()
                } else {
                    if model.selectedHashtag != nil {
                        hashtagFeedSection
                    } else {
                        if RoomsLogic.isAvailable(market: RoomsLogic.userMarket) {
                            ExploreRoomsSection(
                                onOpenAll: { roomsRoute = .list },
                                onOpen: { roomsRoute = .room($0) }
                            )
                        }
                        if !recentProfiles.isEmpty {
                            recentProfilesSection
                        }
                        trendingSection
                        // Pendant une erreur de chargement, « Aucune suggestion »
                        // contredirait le message d'erreur affiché au-dessus.
                        if model.errorMessage == nil || !model.suggestions.isEmpty {
                            suggestionsSection
                        }
                    }
                }
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.top, SQSpace.sm)
            .padding(.bottom, SQSpace.xxl)
            .sqReadableWidth()
        }
        .navigationTitle("Rechercher")
        .sqPageBar(title: "Rechercher", inlineTitle: true, backIdentifier: "explore.back")
        .signalQuestBackground()
        .task {
            if model.trending.isEmpty && model.suggestions.isEmpty { await model.load() }
        }
        // Le chargement part dans sa propre tâche : SwiftUI annule celle du geste, et la
        // réponse reçue était jetée sans bruit (IOS-090, comme le fil).
        .refreshable { await Task { await model.load() }.value }
        .onReceive(NotificationCenter.default.publisher(for: .sqMemberBlocked)) { note in
            if let userId = note.userInfo?["userId"] as? String { model.removeAuthor(userId) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sqMemberMuted)) { note in
            if let userId = note.userInfo?["userId"] as? String { model.removeAuthor(userId) }
        }
        .blockAuthorAlert($blockingAuthor, friends: services.friends, notifications: inAppNotifications)
        .onAppear {
            recentProfiles = Self.storedRecentProfiles()
            model.antennas = services.antennas
            model.location = services.location
            model.messages = services.messages
            model.memberId = memberId
        }
        .onReceive(NotificationCenter.default.publisher(for: RecentlyViewedStore.didChange)) { _ in
            recentProfiles = Self.storedRecentProfiles()
        }
        .sqPushes([
            .item("author", $profileAuthor) { author in
                UserProfileView(userId: author.id, prefill: author, service: service)
            },
            .item("rooms", $roomsRoute) { route in
                switch route {
                case .list: RoomsListView()
                case .room(let room): RoomThreadView(room: room, service: services.rooms)
                }
            }
        ])
        .sqPresent(item: $presentedSheet) { sheet in
            switch sheet {
            case .detail(let opened):
                let item = model.currentItem(opened)
                SignalDetailSheet(
                    item: item,
                    onLike: { model.react(item) },
                    onRepost: { model.repost(item) },
                    onFavorite: { model.favorite(item) },
                    onComment: { presentedSheet = .comments(item) },
                    onShare: { presentedSheet = .share(item) },
                    onMute: { model.muteNotifications(item) },
                    onReport: { presentedSheet = .report(item) },
                    onPollVote: { option in model.votePoll(item, option: option) },
                    onOpenQuotedPost: { openPost(id: $0) },
                    onAuthorTap: {
                        presentedSheet = nil
                        pushProfileAfterDismiss(item.author)
                    },
                    // Mêmes options d'auteur que le ⋯ de la carte.
                    onEdit: { presentedSheet = .edit(item) },
                    onSetVisibility: { model.setVisibility(item, to: $0) },
                    onSetLocation: { setLocation(item, to: $0) },
                    onTogglePin: { model.togglePin(item) },
                    onDelete: {
                        presentedSheet = nil
                        deleteWithUndo(item)
                    },
                    onMuteAuthor: {
                        presentedSheet = nil
                        muteAuthor(item.author)
                    },
                    onBlockAuthor: {
                        presentedSheet = nil
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 380_000_000)
                            blockingAuthor = item.author
                        }
                    },
                    onReact: { emoji in model.react(item, emoji: emoji) }
                )
            case .comments(let item):
                CommentsSheet(service: services.comments, postId: item.backendPostId,
                              profileService: services.feed, reports: services.reports,
                              commentsCount: item.commentsCount, post: item,
                              onCommentPosted: { model.commentPosted(on: item) },
                              onCommentDeleted: { model.commentDeleted(on: item) })
            case .report(let item):
                // Après l'envoi, la bannière propose de masquer l'auteur par la sourdine.
                ReportSheet(post: item, service: services.reports, hideOffer: ReportHideOffer(
                    label: String(localized: "Mettre en sourdine")
                ) { muteAuthor(item.author) })
            case .share(let item):
                PostShareSheet(
                    post: item,
                    messagesService: services.messages,
                    onShare: { conversation in await model.share(item, to: conversation) }
                )
            case .edit(let item):
                ComposerSheet(service: services.feed, editing: item, onPublished: { Task { await model.reload(item) } })
            case .quote(let item):
                ComposerSheet(service: services.feed, userService: services.users, quoting: item)
            }
        }
    }

    // MARK: Récents

    private static func storedRecentProfiles() -> [RecentlyViewedStore.Item] {
        RecentlyViewedStore.items().filter { $0.kind == .profile }
    }

    /// Profils consultés récemment, le plus récent d'abord.
    private var recentProfilesSection: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            sectionTitle("Récents") {
                Button("Effacer") {
                    Haptics.selection()
                    RecentlyViewedStore.clear([.profile])
                }
                .font(SQType.caption(.bold))
                .tint(SQColor.accentInk)
                .frame(minHeight: 44)
                .accessibilityLabel("Effacer les récents")
                .accessibilityIdentifier("explore.recents.clear")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: SQSpace.md) {
                    ForEach(recentProfiles) { item in
                        Button {
                            Haptics.light()
                            profileAuthor = SocialFeedAuthor(
                                id: item.targetId,
                                name: item.title,
                                handle: item.handle,
                                avatarUrl: item.avatarURL,
                                isFriend: nil,
                                isFollowing: nil,
                                liveRadio: nil
                            )
                        } label: {
                            VStack(spacing: SQSpace.xs) {
                                SQAvatar(url: item.avatarURL, name: item.title, size: 48)
                                Text(item.title)
                                    .font(SQType.caption(.semibold))
                                    .foregroundStyle(SQColor.label)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(width: recentTileWidth)
                        }
                        .buttonStyle(SQPressButtonStyle())
                        .accessibilityLabel(SQElision.apply(String(localized: "Voir le profil de \(item.title)"), name: item.title))
                        .accessibilityIdentifier("explore.recent.profile.\(item.targetId)")
                    }
                }
                .padding(.vertical, SQSpace.xxs)
            }
        }
    }

    // MARK: Recherche

    @ViewBuilder
    private var searchSection: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            // Sans membre trouvé, l'en-tête restait seul au-dessus des lieux.
            if model.isSearching || !model.searchResults.isEmpty || !hasOtherSearchResults {
                // « Membres », comme le champ de recherche ; un seul style de
                // titre pour les trois sections (F-45).
                sectionTitle("Membres")
            }
            if model.isSearching {
                SQSpinner()
                    .tint(SQColor.brandRed)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, SQSpace.lg)
            } else if let searchError = model.searchError, model.searchResults.isEmpty && !model.hasPostResults {
                // Échec : ce n'est pas « aucun résultat ».
                ErrorStateView(title: "Recherche indisponible", message: searchError) {
                    model.scheduleSearch()
                }
            } else if model.searchResults.isEmpty && !model.hasPostResults
                        && model.searchPlaces.isEmpty && model.searchSites.isEmpty && !hasMessageResults {
                EmptyStateView(
                    title: "Aucun résultat",
                    // Le message parlait de nom et de @handle alors que la
                    // recherche couvre désormais aussi les publications.
                    message: "Essaie un autre mot-clé, un nom ou un @handle.",
                    systemImage: "magnifyingglass"
                )
            } else {
                LazyVStack(spacing: SQSpace.sm) {
                    ForEach(model.searchResults) { result in
                        Button {
                            Haptics.light()
                            profileAuthor = SocialFeedAuthor(
                                id: result.id,
                                name: result.name,
                                handle: result.handle,
                                avatarUrl: result.avatarUrl,
                                isFriend: result.isFriend,
                                isFollowing: nil,
                                liveRadio: nil
                            )
                        } label: {
                            HStack(spacing: SQSpace.md) {
                                SQAvatar(url: result.avatarUrl, name: result.displayName, size: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(result.displayName)
                                        .font(SQType.heading)
                                        .foregroundStyle(SQColor.label)
                                    if let handle = result.handle {
                                        Text("@\(handle)")
                                            .font(SQType.caption)
                                            .foregroundStyle(SQColor.labelSecondary)
                                    }
                                }
                                Spacer()
                                if result.isFriend == true {
                                    SQEditorialTag(text: "Ami", color: SQColor.success)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(SQColor.labelTertiary)
                                    .accessibilityHidden(true)
                            }
                            .padding(SQSpace.md)
                            .sqEditorialCard()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(SQElision.apply(String(localized: "Voir le profil de \(result.displayName)"), name: result.displayName))
                    }
                }

                }
                if let hits = model.searchHits {
                    // Par pertinence : un aperçu par publication, la publication entière au toucher.
                    if !hits.isEmpty {
                        sectionTitle("Publications")
                            .padding(.top, SQSpace.md)
                        ForEach(hits) { hit in
                            SocialSearchHitRow(hit: hit) { openSearchHit(hit) }
                        }
                    }
                } else if !model.searchPosts.isEmpty {
                    // Les publications trouvées : c'est la moitié de la
                    // recherche qui n'existait pas côté iOS.
                    sectionTitle("Publications")
                        .padding(.top, SQSpace.md)
                    ForEach(model.searchPosts) { item in
                        exploreCard(item)
                    }
                }
                if !model.searchPlaces.isEmpty || !model.searchSites.isEmpty {
                    mapResultsSection
                }
                if hasMessageResults {
                    messageResultsSection
                }
        }
    }

    private var hasOtherSearchResults: Bool {
        model.hasPostResults || !model.searchPlaces.isEmpty || !model.searchSites.isEmpty || hasMessageResults
    }

    private var hasMessageResults: Bool {
        !model.searchConversations.isEmpty || !model.searchMessageHits.isEmpty
    }

    /// Le compte connecté, lu comme les en-têtes : un invité n'a pas de messages.
    private var memberId: String? {
        if case .authenticated(let user) = session.state { return user.id }
        return nil
    }

    private var searchPlaceholder: String {
        memberId == nil
            ? String(localized: "Membre, publication, lieu ou antenne")
            // Court : la phrase longue était coupée sur iPhone ; les publications restent cherchées.
            : String(localized: "Membre, lieu, antenne ou message")
    }

    /// Les conversations par leur nom, puis les messages qui contiennent le mot : ils s'ouvrent
    /// dans l'onglet Messages, la recherche se referme.
    private var messageResultsSection: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            sectionTitle("Messages")
                .padding(.top, SQSpace.md)
            ForEach(model.searchConversations) { conversation in
                Button {
                    Haptics.light()
                    services.router.route(toConversation: conversation.id)
                } label: {
                    HStack(spacing: SQSpace.md) {
                        ConversationAvatar(conversation: conversation, currentUserId: memberId, size: 36)
                            .accessibilityHidden(true)
                        Text(verbatim: conversation.displayTitle(excluding: memberId))
                            .font(SQType.heading)
                            .foregroundStyle(SQColor.label)
                            .lineLimit(1)
                        Spacer(minLength: SQSpace.sm)
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(SQColor.labelTertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(SQSpace.md)
                    .frame(minHeight: 44)
                    .sqEditorialCard()
                }
                .buttonStyle(.plain)
                .accessibilityHint("Ouvre la conversation")
                .accessibilityIdentifier("search.conversation")
            }
            ForEach(model.searchMessageHits) { hit in
                Button {
                    Haptics.light()
                    guard let conversationId = hit.conversation?.id else { return }
                    services.router.route(toConversation: conversationId, messageId: hit.message.id)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: hit.conversation?.title.flatMap { $0.isEmpty ? nil : $0 }
                             ?? hit.message.sender?.displayName ?? String(localized: "Conversation"))
                            .font(SQType.caption.weight(.bold))
                            .foregroundStyle(SQColor.label)
                            .lineLimit(1)
                        Text(verbatim: hit.message.content ?? "")
                            .font(SQType.callout)
                            .foregroundStyle(SQColor.labelSecondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(SQSpace.md)
                    .frame(minHeight: 44)
                    .sqEditorialCard()
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Ouvre la conversation")
                .accessibilityIdentifier("search.message")
            }
            if !model.searchMessageHits.isEmpty {
                Text("Les conversations chiffrées ne sont pas incluses : leurs messages ne se lisent que sur ton téléphone.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Une publication trouvée s'ouvre entière, avec ses actions, comme un post cité.
    private func openSearchHit(_ hit: SocialSearchHit) {
        Haptics.light()
        openPost(id: hit.id)
    }

    /// Ouvre une publication hors des listes (résultat classé, post cité) ; le modèle la garde,
    /// pour que sa fiche suive les actions qu'on y fait (IOS-113).
    private func openPost(id: String) {
        Task {
            guard let post = await model.openablePost(id: id) else { return }
            presentedSheet = .detail(post)
        }
    }

    /// Lieux et antennes de la même recherche (plan 3, vague 2) : ils
    /// s'ouvrent sur la carte, comme depuis sa propre recherche.
    private var mapResultsSection: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            sectionTitle("Sur la carte")
                .padding(.top, SQSpace.md)
            ForEach(model.searchPlaces) { place in
                mapResultRow(icon: "mappin.circle.fill", title: place.name, subtitle: place.subtitle,
                             id: "explore.map.place") {
                    services.router.pendingMapFocus = Coordinates(latitude: place.latitude, longitude: place.longitude)
                    services.router.selectedTab = .map
                }
            }
            ForEach(model.searchSites) { site in
                mapResultRow(
                    icon: "antenna.radiowaves.left.and.right",
                    title: site.address ?? String(localized: "Site \(site.siteId ?? site.id)"),
                    subtitle: Self.siteSubtitle(site),
                    id: "explore.map.site"
                ) {
                    services.router.route(toSite: site.siteId ?? site.id)
                }
            }
        }
    }

    private func mapResultRow(icon: String, title: String, subtitle: String?, id: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.light()
            action()
        } label: {
            HStack(spacing: SQSpace.md) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(width: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(SQType.heading)
                        .foregroundStyle(SQColor.label)
                        .lineLimit(2)
                    if let subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
                Image(systemName: "map")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
            .padding(SQSpace.md)
            .frame(minHeight: 44)
            .sqEditorialCard()
        }
        .buttonStyle(.plain)
        .accessibilityHint("Ouvre la carte")
        .accessibilityIdentifier(id)
    }

    /// « Orange · Free · site n° 37199 », comme la recherche de la carte.
    private static func siteSubtitle(_ site: AntennaSite) -> String {
        var seen = Set<String>()
        var parts = site.operators
            .filter { seen.insert($0.uppercased()).inserted }
            .map(SentinelleListOrder.displayOperator)
        if site.address != nil, let number = site.siteId, !number.isEmpty {
            parts.append(String(localized: "site n° \(number)"))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Tendances

    /// Tendances en lignes : nombre de publications et « Suivre ». C'est ici
    /// que vivent les hashtags retirés du fil.
    @ViewBuilder
    private var trendingSection: some View {
        if !model.trending.isEmpty {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                sectionTitle("Tendances")
                VStack(spacing: 0) {
                    ForEach(Array(model.trending.enumerated()), id: \.element.id) { index, tag in
                        if index > 0 { Divider().padding(.leading, 62) }
                        trendingRow(tag)
                    }
                }
                .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
            }
        }
    }

    private func trendingRow(_ tag: TrendingHashtag) -> some View {
        HStack(spacing: SQSpace.md) {
            Button {
                Haptics.selection()
                model.selectHashtag(tag.tag)
            } label: {
                HStack(spacing: SQSpace.md) {
                    Image(systemName: "number")
                        .font(SQFont.body(16, .bold, relativeTo: .body))
                        .foregroundStyle(SQColor.accentInk)
                        .frame(width: 38, height: 38)
                        .background(SQColor.accentSoft, in: RoundedRectangle(cornerRadius: SQRadius.iconTile, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: SQSpace.xxs) {
                        Text(verbatim: "#\(tag.tag)")
                            .font(SQType.body(.bold))
                            .foregroundStyle(SQColor.label)
                        Text("\(tag.postCount) publications")
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("explore.trend.\(tag.tag)")

            if model.followedHashtags != nil {
                let following = model.isFollowing(hashtag: tag.tag)
                followButton(isOn: following, onTitle: String(localized: "Suivi"), offTitle: String(localized: "Suivre")) {
                    Task { await model.toggleHashtagFollow(tag.tag) }
                }
                .disabled(model.isTogglingHashtagFollow)
                .accessibilityLabel(following
                    ? String(localized: "Ne plus suivre #\(tag.tag)")
                    : String(localized: "Suivre #\(tag.tag)"))
            }
        }
        .padding(.horizontal, SQSpace.md)
        .padding(.vertical, SQSpace.xs2)
    }

    /// « Suivre » à l'encre ; une fois suivi, bouton secondaire.
    private func followButton(isOn: Bool, onTitle: String, offTitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: isOn ? onTitle : offTitle)
                .font(SQType.subhead(.bold))
                .foregroundStyle(isOn ? SQColor.label : SQColor.onInk)
                .padding(.horizontal, SQSpace.md2)
                .frame(minHeight: 32)
                .background(isOn ? SQColor.chip : SQColor.label, in: Capsule(style: .continuous))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sqLikePop(trigger: isOn)
    }

    /// Titre de section en petites capitales, action facultative à droite.
    private func sectionTitle<Trailing: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) -> some View {
        HStack(alignment: .center) {
            Text(title)
                .sqKicker()
                .accessibilityAddTraits(.isHeader)
            Spacer()
            trailing()
        }
        .padding(.leading, SQSpace.xs)
        .frame(minHeight: 24)
    }

    // MARK: Flux hashtag

    @ViewBuilder
    private var hashtagFeedSection: some View {
        VStack(alignment: .leading, spacing: SQSpace.lg) {
            if let tag = model.selectedHashtag {
                SQSectionHeader("#\(tag)") {
                    HStack(spacing: SQSpace.md) {
                        if model.followedHashtags != nil {
                            let following = model.isFollowing(hashtag: tag)
                            // `String(localized:)` : un ternaire de littéraux devient un
                            // `String` que SwiftUI ne traduit pas.
                            Button {
                                Task { await model.toggleHashtagFollow(tag) }
                            } label: {
                                Text(verbatim: following ? String(localized: "Suivi") : String(localized: "Suivre"))
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .font(SQType.caption.weight(.semibold))
                            .tint(following ? SQColor.labelSecondary : SQColor.brandRed)
                            .disabled(model.isTogglingHashtagFollow)
                            .accessibilityLabel(following
                                ? String(localized: "Ne plus suivre #\(tag)")
                                : String(localized: "Suivre #\(tag)"))
                            .accessibilityIdentifier("explore.hashtag.follow")
                        }
                        Button {
                            Haptics.selection()
                            model.selectHashtag(nil)
                        } label: {
                            Text("Effacer")
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .font(SQType.caption)
                        .tint(SQColor.brandRed)
                    }
                }
            }
            if model.isLoadingHashtag && model.hashtagItems.isEmpty {
                LoadingSkeleton().sqShimmer()
            } else if model.hashtagItems.isEmpty {
                EmptyStateView(
                    title: "Aucune publication",
                    message: "Pas encore de publication sur ce hashtag.",
                    systemImage: "number"
                )
            } else {
                LazyVStack(alignment: .leading, spacing: SQSpace.cardPadding) {
                    ForEach(model.hashtagItems) { item in
                        exploreCard(item)
                        .sqFadeUp()
                        .onAppear {
                            if item.id == model.hashtagItems.last?.id {
                                Task { await model.loadMoreHashtagFeed() }
                            }
                        }
                    }
                    if model.isLoadingMoreHashtag {
                        SQSpinner()
                            .tint(SQColor.brandRed)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, SQSpace.md)
                    }
                }
            }
        }
    }

    /// Carte d'Explorer, câblée comme celle du fil principal.
    private func exploreCard(_ item: UnifiedSocialFeedItem) -> some View {
        FeedItemCard(
            item: item,
            onTap: { presentedSheet = .detail(item) },
            onLike: { model.react(item) },
            onRepost: { model.repost(item) },
            onComment: { presentedSheet = .comments(item) },
            onFavorite: { model.favorite(item) },
            onShare: { presentedSheet = .share(item) },
            onAuthorTap: { profileAuthor = item.author },
            onReact: { emoji in model.react(item, emoji: emoji) },
            onPollVote: { option in model.votePoll(item, option: option) },
            fullBleed: true
        )
        // Appui long et bouton ⋯ de la carte : mêmes options que dans le fil.
        .contextMenu { exploreMenu(for: item) }
        .environment(\.feedCardMenu, AnyView(exploreMenu(for: item)))
        .environment(\.feedQuoteAction, { presentedSheet = .quote(item) })
        // Citations (social-quotes r3) : le profil d'un membre nommé, le post cité.
        .environment(\.feedOpenProfile, { profileAuthor = $0 })
        .environment(\.feedOpenPost, { openPost(id: $0) })
    }

    private func setLocation(_ item: UnifiedSocialFeedItem, to precision: String) {
        model.setLocationPrecision(item, to: precision)
        PostLocationPicker.announce(item, precision: precision, in: inAppNotifications)
    }

    /// Sourdine depuis le ⋯ ; « Annuler » la retire, la recherche suivante rend ses publications.
    private func muteAuthor(_ author: SocialFeedAuthor) {
        AuthorModeration.mute(author, friends: services.friends, notifications: inAppNotifications) {}
    }

    /// Supprime une de tes publications : elle disparaît, « Annuler » reste le temps du délai.
    private func deleteWithUndo(_ item: UnifiedSocialFeedItem) {
        Haptics.light()
        let delay = PendingPostDeletions.undoDelay
        model.deletePost(item, after: delay)
        inAppNotifications.showUndo(
            body: String(localized: "Publication supprimée"),
            actionLabel: String(localized: "Annuler"),
            duration: delay
        ) {
            model.undoDeletion(item)
        }
    }

    /// Options d'une publication, dans l'ordre commun (`PostOptionsMenu`).
    private func exploreMenu(for item: UnifiedSocialFeedItem) -> some View {
        PostOptionsMenu(
            item: item,
            onViewProfile: { profileAuthor = item.author },
            onShare: { presentedSheet = .share(item) },
            onQuote: { presentedSheet = .quote(item) },
            onEdit: { presentedSheet = .edit(item) },
            onSetVisibility: { model.setVisibility(item, to: $0) },
            onSetLocation: { setLocation(item, to: $0) },
            onTogglePin: { model.togglePin(item) },
            onMute: { model.muteNotifications(item) },
            onDelete: { deleteWithUndo(item) },
            onMuteAuthor: { muteAuthor(item.author) },
            onBlockAuthor: { blockingAuthor = item.author },
            onReport: { presentedSheet = .report(item) },
            identifierPrefix: "explore.post"
        )
    }

    // MARK: Suggestions

    @ViewBuilder
    private var suggestionsSection: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            sectionTitle("Suggestions")
            if model.suggestions.isEmpty {
                EmptyStateView(
                    title: "Aucune suggestion",
                    message: "Reviens plus tard pour découvrir de nouveaux profils.",
                    systemImage: "person.2"
                )
            } else {
                // Une seule carte, une ligne par profil.
                VStack(spacing: 0) {
                    ForEach(Array(model.suggestions.enumerated()), id: \.element.id) { index, author in
                        if index > 0 { Divider().padding(.leading, 58) }
                        suggestionRow(author)
                    }
                }
                .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
            }
        }
    }

    /// Pousse le profil après la fermeture de la feuille : un push immédiat
    /// pendant l'animation serait avalé.
    private func pushProfileAfterDismiss(_ author: SocialFeedAuthor) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 380_000_000)
            profileAuthor = author
        }
    }

    private func suggestionRow(_ author: SocialFeedAuthor) -> some View {
        let followed = model.isFollowed(author)
        return HStack(spacing: SQSpace.md) {
            Button {
                Haptics.light()
                profileAuthor = author
            } label: {
                HStack(spacing: SQSpace.md) {
                    SQAvatar(url: author.avatarUrl, name: author.displayName, size: 34)
                    VStack(alignment: .leading, spacing: SQSpace.xxs) {
                        Text(author.displayName)
                            .font(SQType.body(.bold))
                            .foregroundStyle(SQColor.label)
                            .lineLimit(1)
                        if let handle = author.handle {
                            Text(verbatim: "@\(handle)")
                                .font(SQType.caption)
                                .foregroundStyle(SQColor.labelSecondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(SQElision.apply(String(localized: "Voir le profil de \(author.displayName)"), name: author.displayName))

            followButton(isOn: followed, onTitle: String(localized: "Suivi"), offTitle: String(localized: "Suivre")) {
                model.toggleFollow(author)
            }
            .disabled(model.followBusyIds.contains(author.id))
        }
        .padding(.horizontal, SQSpace.md)
        .padding(.vertical, SQSpace.xs2)
    }
}

// MARK: - Salons (ROOM-1)

/// Les salons d'un marché et le dernier salon ouvert, pour l'entrée de l'Explorer et pour la liste.
@MainActor
final class RoomsHomeModel: ObservableObject {
    enum Phase: Equatable { case loading, loaded, failed(String) }

    @Published private(set) var rooms: [RoomSummary] = []
    @Published private(set) var market = "FR"
    @Published private(set) var phase: Phase = .loading
    /// Le dernier salon ouvert sur cet appareil, comme le site et Android : aucune position.
    @Published private(set) var lastOpenedId: String?

    /// Le dernier salon ouvert, s'il est dans ce qui s'affiche (marché et filtre d'opérateur).
    func lastOpenedRoom(operatorFilter: String? = nil) -> RoomSummary? {
        RoomsLogic.lastOpened(in: rooms, id: lastOpenedId, operatorFilter: operatorFilter)
    }

    /// Relu au retour d'un salon : celui qu'on vient d'ouvrir passe en tête.
    func refreshLastOpened() {
        lastOpenedId = RoomLastOpenedStore.read()?.id
    }

    /// `market` nil : celui du dernier salon ouvert, sinon la France métropolitaine.
    /// Renvoie le message à dire quand la lecture échoue alors que des salons sont déjà
    /// affichés : la sélection reste sur le marché affiché, et l'échec ne passe plus sous silence.
    @discardableResult
    func load(_ services: AppServices, market requested: String? = nil) async -> String? {
        if rooms.isEmpty { phase = .loading }
        let last = RoomLastOpenedStore.read()
        lastOpenedId = last?.id
        let target = requested ?? last?.market ?? "FR"
        do {
            rooms = try await services.rooms.rooms(market: target)
            market = target
            phase = .loaded
            return nil
        } catch {
            guard !error.isCancellation else { return nil }
            // Réseau : le message dit quoi faire. Réponse du serveur : sa phrase
            // ne parle pas des salons, une phrase fixe le fait.
            var isNetwork = error is URLError
            if case .transport? = error as? APIError { isNetwork = true }
            let message = isNetwork ? error.userFacingMessage : String(localized: "Salons indisponibles pour le moment.")
            // Des salons sont affichés : ils restent, avec leur marché.
            guard rooms.isEmpty else { return message }
            // Rien à montrer : « Réessayer » reprend le marché demandé.
            market = target
            phase = .failed(message)
            return nil
        }
    }
}

/// La section « Salons » en tête de l'Explorer : le dernier salon ouvert et l'accès à tous les salons.
struct ExploreRoomsSection: View {
    let onOpenAll: () -> Void
    let onOpen: (RoomSummary) -> Void

    @EnvironmentObject private var services: AppServices
    @StateObject private var model = RoomsHomeModel()

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            HStack(alignment: .center) {
                Text("Salons")
                    .sqKicker()
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    Haptics.selection()
                    onOpenAll()
                } label: {
                    Text("Tous les salons")
                        .font(SQType.caption(.bold))
                        .foregroundStyle(SQColor.accentInk)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("explore.rooms.all")
            }
            .padding(.leading, SQSpace.xs)

            if let room = model.lastOpenedRoom() {
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    Text("Dernier salon ouvert")
                        .font(SQType.caption(.semibold))
                        .foregroundStyle(SQColor.labelSecondary)
                        .padding(.leading, SQSpace.xs)
                    Button {
                        Haptics.light()
                        onOpen(room)
                    } label: {
                        RoomRowLabel(room: room)
                            .padding(.horizontal, SQSpace.md)
                            .padding(.vertical, SQSpace.xs2)
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                    .accessibilityIdentifier("explore.rooms.yours")
                }
            } else if model.phase == .loading {
                SQSpinner()
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, SQSpace.sm)
            } else if case .failed(let message) = model.phase {
                // Un échec se dit : la description seule laissait croire à une
                // section vide (lot F, F-40).
                HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
                    Text(message)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: SQSpace.xs)
                    Button {
                        Task { await model.load(services) }
                    } label: {
                        Text("Réessayer")
                            .font(SQType.caption(.bold))
                            .foregroundStyle(SQColor.accentInk)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("explore.rooms.retry")
                }
                .padding(.leading, SQSpace.xs)
            } else {
                Text("Discute avec les autres membres, par région et par opérateur.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, SQSpace.xs)
            }
        }
        .task { await model.load(services) }
        .onAppear { model.refreshLastOpened() }
    }
}

/// La ligne d'un salon : nom, activité, badge de nouveaux messages. Se lit d'un trait.
struct RoomRowLabel: View {
    let room: RoomSummary

    var body: some View {
        let unread = RoomSeenStore.newMessageCount(for: room)
        HStack(spacing: SQSpace.md) {
            SQIconPastille(systemImage: icon, size: 38, tint: SQColor.accentInk, fill: SQColor.accentSoft)
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                Text(verbatim: room.name)
                    .font(SQType.rowTitle)
                    .foregroundStyle(SQColor.label)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: Self.activity(of: room))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if unread > 0 {
                Text(verbatim: unread > 99 ? "99+" : String(unread))
                    .font(SQType.micro)
                    .monospacedDigit()
                    .foregroundStyle(SQColor.onAccent)
                    .padding(.horizontal, SQSpace.sm)
                    .frame(minWidth: 24, minHeight: 24)
                    .background(SQColor.brandRed, in: Capsule(style: .continuous))
                    .accessibilityHidden(true)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(SQColor.labelTertiary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Self.spokenLabel(of: room, unread: unread)))
    }

    private var icon: String {
        if room.technology != nil { return "dot.radiowaves.left.and.right" }
        return room.isNational ? "globe.europe.africa" : "bubble.left.and.bubble.right"
    }

    /// « 14 messages ces dernières 24 h · 2 en direct ».
    static func activity(of room: RoomSummary) -> String {
        var parts: [String] = []
        if room.messages24h > 0 {
            parts.append(String(localized: "\(room.messages24h) messages ces dernières 24 h"))
        } else {
            parts.append(String(localized: "Aucun message ces dernières 24 h"))
        }
        if room.liveCount > 0 {
            parts.append(String(localized: "\(room.liveCount) en direct"))
        }
        return parts.joined(separator: " · ")
    }

    static func spokenLabel(of room: RoomSummary, unread: Int) -> String {
        var parts = [room.name, activity(of: room)]
        if unread > 0 { parts.append(String(localized: "\(unread) nouveaux messages")) }
        return parts.joined(separator: ". ")
    }
}

/// Où l'Explorer envoie : la liste de tous les salons, ou un salon.
enum RoomsRoute: Hashable {
    case list
    case room(RoomSummary)
}

/// Tous les salons : France ou outre-mer, filtre par opérateur, le dernier salon ouvert en tête.
struct RoomsListView: View {
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var inAppNotifications: SQInAppNotificationCenter
    @StateObject private var model = RoomsHomeModel()
    @State private var openedRoom: RoomSummary?
    @State private var operatorFilter: String?
    /// Relit les badges au retour d'un salon (le « vu » est gardé sur l'appareil).
    @State private var seenTick = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                SQPageTitle(title: "Salons", subtitle: Text("Par région et par opérateur"))
                marketPicker
                content
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.top, SQSpace.sm)
            .padding(.bottom, SQSpace.xxl)
            .sqReadableWidth()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("rooms.list")
        }
        .navigationTitle("Salons")
        .sqPageBar(title: "Salons", backIdentifier: "rooms.back")
        .signalQuestBackground()
        .task { await model.load(services) }
        // Le chargement part dans sa propre tâche : SwiftUI annule celle du geste, et la
        // réponse reçue était jetée sans bruit (IOS-090, comme le fil).
        .refreshable {
            if let message = await Task { await model.load(services, market: model.market) }.value {
                inAppNotifications.showError(message)
            }
        }
        .onAppear {
            seenTick += 1
            model.refreshLastOpened()
        }
        .navigationDestinationItemCompat($openedRoom) { room in
            RoomThreadView(room: room, service: services.rooms)
        }
    }

    private var marketPicker: some View {
        MapSegmented(selection: Binding(
            get: { model.market },
            set: { market in
                operatorFilter = nil
                Task {
                    // Le marché reste celui qui est affiché ; l'échec se dit.
                    if let message = await model.load(services, market: market) {
                        inAppNotifications.showError(message)
                    }
                }
            }
        ), options: [("FR", "France"), ("DROM", "Outre-mer")], identifier: "rooms.market")
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            SQSpinner().frame(maxWidth: .infinity).padding(.vertical, SQSpace.xl)
        case .failed(let message):
            ErrorStateView(title: "Salons indisponibles", message: message) {
                Task { await model.load(services, market: model.market) }
            }
        case .loaded:
            loadedContent
        }
    }

    @ViewBuilder
    private var loadedContent: some View {
        let _ = seenTick
        operatorChips
        // Comme le site : en tête seulement s'il est dans ce qui s'affiche, et pas répété plus bas.
        let last = model.lastOpenedRoom(operatorFilter: operatorFilter)
        if let last {
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text("Dernier salon ouvert").sqKicker().accessibilityAddTraits(.isHeader).padding(.leading, SQSpace.xs)
                rowsCard([last], identifierPrefix: "rooms.yours.")
            }
        }
        let groups = Self.groups(of: model.rooms, operatorFilter: operatorFilter, excluding: last?.id)
        if groups.isEmpty {
            EmptyStateView(title: "Aucun salon", message: "Aucun salon ne correspond à ce filtre.",
                           systemImage: "bubble.left.and.bubble.right")
        } else {
            ForEach(groups, id: \.title) { group in
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    Text(verbatim: group.title)
                        .font(SQType.caption(.semibold))
                        .foregroundStyle(SQColor.labelSecondary)
                        .padding(.leading, SQSpace.xs)
                        .accessibilityAddTraits(.isHeader)
                    rowsCard(group.rooms)
                }
            }
        }
    }

    @ViewBuilder
    private var operatorChips: some View {
        let keys = Self.operatorKeys(of: model.rooms)
        if keys.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: SQSpace.sm) {
                    chip(title: String(localized: "Tous"), selected: operatorFilter == nil) { operatorFilter = nil }
                    ForEach(keys, id: \.self) { key in
                        chip(title: RoomsLogic.operatorLabel(key), selected: operatorFilter == key) { operatorFilter = key }
                    }
                }
                .padding(.vertical, SQSpace.xxs)
            }
        }
    }

    private func chip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            Text(verbatim: title)
                .font(SQType.chip)
                .foregroundStyle(selected ? SQColor.onAccent : SQColor.label)
                .padding(.horizontal, SQSpace.md2)
                .frame(minHeight: 44)
                .background(selected ? SQColor.brandRed : SQColor.chip, in: Capsule(style: .continuous))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func rowsCard(_ rooms: [RoomSummary], identifierPrefix: String = "rooms.row.") -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rooms.enumerated()), id: \.element.id) { index, room in
                if index > 0 { Divider().padding(.leading, 62) }
                Button {
                    Haptics.light()
                    openedRoom = room
                } label: {
                    RoomRowLabel(room: room)
                        .padding(.horizontal, SQSpace.md)
                        .padding(.vertical, SQSpace.xs2)
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityIdentifier("\(identifierPrefix)\(room.id)")
            }
        }
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }

    struct RoomGroup: Equatable {
        let title: String
        let rooms: [RoomSummary]
    }

    /// Les salons nationaux d'abord, puis une carte par région ou territoire, dans l'ordre alphabétique.
    static func groups(of rooms: [RoomSummary], operatorFilter: String?, excluding lastOpenedId: String? = nil) -> [RoomGroup] {
        let kept = rooms.filter { room in
            guard room.id != lastOpenedId else { return false }
            guard let operatorFilter else { return true }
            return room.operatorKey == operatorFilter
        }
        var result: [RoomGroup] = []
        let national = kept.filter(\.isNational)
        if !national.isEmpty { result.append(RoomGroup(title: String(localized: "Toute la France"), rooms: national)) }
        let regional = Dictionary(grouping: kept.filter { !$0.isNational }, by: { $0.region?.name ?? $0.name })
        for name in regional.keys.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
            result.append(RoomGroup(title: name, rooms: regional[name] ?? []))
        }
        return result
    }

    /// Les opérateurs ayant au moins un salon, les quatre métropolitains d'abord.
    static func operatorKeys(of rooms: [RoomSummary]) -> [String] {
        let present = Set(rooms.compactMap(\.operatorKey))
        let metro = RoomsLogic.metroOperators.filter(present.contains)
        let others = present.subtracting(RoomsLogic.metroOperators).sorted()
        return metro + others
    }
}

/// Le modèle d'un salon ouvert : première page, pages plus anciennes, relecture toutes les 15 s.
///
/// iOS n'utilise pas le canal temps réel `room:<id>` : le contrat prévoit une relecture de la
/// première page. Elle se fusionne par identifiant et ne déplace rien si l'utilisateur lit plus bas :
/// les nouveaux messages attendent alors derrière une pastille.
@MainActor
final class RoomThreadModel: ObservableObject {
    static let refreshInterval: UInt64 = 15_000_000_000

    @Published private(set) var messages: [RoomMessage] = []
    @Published private(set) var nextCursor: String?
    @Published private(set) var loading = true
    @Published private(set) var loadError: String?
    /// Le serveur ne connaît pas ce salon.
    @Published private(set) var unavailable = false
    @Published private(set) var loadingMore = false
    @Published private(set) var moreFailed = false
    @Published private(set) var posting = false
    @Published var postError: String?
    @Published var actionError: String?
    @Published private(set) var deletingId: String?
    @Published private(set) var live: [RoomLiveShare] = []
    /// Messages arrivés pendant que l'utilisateur lit plus bas, pas encore affichés.
    @Published private(set) var pendingCount = 0

    private let roomId: String
    private let service: RoomsServicing
    private var pending: [RoomMessage]?
    private var loadedMorePages = false

    init(roomId: String, service: RoomsServicing) {
        self.roomId = roomId
        self.service = service
    }

    func load() async {
        loading = true
        loadError = nil
        unavailable = false
        defer { loading = false }
        do {
            let page = try await service.messages(roomId: roomId, cursor: nil)
            messages = page.messages
            nextCursor = page.nextCursor
            pending = nil
            pendingCount = 0
            loadedMorePages = false
            moreFailed = false
        } catch {
            guard !error.isCancellation else { return }
            if case .http(let status, _, _, _, _) = error as? APIError, status == 404 {
                unavailable = true
            } else {
                loadError = error.userFacingMessage
            }
        }
    }

    /// Relit la première page. `isAtTop` faux : les nouveautés attendent, rien ne bouge sous le doigt.
    func refresh(isAtTop: Bool) async {
        guard !loading, loadError == nil, !unavailable else { return }
        guard let page = try? await service.messages(roomId: roomId, cursor: nil) else { return }
        let base = pending ?? messages
        let merged: [RoomMessage]
        if loadedMorePages {
            merged = RoomsLogic.refreshed(firstPage: page.messages, hasMore: page.nextCursor != nil, existing: base)
        } else {
            merged = page.messages
            nextCursor = page.nextCursor
        }
        let added = RoomsLogic.newIds(in: merged, comparedTo: messages)
        if isAtTop || added.isEmpty {
            messages = merged
            pending = nil
            pendingCount = 0
        } else {
            pending = merged
            pendingCount = added.count
        }
    }

    /// Affiche les messages mis en attente (l'utilisateur touche la pastille ou revient en haut).
    func applyPending() {
        guard let pending else { return }
        messages = pending
        self.pending = nil
        pendingCount = 0
    }

    func loadMore() async {
        guard let cursor = nextCursor, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = try await service.messages(roomId: roomId, cursor: cursor)
            messages = RoomsLogic.appending(page.messages, to: messages)
            pending = pending.map { RoomsLogic.appending(page.messages, to: $0) }
            nextCursor = page.nextCursor
            loadedMorePages = true
            moreFailed = false
        } catch {
            if !error.isCancellation { moreFailed = true }
        }
    }

    /// Les partages radio en cours (connecté seulement). Un échec garde ce qui est affiché.
    func refreshLive() async {
        guard let shares = try? await service.live(roomId: roomId) else { return }
        live = shares
    }

    func post(_ text: String) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !posting else { return false }
        posting = true
        postError = nil
        defer { posting = false }
        do {
            // Le serveur renvoie le message tel qu'il l'a enregistré : on l'affiche sans relire le fil.
            let message = try await service.post(roomId: roomId, text: text)
            if !messages.contains(where: { $0.id == message.id }) { messages.insert(message, at: 0) }
            if pending != nil, pending?.contains(where: { $0.id == message.id }) == false {
                pending?.insert(message, at: 0)
            }
            Haptics.success()
            return true
        } catch {
            // Le brouillon reste pour un nouvel essai.
            if !error.isCancellation {
                Haptics.error()
                postError = error.userFacingMessage
            }
            return false
        }
    }

    /// Membre bloqué : ce qu'il a écrit quitte l'écran, sans attendre la relecture.
    func removeAuthor(_ userId: String) {
        messages.removeAll { $0.author.id == userId }
        pending?.removeAll { $0.author.id == userId }
        live.removeAll { $0.author.id == userId }
    }

    func delete(_ message: RoomMessage) async {
        deletingId = message.id
        actionError = nil
        defer { deletingId = nil }
        do {
            try await service.delete(messageId: message.id)
            messages.removeAll { $0.id == message.id }
            pending?.removeAll { $0.id == message.id }
        } catch {
            if !error.isCancellation { actionError = error.userFacingMessage }
        }
    }
}

/// Un salon ouvert : les messages, le direct radio des autres membres, le champ d'écriture.
struct RoomThreadView: View {
    let room: RoomSummary

    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var inAppNotifications: SQInAppNotificationCenter
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model: RoomThreadModel
    @State private var draft = ""
    @State private var atTop = true
    @State private var pendingDelete: RoomMessage?
    @State private var reportTarget: RoomMessage?
    /// Membre à bloquer depuis le menu d'un de ses messages, en attente de l'alerte.
    @State private var blockingAuthor: SocialFeedAuthor?
    /// Vrai après un passage de l'app hors du premier plan : la relecture part sans attendre.
    @State private var leftTheApp = false

    private static let textLimit = 1000
    private static let topAnchor = "rooms.thread.top"

    init(room: RoomSummary, service: RoomsServicing) {
        self.room = room
        _model = StateObject(wrappedValue: RoomThreadModel(roomId: room.id, service: service))
    }

    private var isSignedIn: Bool {
        AppEnvironment.usesDemoData || LocalAccountScope.sessionSnapshot() != nil
    }

    private var canPost: Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !model.posting && !text.isEmpty && text.count <= Self.textLimit
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: SQSpace.lg) {
                    Color.clear.frame(height: 1)
                        .id(Self.topAnchor)
                        .onAppear { atTop = true }
                        .onDisappear { atTop = false }
                    SQPageTitle(
                        title: LocalizedStringKey(room.name),
                        subtitle: Text("Salon public : tout le monde peut lire. Les messages ne sont pas chiffrés.")
                    )
                    if isSignedIn && !model.live.isEmpty { liveSection }
                    if let actionError = model.actionError { SQInlineError(message: actionError) }
                    messagesSection
                }
                .padding(.horizontal, SQSpace.lg)
                .padding(.top, SQSpace.sm)
                .padding(.bottom, SQSpace.xxl)
                .sqReadableWidth()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("rooms.thread")
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { composerBar(proxy) }
            .overlay(alignment: .top) { pendingPill(proxy) }
        }
        .navigationTitle(Text(verbatim: room.name))
        .sqPageBar(title: LocalizedStringKey(room.name), backIdentifier: "rooms.thread.back")
        .signalQuestBackground()
        .onAppear { services.router.isDockHidden = true }
        .onDisappear {
            services.router.isDockHidden = false
            RoomSeenStore.markSeen(room.id)
        }
        .task(id: room.id) {
            RoomLastOpenedStore.save(room)
            await model.load()
            RoomSeenStore.markSeen(room.id)
            if isSignedIn { await model.refreshLive() }
        }
        // Relecture toutes les 15 s tant que l'écran est affiché et l'app active : `task(id:)` annule
        // la boucle quand l'écran disparaît ou que l'app passe en arrière-plan.
        .task(id: scenePhase) {
            guard scenePhase == .active else {
                leftTheApp = true
                return
            }
            // Au retour dans l'app, le salon se relit tout de suite, puis toutes les 15 s.
            if leftTheApp {
                leftTheApp = false
                await model.refresh(isAtTop: atTop)
                if isSignedIn { await model.refreshLive() }
            }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: RoomThreadModel.refreshInterval)
                guard !Task.isCancelled else { return }
                await model.refresh(isAtTop: atTop)
                if isSignedIn { await model.refreshLive() }
            }
        }
        .alert(
            "Supprimer ce message ?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { message in
            Button("Supprimer", role: .destructive) {
                pendingDelete = nil
                Task { await model.delete(message) }
            }
            Button("Annuler", role: .cancel) { pendingDelete = nil }
        } message: { _ in
            Text("Il disparaîtra du salon pour tout le monde.")
        }
        .sqPresent(item: $reportTarget) { message in
            ReportSheet(target: .roomMessage(message.id), service: services.reports)
        }
        .blockAuthorAlert($blockingAuthor, friends: services.friends, notifications: inAppNotifications)
        // Un blocage, d'ici ou d'ailleurs : ses messages quittent le salon aussitôt.
        .onReceive(NotificationCenter.default.publisher(for: .sqMemberBlocked)) { note in
            if let userId = note.userInfo?["userId"] as? String { model.removeAuthor(userId) }
        }
    }

    // MARK: Direct radio

    /// Les partages radio en cours des autres membres, en lecture seule.
    private var liveSection: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text("En direct · radio partagée")
                .sqKicker()
                .accessibilityAddTraits(.isHeader)
            ForEach(model.live) { share in
                liveCard(share)
            }
        }
        .accessibilityIdentifier("rooms.thread.live")
    }

    private func liveCard(_ share: RoomLiveShare) -> some View {
        HStack(alignment: .top, spacing: SQSpace.md) {
            SQAvatar(url: share.author.avatarUrl, name: share.author.displayName, size: 38)
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                Text(verbatim: share.author.displayName)
                    .font(SQType.rowTitle)
                    .foregroundStyle(SQColor.label)
                if let line = Self.liveLine(share), !line.isEmpty {
                    Text(verbatim: line)
                        .font(SQType.caption)
                        .monospacedDigit()
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let download = share.download {
                    Text(verbatim: "\(Int(download.mbps.rounded())) \(String(localized: "Mbit/s"))")
                        .font(SQType.caption(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(SQColor.label)
                }
            }
            Spacer(minLength: 0)
            if let date = share.updatedAt {
                Text(date, format: .relative(presentation: .named))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
        }
        .padding(SQSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// « 5G · N78 · PCI 417 · -91 dBm · SINR 17 dB », puis le réseau observé s'il est connu.
    static func liveLine(_ share: RoomLiveShare) -> String? {
        var parts: [String] = []
        if let summary = share.radio?.summary, !summary.isEmpty { parts.append(summary) }
        if let network = share.network { parts.append(RoomsLogic.operatorLabel(network)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Messages

    @ViewBuilder
    private var messagesSection: some View {
        if model.loading && model.messages.isEmpty {
            SQSpinner().frame(maxWidth: .infinity).padding(.vertical, SQSpace.xl)
        } else if model.unavailable {
            EmptyStateView(title: "Salon introuvable", message: "Ce salon n'existe plus.",
                           systemImage: "bubble.left.and.bubble.right")
        } else if let error = model.loadError, model.messages.isEmpty {
            ErrorStateView(title: "Impossible de charger le salon", message: error) {
                Task { await model.load() }
            }
        } else if model.messages.isEmpty {
            EmptyStateView(title: "Aucun message", message: "Sois le premier à écrire dans ce salon.",
                           systemImage: "bubble.left.and.bubble.right")
        } else {
            LazyVStack(alignment: .leading, spacing: SQSpace.lg) {
                ForEach(model.messages) { message in
                    messageRow(message)
                }
                if model.nextCursor != nil {
                    Button {
                        Task { await model.loadMore() }
                    } label: {
                        HStack(spacing: SQSpace.sm) {
                            Text(model.moreFailed ? "Réessayer de charger la suite" : "Voir les messages plus anciens")
                            if model.loadingMore { SQSpinner() }
                        }
                        .font(SQFont.body(14, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(SQColor.accentInk)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .disabled(model.loadingMore)
                }
            }
        }
    }

    private func messageRow(_ message: RoomMessage) -> some View {
        HStack(alignment: .top, spacing: SQSpace.md) {
            SQAvatar(url: message.author.avatarUrl, name: message.author.displayName, size: 34)
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
                    Text(verbatim: message.author.displayName)
                        .font(SQFont.body(15, .semibold, relativeTo: .subheadline))
                        .sqSingleLine()
                    if let date = message.createdAt {
                        Text(date, format: .relative(presentation: .named))
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                            .sqSingleLine()
                    }
                }
                if let summary = message.radio?.summary, !summary.isEmpty {
                    Label {
                        Text(verbatim: summary).monospacedDigit()
                    } icon: {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                    }
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                }
                Text(verbatim: message.text)
                    .font(SQType.body)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            if message.canDelete || isSignedIn {
                rowMenu(message)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rooms.message.\(message.id)")
    }

    private func rowMenu(_ message: RoomMessage) -> some View {
        SQMenu(Text(verbatim: message.author.displayName)) {
            SQActionSection {
                if message.canDelete {
                    SQAction("Supprimer", systemImage: "trash", role: .destructive) { pendingDelete = message }
                } else {
                    SQAction("Signaler", systemImage: "flag") { reportTarget = message }
                }
            }
            // Jamais sur soi-même ; le blocage passe par la même alerte que partout ailleurs.
            if isSignedIn && !message.own {
                SQActionSection {
                    SQAction(Text("Bloquer \(message.author.displayName)"), subtitle: Text("Masque ses publications et son profil"),
                             systemImage: "hand.raised", role: .destructive) { blockingAuthor = message.author }
                }
            }
        } label: {
            Group {
                if model.deletingId == message.id {
                    SQSpinner()
                } else {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(SQColor.labelSecondary)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .disabled(model.deletingId != nil)
        .accessibilityLabel(String(localized: "Actions sur le message"))
    }

    // MARK: Nouveaux messages et écriture

    @ViewBuilder
    private func pendingPill(_ proxy: ScrollViewProxy) -> some View {
        if model.pendingCount > 0 {
            Button {
                Haptics.selection()
                model.applyPending()
                withAnimation { proxy.scrollTo(Self.topAnchor, anchor: .top) }
            } label: {
                Label {
                    Text("\(model.pendingCount) nouveaux messages")
                } icon: {
                    Image(systemName: "arrow.up")
                }
                .font(SQType.chip)
                .foregroundStyle(SQColor.onAccent)
                .padding(.horizontal, SQSpace.md2)
                .frame(minHeight: 44)
                .background(SQColor.brandRed, in: Capsule(style: .continuous))
            }
            .buttonStyle(SQPressButtonStyle())
            .padding(.top, SQSpace.sm)
            .accessibilityIdentifier("rooms.thread.new")
        }
    }

    @ViewBuilder
    private func composerBar(_ proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            if let error = model.postError { SQInlineError(message: error) }
            if isSignedIn {
                HStack(alignment: .bottom, spacing: SQSpace.sm) {
                    TextField("Écrire dans ce salon…", text: $draft, axis: .vertical)
                        .lineLimit(1...4)
                        .font(SQType.body)
                        .padding(.horizontal, SQSpace.md)
                        .padding(.vertical, SQSpace.sm2)
                        .frame(minHeight: 44)
                        .background(SQColor.fill, in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
                        .disabled(model.posting)
                        .accessibilityIdentifier("rooms.thread.field")
                    Button {
                        Task {
                            if await model.post(draft) {
                                draft = ""
                                withAnimation { proxy.scrollTo(Self.topAnchor, anchor: .top) }
                            }
                        }
                    } label: {
                        Group {
                            if model.posting {
                                SQSpinner()
                            } else {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 17, weight: .bold))
                                    .foregroundStyle(canPost ? SQColor.onAccent : SQColor.labelSecondary)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .background(canPost ? SQColor.brandRed : SQColor.fill, in: Circle())
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .disabled(!canPost)
                    .accessibilityLabel(String(localized: "Publier"))
                    .accessibilityIdentifier("rooms.thread.post")
                }
                if draft.count > Self.textLimit - 100 {
                    Text("\(draft.count)/\(Self.textLimit)")
                        .font(SQType.caption)
                        .monospacedDigit()
                        .foregroundStyle(draft.count > Self.textLimit ? SQColor.dangerInk : SQColor.labelSecondary)
                }
            } else {
                Text("Connecte-toi pour écrire dans ce salon.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .frame(minHeight: 44)
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SQColor.surface)
    }
}
