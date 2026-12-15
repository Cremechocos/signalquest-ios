import SwiftUI

@MainActor
final class FriendsViewModel: ObservableObject {
    @Published var friends: [Friend] = []
    @Published var receivedRequests: [FriendRequest] = []
    @Published var sentRequests: [FriendRequest] = []
    @Published var blocked: [BlockedUser] = []
    @Published var errorMessage: String?
    @Published var isLoading = false
    /// Demandes dont l'action (accepter, refuser, annuler) est en cours : leur
    /// rangée est désactivée, un second appui ne part pas en double requête.
    @Published private(set) var busyRequestIds: Set<String> = []

    private let service: FriendsServicing
    init(service: FriendsServicing) { self.service = service }

    /// Les trois chargements sont INDÉPENDANTS.
    ///
    /// Le code précédent enchaînait trois `try await` dans un seul `do/catch` :
    /// un échec sur `blocks()` — la liste la moins importante — faisait perdre
    /// les amis et les demandes déjà récupérés avec succès, et l'écran
    /// paraissait vide. On conserve désormais ce qui a réussi et on ne signale
    /// que ce qui a échoué.
    func load() async {
        isLoading = true
        defer { isLoading = false }

        // `Result(catching:)` n'a pas de variante asynchrone : on encapsule.
        let service = self.service
        async let friendsResult = Self.attempt { try await service.list() }
        async let requestsResult = Self.attempt { try await service.requests() }
        async let blocksResult = Self.attempt { try await service.blocks() }

        var failures: [Error] = []

        switch await friendsResult {
        case .success(let value): friends = value
        case .failure(let error): failures.append(error)
        }
        switch await requestsResult {
        case .success(let value):
            receivedRequests = value.received
            sentRequests = value.sent
        case .failure(let error): failures.append(error)
        }
        switch await blocksResult {
        case .success(let value): blocked = value
        case .failure(let error): failures.append(error)
        }

        // Une annulation (changement d'écran, rafraîchissement concurrent) n'est
        // pas une erreur à montrer.
        let reportable = failures.filter { !$0.isCancellation }
        errorMessage = reportable.first.map { $0.userFacingMessage }
    }

    func accept(_ request: FriendRequest) async {
        await performOnRequest(request) { try await self.service.accept(requestId: request.id) }
    }

    func decline(_ request: FriendRequest) async {
        await performOnRequest(request) { try await self.service.decline(requestId: request.id) }
    }

    /// Annule une demande que j'ai envoyée.
    func cancel(_ request: FriendRequest) async {
        await performOnRequest(request) { try await self.service.cancelRequest(requestId: request.id) }
    }

    private func performOnRequest(_ request: FriendRequest, _ action: @escaping () async throws -> Void) async {
        guard !busyRequestIds.contains(request.id) else { return }
        busyRequestIds.insert(request.id)
        defer { busyRequestIds.remove(request.id) }
        await perform(action)
    }

    func remove(_ friend: Friend) async {
        await perform { try await self.service.remove(userId: friend.userId) }
    }

    /// Sans cette action, un blocage était définitif : aucun moyen de revenir en
    /// arrière depuis l'app.
    func unblock(_ user: BlockedUser) async {
        await perform { try await self.service.unblock(userId: user.userId) }
    }

    private nonisolated static func attempt<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async -> Result<T, Error> {
        do { return .success(try await operation()) } catch { return .failure(error) }
    }

    private func perform(_ action: @escaping () async throws -> Void) async {
        do {
            try await action()
            await load()
        } catch {
            guard !error.isCancellation else { return }
            errorMessage = error.userFacingMessage
        }
    }
}

struct FriendsListView: View {
    @StateObject private var model: FriendsViewModel
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var router: AppRouter
    @State private var showAddFriend = false
    /// Ami dont le fil est en cours d'ouverture ou de création (bouton « Écrire »).
    @State private var writingToUserId: String?
    /// Ami dont on consulte le profil public (push UserProfileView).
    @State private var profileAuthor: SocialFeedAuthor?
    /// Débloquer réintroduit quelqu'un dans le champ social de l'utilisateur :
    /// confirmation explicite, comme pour bloquer.
    @State private var unblockTarget: BlockedUser?
    /// Retirer un ami se confirme, comme débloquer (SOC-22).
    @State private var removalTarget: Friend?
    init(service: FriendsServicing) {
        _model = StateObject(wrappedValue: FriendsViewModel(service: service))
    }

    private var isUnblockConfirmationPresented: Binding<Bool> {
        Binding(
            get: { unblockTarget != nil },
            set: { if !$0 { unblockTarget = nil } }
        )
    }

    private var isEverythingEmpty: Bool {
        model.friends.isEmpty && model.receivedRequests.isEmpty
            && model.sentRequests.isEmpty && model.blocked.isEmpty
    }

    var body: some View {
        List {
            SQPageTitle(title: "Amis")
                .listRowInsets(EdgeInsets(top: SQSpace.xs, leading: SQSpace.lg, bottom: SQSpace.sm, trailing: SQSpace.lg))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            // Chargement partiel ou action en échec : ce qui est là reste, l'erreur
            // se dit en tête de liste pour ne pas rester hors de l'écran.
            if let error = model.errorMessage, !isEverythingEmpty {
                Section {
                    SQInlineError(message: error)
                        .padding(SQSpace.md2)
                        .background(SQColor.dangerSoft, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 5, leading: SQSpace.lg, bottom: 5, trailing: SQSpace.lg))
                }
            }
            if model.isLoading && model.friends.isEmpty && model.receivedRequests.isEmpty {
                SQSpinner().tint(SQColor.brandRed).frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else if isEverythingEmpty, let error = model.errorMessage {
                // Rien de chargé : l'erreur tient lieu d'écran, pas une liste
                // « Amis (0) » qui laisserait croire qu'on n'a aucun ami.
                ErrorStateView(title: "Amis indisponibles", message: error) {
                    Task { await model.load() }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else if isEverythingEmpty {
                EmptyStateView(
                    title: "Aucun ami",
                    message: "Ajoute des membres pour partager ta position et comparer vos mesures.",
                    systemImage: "person.2"
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if !model.receivedRequests.isEmpty {
                Section {
                    ForEach(model.receivedRequests) { request in
                        cardRow { requestRow(request) }
                    }
                } header: {
                    sectionHeader("Demandes reçues")
                }
            }
            if !model.sentRequests.isEmpty {
                Section {
                    ForEach(model.sentRequests) { request in
                        cardRow { sentRequestRow(request) }
                    }
                } header: {
                    sectionHeader("Demandes envoyées")
                }
            }
            // Pas de « Amis (0) » sous l'état vide ou le spinner : la section n'existe
            // que s'il y a des amis.
            if !model.friends.isEmpty {
            Section {
                ForEach(model.friends) { friend in
                    // Deux boutons côte à côte (profil, écrire) : un bouton ne s'imbrique
                    // pas dans le bouton de la carte.
                    cardSurface {
                        HStack(spacing: SQSpace.xs) {
                            Button {
                                Haptics.light()
                                profileAuthor = SocialFeedAuthor(
                                    id: friend.userId,
                                    name: friend.name,
                                    handle: friend.handle,
                                    avatarUrl: friend.avatarUrl,
                                    isFriend: true,
                                    isFollowing: nil,
                                    liveRadio: nil
                                )
                            } label: {
                                friendRow(friend)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(SQPressButtonStyle())
                            .accessibilityHint(SQElision.apply(String(localized: "Ouvre le profil de \(friend.displayName)"), name: friend.displayName))
                            .accessibilityValue(friend.presence?.isOnline == true ? Text("En ligne") : Text(verbatim: ""))
                            writeButton(friend)
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 5, leading: SQSpace.lg, bottom: 5, trailing: SQSpace.lg))
                    .swipeActions {
                        Button(role: .destructive) { removalTarget = friend } label: {
                            Label("Retirer", systemImage: "person.fill.xmark")
                        }
                    }
                }
            } header: {
                sectionHeader(String(localized: "Amis (\(model.friends.count))"))
            }
            }
            if !model.blocked.isEmpty {
                Section {
                    ForEach(model.blocked) { user in
                        cardRow {
                            HStack(spacing: SQSpace.md) {
                                SQAvatar(url: user.avatarUrl, name: user.displayName)
                                    .opacity(0.55)
                                    .accessibilityHidden(true)
                                Text(user.displayName)
                                    .font(SQType.body)
                                    .foregroundStyle(SQColor.labelSecondary)
                                Spacer()
                                Button {
                                    Haptics.light()
                                    unblockTarget = user
                                } label: {
                                    Text("Débloquer")
                                        .font(SQType.button)
                                        .foregroundStyle(SQColor.accentInk)
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Débloquer \(user.displayName)")
                            }
                        }
                    }
                } header: {
                    sectionHeader("Bloqués")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .signalQuestBackground()
        .navigationTitle("Amis")
        .sqPageBar(title: "Amis", backIdentifier: "friends.back") {
            SQIconButton("person.badge.plus", label: "Ajouter un ami", identifier: "friends.add") { showAddFriend = true }
        }
        .sheet(isPresented: $showAddFriend) {
            AddFriendSheet(messages: services.messages, friends: services.friends) {
                await model.load()
            }
        }
        .navigationDestinationItemCompat($profileAuthor) { author in
            UserProfileView(userId: author.id, prefill: author, service: services.feed)
        }
        .onChangeCompat(of: profileAuthor) { _, newValue in
            // Au retour du profil, l'amitié a pu être retirée ou l'utilisateur
            // bloqué : on resynchronise la liste.
            if newValue == nil { Task { await model.load() } }
        }
        .confirmationDialog(
            "Débloquer cette personne ?",
            isPresented: isUnblockConfirmationPresented,
            titleVisibility: .visible,
            presenting: unblockTarget
        ) { user in
            Button("Débloquer") {
                unblockTarget = nil
                Task { await model.unblock(user) }
            }
            Button("Annuler", role: .cancel) { unblockTarget = nil }
        } message: { user in
            Text("\(user.displayName) pourra de nouveau voir ton profil et te contacter.")
        }
        .confirmationDialog(
            "Retirer cette personne de tes amis ?",
            isPresented: Binding(get: { removalTarget != nil }, set: { if !$0 { removalTarget = nil } }),
            titleVisibility: .visible,
            presenting: removalTarget
        ) { friend in
            Button("Retirer", role: .destructive) {
                removalTarget = nil
                Task { await model.remove(friend) }
            }
            Button("Annuler", role: .cancel) { removalTarget = nil }
        } message: { friend in
            Text("\(friend.displayName) ne sera plus dans ta liste d’amis.")
        }
        .task { await model.load() }
        .sqRefreshable { await model.load() }
    }

    /// Demande que J'AI envoyée : on affiche le destinataire (et non
    /// l'expéditeur, qui serait moi), avec l'annulation.
    private func sentRequestRow(_ request: FriendRequest) -> some View {
        let recipient = request.recipient
        let name: String = recipient?.displayName ?? MemberIdentity.someone
        let avatar: URL? = recipient?.avatarUrl
        return HStack(spacing: SQSpace.md) {
            SQAvatar(url: avatar, name: name)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(SQType.body)
                    .foregroundStyle(SQColor.label)
                Text("En attente de réponse")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
            Spacer()
            Button("Annuler") {
                Haptics.light()
                Task { await model.cancel(request) }
            }
            .font(SQType.button)
            .foregroundStyle(SQColor.labelSecondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
            .accessibilityLabel("Annuler la demande envoyée à \(name)")
        }
        .disabled(model.busyRequestIds.contains(request.id))
    }

    /// En-tête de section Figtree, casse normale (plus de MAJUSCULES système).
    private func sectionHeader(_ title: String) -> some View {
        Text(LocalizedStringKey(title))
            .font(SQType.subhead)
            .foregroundStyle(SQColor.labelSecondary)
            .textCase(nil)
    }

    /// Habillage carte douce seul (surface, rayon 14, ombre repos), sans les
    /// réglages de rangée de liste — réutilisé par la rangée-bouton des amis
    /// pour que le press scale s'applique à toute la carte.
    private func cardSurface<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, SQSpace.md2)
            .padding(.vertical, SQSpace.sm2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sqCardBackground(cornerRadius: SQRadius.md, elevation: .rest)
    }

    /// Rangée-carte douce : surface, rayon 14, ombre repos.
    private func cardRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        cardSurface(content: content)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 5, leading: SQSpace.lg, bottom: 5, trailing: SQSpace.lg))
    }

    private func requestRow(_ request: FriendRequest) -> some View {
        let name = request.user?.displayName ?? MemberIdentity.someone
        return HStack(spacing: SQSpace.sm2) {
            // Le profil du demandeur s'ouvre avant d'accepter.
            Button {
                guard let user = request.user else { return }
                profileAuthor = SocialFeedAuthor(
                    id: user.id,
                    name: user.name,
                    handle: user.handle,
                    avatarUrl: user.avatarUrl,
                    isFriend: false,
                    isFollowing: nil,
                    liveRadio: nil
                )
            } label: {
                HStack(spacing: SQSpace.sm2) {
                    SQAvatar(url: request.user?.avatarUrl, name: request.user?.displayName ?? "?")
                        .accessibilityHidden(true)
                    Text(name)
                        .font(SQType.subhead)
                        .foregroundStyle(SQColor.label)
                        .sqSingleLine()
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(SQPressButtonStyle())
            .disabled(request.user == nil)
            .accessibilityHint(SQElision.apply(String(localized: "Ouvre le profil de \(name)"), name: name))
            Spacer(minLength: SQSpace.sm)
            compactButton("Accepter", label: String(localized: "Accepter \(name)"), accented: true) {
                Task { await model.accept(request) }
            }
            compactButton("Refuser", label: String(localized: "Refuser \(name)"), accented: false) {
                Task { await model.decline(request) }
            }
        }
        .padding(.vertical, SQSpace.xs)
        .disabled(model.busyRequestIds.contains(request.id))
    }

    /// Petits boutons capsule des rangées : accepter = brique pleine,
    /// refuser = tuile crème secondaire — sans bordure (règle No-Border).
    private func compactButton(_ title: String, label: String, accented: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.medium()
            action()
        } label: {
            Text(LocalizedStringKey(title))
                .font(SQFont.body(13, .semibold, relativeTo: .footnote))
                .padding(.horizontal, SQSpace.md)
                .padding(.vertical, SQSpace.sm)
                .foregroundStyle(accented ? SQColor.onAccent : SQColor.label)
                .background(accented ? SQColor.brandRed : SQColor.surfaceMuted, in: Capsule(style: .continuous))
                .padding(.vertical, SQSpace.xs)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel(label)
    }

    /// Rond « Écrire » : ouvre le fil existant avec cet ami, sinon le crée.
    private func writeButton(_ friend: Friend) -> some View {
        Button {
            Haptics.light()
            Task { await write(to: friend) }
        } label: {
            Group {
                if writingToUserId == friend.userId {
                    SQSpinner().tint(SQColor.brandRed)
                } else {
                    Image(systemName: "bubble.left.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(SQColor.label)
                }
            }
            .frame(width: 36, height: 36)
            .background(SQColor.chip, in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(writingToUserId != nil)
        .accessibilityLabel("Écrire à \(friend.displayName)")
    }

    /// Fil direct existant : on l'ouvre. Sinon, création chiffrée (v2) quand
    /// cet appareil y est prêt ; autrement la feuille « Nouveau message », qui
    /// déroule l'activation du chiffrement avant de créer.
    private func write(to friend: Friend) async {
        guard writingToUserId == nil else { return }
        writingToUserId = friend.userId
        defer { writingToUserId = nil }
        do {
            let conversations = try await services.messages.conversations()
            if let existing = conversations.first(where: {
                !$0.isGroup && ($0.directPeerUserId == friend.userId
                    || $0.participants.contains { $0.userId == friend.userId })
            }) {
                router.route(toConversation: existing.id)
                return
            }
            let messaging = services.e2eeV2Messaging
            guard messaging.writesEnabled, let session = LocalAccountScope.sessionSnapshot(),
                  !messaging.lacksV2Readiness(session) else {
                router.openNewConversation = true
                router.route(toConversation: nil)
                return
            }
            switch await messaging.create(participantIds: [friend.userId], isGroup: false, title: nil, excludesWeb: false) {
            case .created(let conversationId, _):
                Haptics.success()
                router.route(toConversation: conversationId)
            case .failure(let failure) where failure.code == "E2EE_DIRECT_CONVERSATION_EXISTS":
                // Créé entre-temps ailleurs : on l'ouvre.
                if case .string(let existing)? = failure.details?["conversationId"] {
                    router.route(toConversation: existing)
                } else {
                    model.errorMessage = String(localized: "La conversation n’a pas pu être ouverte.")
                }
            case .failure(let failure):
                model.errorMessage = failure.kind == .retryable
                    ? EncryptedConversationSurfaces.retryableFailureText(failure)
                    : String(localized: "La conversation n’a pas pu être ouverte.")
            }
        } catch {
            guard !error.isCancellation else { return }
            model.errorMessage = error.userFacingMessage
        }
    }

    private func friendRow(_ friend: Friend) -> some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                SQAvatar(url: friend.avatarUrl, name: friend.displayName)
                if friend.presence?.isOnline == true {
                    Circle().fill(SQColor.success).frame(width: 14, height: 14)
                        .overlay(Circle().stroke(SQColor.surface, lineWidth: 2))
                        .offset(x: 2, y: 2)
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.displayName)
                    .font(SQType.subhead)
                    .foregroundStyle(SQColor.label)
                if let custom = friend.presence?.customStatus {
                    Text(custom).font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                } else if let last = friend.presence?.lastSeenAt, friend.presence?.isOnline != true {
                    Text(last, format: .relative(presentation: .named))
                        .font(SQFont.body(12, relativeTo: .caption2))
                        .foregroundStyle(SQColor.labelSecondary)
                }
            }
            Spacer()
        }
        .padding(.vertical, SQSpace.xxs)
    }
}

/// FRND-UX-01 : recherche d'utilisateurs + envoi d'une demande d'ami.
private struct AddFriendSheet: View {
    let messages: MessagesServicing
    let friends: FriendsServicing
    let onSent: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var results: [MessageSearchUser] = []
    @State private var busyId: String?
    @State private var errorMessage: String?
    /// Recherche en vol et dernière requête dont la réponse est arrivée (pour
    /// ne dire « aucun résultat » que pour ce qui est tapé).
    @State private var isSearching = false
    @State private var searchedQuery = ""

    private var showsNoResult: Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !isSearching && errorMessage == nil && !trimmed.isEmpty && searchedQuery == trimmed && results.isEmpty
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Nom, nom d’utilisateur ou e-mail", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(SQType.body)
                        .foregroundStyle(SQColor.label)
                        .padding(.horizontal, SQSpace.lg)
                        .frame(height: 44)
                        .sqFieldSurface(in: Capsule(style: .continuous))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: SQSpace.xs, leading: SQSpace.lg, bottom: SQSpace.sm, trailing: SQSpace.lg))
                    if isSearching || showsNoResult {
                        UserSearchStatusRow(isSearching: isSearching)
                            .listRowBackground(Color.clear)
                    }
                    ForEach(results) { user in
                        HStack(spacing: SQSpace.md) {
                            SQAvatar(url: user.avatarUrl, name: user.displayName, size: 36)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(user.displayName)
                                    .font(SQType.body)
                                    .foregroundStyle(SQColor.label)
                                if let subtitle = user.publicSubtitle {
                                    Text(verbatim: subtitle)
                                        .font(SQType.caption)
                                        .foregroundStyle(SQColor.labelSecondary)
                                }
                            }
                            Spacer()
                            // L'état d'amitié était décodé puis ignoré : le bouton
                            // « ajouter » s'affichait pour un ami (SOC-44).
                            if busyId == user.id {
                                SQSpinner().tint(SQColor.brandRed)
                            } else if user.isFriend == true {
                                friendStatus("Ami", systemImage: "person.fill.checkmark")
                            } else if user.hasPendingRequest == true {
                                friendStatus("Demande envoyée", systemImage: "clock")
                            } else if user.blockedByMe == true || user.blockedMe == true {
                                friendStatus("Indisponible", systemImage: "nosign")
                            } else {
                                Button { Task { await send(user) } } label: {
                                    Image(systemName: "person.badge.plus")
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(SQColor.brandRed)
                                        .frame(width: 38, height: 38)
                                        .background(SQColor.accentSoft, in: Circle())
                                        .padding(3)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(SQPressButtonStyle())
                                .accessibilityLabel("Envoyer une demande à \(user.displayName)")
                            }
                        }
                        .listRowBackground(SQColor.surface)
                        .listRowSeparatorTint(SQColor.separator)
                    }
                    if let errorMessage {
                        Text(errorMessage).font(SQType.caption).foregroundStyle(SQColor.dangerInk)
                            .listRowBackground(Color.clear)
                    }
                } header: {
                    Text("Résultats")
                        .font(SQType.subhead)
                        .foregroundStyle(SQColor.labelSecondary)
                        .textCase(nil)
                }
            }
            .scrollContentBackground(.hidden)
            .signalQuestBackground()
            .navigationTitle("Ajouter un ami")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fermer") { dismiss() }.tint(SQColor.brandRed)
                }
            }
            .onChangeCompat(of: query) { _, _ in
                // Debounce annulable : annule la requête précédente avant d'en relancer
                // une et abandonne si annulée pendant l'attente — évite les rafales
                // réseau et les réponses périmées qui écrasent les récentes.
                searchTask?.cancel()
                searchTask = Task {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    guard !Task.isCancelled else { return }
                    await search()
                }
            }
        }
        .presentationDetents([.large])
    }

    private func search() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { results = []; searchedQuery = ""; isSearching = false; return }
        isSearching = true
        // Une recherche en échec affichait « aucun résultat » (SOC-44).
        do {
            let found = try await messages.searchUsers(query: trimmed)
            guard !Task.isCancelled else { return }
            results = found
            searchedQuery = trimmed
            errorMessage = nil
        } catch {
            guard !error.isCancellation, !Task.isCancelled else { return }
            results = []
            errorMessage = error.userFacingMessage
        }
        isSearching = false
    }

    private func friendStatus(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(SQType.caption.weight(.semibold))
            .foregroundStyle(SQColor.labelSecondary)
            .labelStyle(.titleAndIcon)
    }

    private func send(_ user: MessageSearchUser) async {
        busyId = user.id
        errorMessage = nil
        defer { busyId = nil }
        do {
            try await friends.sendRequest(toUserId: user.id)
            Haptics.success()
            await onSent()
            dismiss()
        } catch {
            errorMessage = error.userFacingMessage
            Haptics.error()
        }
    }
}
