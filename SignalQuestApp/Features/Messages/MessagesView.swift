import SwiftUI
import ImageIO

@MainActor
final class MessagesViewModel: ObservableObject {
    @Published var conversations: [MessageConversation] = []
    @Published var isLoading = false
    @Published private(set) var hasLoadedInbox = false
    @Published var errorMessage: String?
    /// Échec d'une action sur une conversation (lu, épingle, sourdine, départ) :
    /// passager, il ne remplace pas la liste par « Messagerie indisponible ».
    @Published var actionError: String?
    /// Aperçus déchiffrés du dernier message, par id de conversation.
    @Published var decryptedPreviews: [String: String] = [:]
    /// Aperçus v2 déjà relus en arrière-plan, par conversation et enveloppe : un nouveau dernier message relance la relève.
    private var previewRefreshed: Set<String> = []
    static let maxPreviewRefreshes = 8
    /// Limite d'épinglage du compte (P2-46), quand le serveur la sert.
    @Published var pinLimit: Int?
    /// D'autres conversations existent côté serveur au-delà de celles chargées (B01).
    @Published private(set) var hasMoreConversations = false
    @Published private(set) var isLoadingMore = false
    /// La page suivante n'a pas pu être lue : « Réessayer » remplace le spinner.
    @Published private(set) var loadMoreFailed = false
    /// Dossiers du compte et leurs conversations.
    @Published private(set) var folders: [ConversationFolder] = []
    /// Session focus en cours (échue ou inactive : `nil`).
    @Published private(set) var focus: MessageFocusSession?
    /// Nombre d'archivées, servi avec la liste par défaut. `nil` : le serveur ne
    /// sait pas archiver, et aucune action d'archivage ne se propose.
    @Published private(set) var shelvedSummary: ShelvedSummary?
    /// Non lues de toute la liste, au dernier chargement réussi ; rien ne s'y abonne.
    private(set) var serverUnreadCount: Int?
    /// Archivées chargées à l'ouverture de l'écran « Archivées ».
    @Published private(set) var shelvedConversations: [MessageConversation] = []
    @Published private(set) var isLoadingShelved = false
    /// Demandes de message en attente (DM-REQ-1), servies avec la liste par défaut. `nil` : le
    /// serveur ne propose pas les demandes, et la ligne « Demandes de message » n'existe pas.
    @Published private(set) var requestsSummary: MessageRequestsSummary?
    /// Demandes chargées à l'ouverture de leur écran.
    @Published private(set) var requestConversations: [MessageConversation] = []
    @Published private(set) var isLoadingRequests = false
    private var organizationSeededForDemo = false
    private var nextCursor: String?
    /// Pages déjà chargées : une relecture périodique les refait toutes, sinon elle
    /// ferait disparaître les plus anciennes que l'on vient de faire défiler.
    private var loadedPages = 1
    /// Conversation affichée par-dessus la liste : une relecture la garde même quand les
    /// pages relues ne la portent pas (ouverte depuis une notification, la recherche ou un
    /// profil). Son écran n'existe que tant qu'elle est dans la liste : sinon il devenait
    /// vide, puis repartait de zéro à son retour.
    var openConversationId: String?
    static let pageSize = 50
    static let maxPages = 40

    /// « Épingler » ne se propose plus une fois la limite atteinte.
    var canPinMore: Bool {
        guard let pinLimit else { return true }
        return conversations.filter { $0.pinnedAt != nil }.count < pinLimit
    }

    private let service: MessagesServicing

    init(service: MessagesServicing) {
        self.service = service
    }

    /// L'archivage n'existe côté serveur que s'il a servi `shelvedSummary`.
    var supportsShelving: Bool { shelvedSummary != nil }

    /// `firstPageOnly` : le sondage et les messages reçus ne relisent que la page 1, au
    /// lieu de toutes les pages défilées, en série, toutes les 15 s (audit perf, E1). Le
    /// serveur trie par épingle puis par activité avec un curseur stable : une ancienne
    /// conversation qui reçoit un message remonte en page 1. Le retour d'une
    /// conversation et le tirer-pour-rafraîchir relisent toujours tout.
    func load(firstPageOnly: Bool = false) async {
        defer { if !hasLoadedInbox { hasLoadedInbox = true } }
        if AppEnvironment.usesDemoData {
            // Sans serveur pour retenir l'épingle ou la lecture, une rangée déjà
            // affichée garde son état local ; le sondage ne l'efface plus.
            let shown = Dictionary(conversations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            conversations = (Array.demo + Array.demoSenderRequests + Array.demoBlocked).map { shown[$0.id] ?? $0 }.inDisplayOrder().filter { demo in
                !shelvedConversations.contains { $0.id == demo.id }
            }
            if !organizationSeededForDemo {
                shelvedSummary = ShelvedSummary(count: Array.demoShelved.count, unreadCount: 1)
                shelvedConversations = Array.demoShelved
                requestConversations = Array.demoRequests
                requestsSummary = MessageRequestsSummary(count: requestConversations.count, unreadCount: requestConversations.count)
            }
            errorMessage = nil
            return
        }
        isLoading = true
        defer { isLoading = false }
        if AppEnvironment.delaysLoadForQA {
            try? await Task.sleep(for: .seconds(4))
        }
        do {
            let first = try await service.conversationPage(cursor: nil, take: Self.pageSize)
            var all = Self.withoutIncomingRequests(first.conversations)
            var seen = Set(all.map(\.id))
            var last = first
            var pages = 1
            // Sondage : les pages suivantes restent celles de leur dernière lecture, curseur
            // compris. Une page 1 sans suite est toute la liste, et la remplace.
            let keepsLaterPages = firstPageOnly && loadedPages > 1 && first.hasMore
            if keepsLaterPages {
                all += conversations.filter { seen.insert($0.id).inserted }
            }
            // Relit les pages déjà défilées ; une page qui échoue garde ce qui précède.
            while !keepsLaterPages, pages < loadedPages, last.hasMore, let cursor = last.nextCursor {
                guard let page = try? await service.conversationPage(cursor: cursor, take: Self.pageSize) else { break }
                all += Self.withoutIncomingRequests(page.conversations).filter { seen.insert($0.id).inserted }
                last = page
                pages += 1
            }
            if let openId = openConversationId, !seen.contains(openId),
               let kept = conversations.first(where: { $0.id == openId }) {
                all.append(kept)
            }
            conversations = all.inDisplayOrder()
            pinLimit = first.pinLimit
            serverUnreadCount = first.unreadCount
            shelvedSummary = first.shelvedSummary
            requestsSummary = first.requestsSummary
            if !keepsLaterPages {
                loadedPages = pages
                hasMoreConversations = last.hasMore && last.nextCursor != nil
                nextCursor = last.nextCursor
                loadMoreFailed = false
            }
            errorMessage = nil
        } catch {
            serverUnreadCount = nil
            if !error.isCancellation { errorMessage = error.userFacingMessage }
        }
    }

    // MARK: Dossiers, focus, archivées

    /// Dossiers et session focus : relus à l'ouverture, au retour et au tirer-pour-rafraîchir.
    /// Un échec garde l'état affiché (la liste reste utilisable sans eux).
    func loadOrganization() async {
        if AppEnvironment.usesDemoData {
            if !organizationSeededForDemo {
                organizationSeededForDemo = true
                folders = ConversationFolder.demo
            }
            return
        }
        if let list = try? await service.conversationFolders() { folders = list }
        do {
            let session = try await service.focusSession()
            focus = session?.isRunning() == true ? session : nil
        } catch {
            // Session inconnue : on garde l'état précédent.
        }
    }

    /// L'heure de fin passée, la session focus s'efface sans attendre une relecture du serveur.
    func endFocusIfOver(at now: Date = Date()) {
        if let focus, !focus.isRunning(at: now) { self.focus = nil }
    }

    func folderIds(for conversationId: String) -> Set<String> {
        Set(folders.filter { $0.conversationIds.contains(conversationId) }.map(\.id))
    }

    /// Crée un dossier ; `nil` si le nom est vide ou si le serveur refuse.
    @discardableResult
    func createFolder(named name: String) async -> ConversationFolder? {
        let trimmed = Self.cleanFolderName(name)
        guard !trimmed.isEmpty else { return nil }
        do {
            let folder = try await service.createConversationFolder(name: trimmed)
            folders.append(folder)
            return folder
        } catch {
            if !error.isCancellation { actionError = String(localized: "Le dossier n’a pas pu être créé.") }
            return nil
        }
    }

    func renameFolder(_ folder: ConversationFolder, to name: String) async {
        let trimmed = Self.cleanFolderName(name)
        guard !trimmed.isEmpty, trimmed != folder.name else { return }
        let previous = folders
        update(folder: folder.id) { $0.name = trimmed }
        do {
            _ = try await service.renameConversationFolder(id: folder.id, name: trimmed)
        } catch {
            folders = previous
            if !error.isCancellation { actionError = String(localized: "Le dossier n’a pas pu être renommé.") }
        }
    }

    func deleteFolder(_ folder: ConversationFolder) async {
        let previous = folders
        folders.removeAll { $0.id == folder.id }
        do {
            try await service.deleteConversationFolder(id: folder.id)
        } catch {
            folders = previous
            if !error.isCancellation { actionError = String(localized: "Le dossier n’a pas pu être supprimé.") }
        }
    }

    /// Range ou retire une conversation d'un dossier (un dossier à la fois ; la
    /// conversation peut figurer dans plusieurs dossiers).
    func setConversation(_ conversationId: String, in folder: ConversationFolder, contained: Bool) async {
        let previous = folders
        var ids = folderIds(for: conversationId)
        if contained { ids.insert(folder.id) } else { ids.remove(folder.id) }
        update(folder: folder.id) { value in
            value.conversationIds.removeAll { $0 == conversationId }
            if contained { value.conversationIds.append(conversationId) }
        }
        do {
            try await service.setConversationFolders(Array(ids), conversationId: conversationId)
        } catch {
            folders = previous
            if !error.isCancellation { actionError = String(localized: "Le dossier n’a pas pu être modifié.") }
        }
    }

    private func update(folder id: String, _ transform: (inout ConversationFolder) -> Void) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        transform(&folders[index])
    }

    static func cleanFolderName(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ConversationFolder.maxNameLength))
    }

    func startFocus(conversationIds: [String], endsAt: Date?) async {
        do {
            let session = try await service.startFocus(name: nil, conversationIds: conversationIds, endsAt: endsAt)
            focus = session?.isRunning() == true ? session : nil
        } catch {
            if !error.isCancellation { actionError = String(localized: "Le mode focus n’a pas pu être activé.") }
        }
    }

    func endFocus() async {
        let previous = focus
        focus = nil
        do {
            try await service.endFocus()
        } catch {
            focus = previous
            if !error.isCancellation { actionError = String(localized: "Le mode focus n’a pas pu être désactivé.") }
        }
    }

    /// Archive (ou désarchive) pour soi. La conversation quitte tout de suite la
    /// liste affichée ; elle revient si le serveur refuse. `true` si c'est fait.
    @discardableResult
    func setShelved(_ shelved: Bool, _ conversation: MessageConversation, isUnread: Bool) async -> Bool {
        guard supportsShelving else { return false }
        let previousSummary = shelvedSummary
        let previousList = conversations
        let previousShelved = shelvedConversations
        if shelved {
            conversations.removeAll { $0.id == conversation.id }
            if let summary = shelvedSummary {
                shelvedSummary = ShelvedSummary(count: summary.count + 1, unreadCount: summary.unreadCount + (isUnread ? 1 : 0))
            }
        } else {
            shelvedConversations.removeAll { $0.id == conversation.id }
            if let summary = shelvedSummary {
                shelvedSummary = ShelvedSummary(count: summary.count - 1, unreadCount: summary.unreadCount - (isUnread ? 1 : 0))
            }
        }
        do {
            try await service.setConversationShelved(shelved, conversationId: conversation.id)
            return true
        } catch {
            conversations = previousList
            shelvedConversations = previousShelved
            shelvedSummary = previousSummary
            if !error.isCancellation {
                actionError = shelved
                    ? String(localized: "La conversation n’a pas pu être archivée.")
                    : String(localized: "La conversation n’a pas pu être désarchivée.")
            }
            return false
        }
    }

    /// Les archivées, lues à l'ouverture de leur écran.
    func loadShelved() async {
        if AppEnvironment.usesDemoData { return }
        isLoadingShelved = true
        defer { isLoadingShelved = false }
        do {
            shelvedConversations = try await service.shelvedConversations().inDisplayOrder()
            errorMessage = nil
        } catch {
            if !error.isCancellation { actionError = error.userFacingMessage }
        }
    }

    // MARK: - Demandes de message (DM-REQ-1)

    /// Le serveur écarte les demandes de la liste ordinaire ; ce filtre garde la liste, le badge et
    /// les accusés de distribution à l'abri d'une demande qui s'y glisserait quand même.
    static func withoutIncomingRequests(_ list: [MessageConversation]) -> [MessageConversation] {
        list.filter { $0.request?.isIncomingPending != true }
    }

    /// Les demandes en attente, lues à l'ouverture de leur écran. Un échec garde ce qui est affiché.
    func loadRequests() async {
        if AppEnvironment.usesDemoData { return }
        isLoadingRequests = true
        defer { isLoadingRequests = false }
        do {
            requestConversations = try await service.requestConversations().inDisplayOrder()
            if let summary = requestsSummary, summary.count != requestConversations.count {
                requestsSummary = MessageRequestsSummary(
                    count: requestConversations.count, unreadCount: min(summary.unreadCount, requestConversations.count)
                )
            }
        } catch {
            if !error.isCancellation { actionError = error.userFacingMessage }
        }
    }

    /// Accepte ou refuse une demande. Elle quitte tout de suite l'écran ; elle y revient si le serveur
    /// refuse. 404 et 409 veulent dire que la demande a déjà été réglée ailleurs : on relit alors.
    @discardableResult
    func decideRequest(_ conversation: MessageConversation, accept: Bool) async -> Bool {
        let previousList = requestConversations
        let previousSummary = requestsSummary
        requestConversations.removeAll { $0.id == conversation.id }
        if let summary = requestsSummary {
            requestsSummary = MessageRequestsSummary(
                count: summary.count - 1, unreadCount: min(summary.unreadCount, max(0, summary.count - 1))
            )
        }
        do {
            if accept {
                try await service.acceptMessageRequest(conversationId: conversation.id)
            } else {
                try await service.declineMessageRequest(conversationId: conversation.id)
            }
            if accept { await load() }
            return true
        } catch {
            if error.isCancellation {
                requestConversations = previousList
                requestsSummary = previousSummary
                return false
            }
            if case APIError.http(let status, let code, _, _, _) = error,
               status == 404 || (status == 409 && code == "MESSAGE_REQUEST_ALREADY_ACCEPTED") {
                actionError = error.userFacingMessage
                await load()
                await loadRequests()
                return false
            }
            requestConversations = previousList
            requestsSummary = previousSummary
            actionError = error.userFacingMessage
            return false
        }
    }

    /// Une conversation hors des pages chargées (notification, lien) : elle est
    /// lue seule et ajoutée à la liste, pour pouvoir être ouverte (B01).
    func ensureLoaded(id: String) async {
        guard openableConversation(id: id) == nil else { return }
        // Lue seule, une conversation ne dit pas qu'elle est archivée : la liste des archivées,
        // si. Sans elle, l'archivée ouverte depuis une notification revenait dans la liste (MSB-16).
        if shelvedConversations.isEmpty, !AppEnvironment.usesDemoData,
           let shelved = try? await service.shelvedConversations() {
            shelvedConversations = shelved.inDisplayOrder()
            guard openableConversation(id: id) == nil else { return }
        }
        guard let conversation = try? await service.conversation(id: id) else { return }
        // Une demande reçue en attente s'ouvre en aperçu, sans entrer dans la liste ordinaire.
        if conversation.request?.isIncomingPending == true {
            requestConversations = (requestConversations + [conversation]).inDisplayOrder()
        } else if conversation.shelved {
            // Une conversation archivée s'ouvre sans reparaître dans la liste par défaut.
            shelvedConversations = (shelvedConversations + [conversation]).inDisplayOrder()
        } else {
            conversations = (conversations + [conversation]).inDisplayOrder()
        }
    }

    /// Une conversation que l'on peut ouvrir : de la liste, ou des archivées chargées.
    func openableConversation(id: String) -> MessageConversation? {
        conversations.first { $0.id == id } ?? shelvedConversations.first { $0.id == id }
            ?? requestConversations.first { $0.id == id }
    }

    /// Page suivante de la liste, au défilement en bas (B01).
    func loadMore() async {
        guard hasMoreConversations, !isLoadingMore, loadedPages < Self.maxPages, let cursor = nextCursor else { return }
        isLoadingMore = true
        loadMoreFailed = false
        defer { isLoadingMore = false }
        guard let page = try? await service.conversationPage(cursor: cursor, take: Self.pageSize) else {
            loadMoreFailed = true
            return
        }
        let known = Set(conversations.map(\.id))
        conversations = (conversations + Self.withoutIncomingRequests(page.conversations).filter { !known.contains($0.id) }).inDisplayOrder()
        loadedPages += 1
        hasMoreConversations = page.hasMore && page.nextCursor != nil && loadedPages < Self.maxPages
        nextCursor = page.nextCursor
    }

    /// Déchiffre les aperçus des derniers messages des conversations E2EE une
    /// fois la clé déverrouillée. Best-effort : un échec laisse le cadenas.
    func decryptPreviews(e2ee: E2EEServicing?, v2: E2EEV2MessagingRuntime? = nil) async {
        // Les demandes s'y lisent aussi : leur premier message, quand l'appareil l'a déjà déchiffré.
        let readable = conversations + requestConversations
        // v2 : le dernier message vérifié et gardé ici, sans requête ni clé v1.
        if let v2 {
            // Le serveur ne sert aucun texte v2 : l'aperçu vient du message
            // déchiffré ici. S'il n'est pas encore relevé, la conversation se
            // relit en arrière-plan (les premières de la liste, l'une après
            // l'autre), comme à son ouverture (demande d'Alexandre, 08/11).
            var behind: [MessageConversation] = []
            for conversation in readable where EncryptedConversationSurfaces.isV2(conversation) {
                let preview = v2.latestPreview(conversationId: conversation.id)
                if let preview { decryptedPreviews[conversation.id] = preview.text }
                if let server = conversation.e2eeV2?.lastMessage, server.envelopeId != preview?.envelopeId {
                    behind.append(conversation)
                }
            }
            for conversation in behind.prefix(Self.maxPreviewRefreshes) {
                let key = conversation.id + "|" + (conversation.e2eeV2?.lastMessage?.envelopeId ?? "")
                guard previewRefreshed.insert(key).inserted else { continue }
                _ = await v2.refresh(
                    conversationId: conversation.id, isGroup: conversation.isGroup,
                    participantIds: conversation.participants.map(\.userId)
                )
                if let preview = v2.latestPreview(conversationId: conversation.id) {
                    decryptedPreviews[conversation.id] = preview.text
                }
            }
        }
        guard let e2ee, await e2ee.isUnlocked() else { return }
        for conversation in readable where conversation.e2eeEnabled == true {
            guard let last = conversation.lastMessage, last.isEncrypted,
                  decryptedPreviews[conversation.id] == nil else { continue }
            if let plain = try? await e2ee.decryptText(conversationId: conversation.id, message: last) {
                decryptedPreviews[conversation.id] = plain
            }
        }
    }

    func refreshAfterCreate() async {
        await load()
    }

    /// Marque la conversation comme lue (balayage ou appui long). L'état change
    /// tout de suite et revient si le serveur refuse.
    func markRead(_ conversation: MessageConversation) async {
        guard let lastMessageId = conversation.lastMessage?.id else { return }
        let previous = conversation.lastReadAt
        update(conversation.id) { $0.with(lastReadAt: conversation.lastMessageAt ?? Date()) }
        do {
            try await service.markRead(conversationId: conversation.id, lastMessageId: lastMessageId)
        } catch {
            update(conversation.id) { $0.with(lastReadAt: previous) }
            if !error.isCancellation { actionError = error.userFacingMessage }
        }
    }

    /// Remet en non lu (plan 3, vague 2) : le serveur ramène la lecture au tout
    /// début, la pastille et le badge reviennent.
    func markUnread(_ conversation: MessageConversation) async {
        let previous = conversation.lastReadAt
        update(conversation.id) { $0.with(lastReadAt: Date(timeIntervalSince1970: 0)) }
        do {
            try await service.markUnread(conversationId: conversation.id)
        } catch {
            update(conversation.id) { $0.with(lastReadAt: previous) }
            if !error.isCancellation { actionError = error.userFacingMessage }
        }
    }

    /// Épingle ou désépingle (plan 3, vague 2) : les épinglées passent en tête.
    func setPinned(_ pinned: Bool, _ conversation: MessageConversation) async {
        let previous = conversation.pinnedAt
        update(conversation.id) { $0.with(pinnedAt: pinned ? Date() : nil) }
        do {
            _ = try await service.setConversationPinned(pinned, conversationId: conversation.id)
        } catch {
            update(conversation.id) { $0.with(pinnedAt: previous) }
            if case APIError.http(_, "CONVERSATION_PIN_LIMIT", _, _, _) = error {
                actionError = String(localized: "Tu as déjà épinglé le nombre maximal de conversations. Désépingles-en une pour en épingler une autre.")
            } else if !error.isCancellation {
                actionError = error.userFacingMessage
            }
        }
    }

    /// Sourdine pour soi (#354) : affichée tout de suite, puis l'état retenu par
    /// le serveur ; rétablie si le serveur refuse.
    func setMuted(_ muted: Bool, mentionsMuted: Bool?, _ conversation: MessageConversation) async {
        let previous = (conversation.muted, conversation.mentionsMuted)
        update(conversation.id) { $0.with(muted: muted, mentionsMuted: mentionsMuted ?? $0.mentionsMuted) }
        do {
            let saved = try await service.setConversationMuted(muted, mentionsMuted: mentionsMuted, conversationId: conversation.id)
            update(conversation.id) { $0.with(muted: saved.muted, mentionsMuted: saved.mentionsMuted) }
        } catch {
            update(conversation.id) { $0.with(muted: previous.0, mentionsMuted: previous.1) }
            if !error.isCancellation { actionError = String(localized: "La sourdine n’a pas pu être enregistrée.") }
        }
    }

    /// Change une conversation, puis remet la liste dans son ordre d'affichage.
    private func update(_ id: String, _ transform: (MessageConversation) -> MessageConversation) {
        if conversations.firstIndex(where: { $0.id == id }) == nil,
           let shelvedIndex = shelvedConversations.firstIndex(where: { $0.id == id }) {
            var updated = shelvedConversations
            updated[shelvedIndex] = transform(updated[shelvedIndex])
            shelvedConversations = updated.inDisplayOrder()
            return
        }
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        var updated = conversations
        updated[index] = transform(updated[index])
        withAnimation(SQMotion.resolve(SQMotion.standard, UIAccessibility.isReduceMotionEnabled)) {
            conversations = updated.inDisplayOrder()
        }
    }

    /// Quitte la conversation (swipe) et la retire de la liste localement.
    func leave(_ conversation: MessageConversation, v2: E2EEV2MessagingRuntime? = nil, naming successor: String? = nil) async {
        do {
            // Conversation v2 : le départ passe par la chaîne signée (D.4).
            if let v2, v2.writesEnabled, EncryptedConversationSurfaces.isV2(conversation) {
                try await v2.leave(conversation, naming: successor)
            } else {
                try await service.leaveConversation(id: conversation.id)
            }
            conversations.removeAll { $0.id == conversation.id }
            shelvedConversations.removeAll { $0.id == conversation.id }
        } catch {
            if !error.isCancellation { actionError = error.userFacingMessage }
        }
    }
}

/// Vie limitée à la liste de cette fenêtre. Au passage pile ↔ colonnes, la
/// nouvelle vue reprend le même autosauveur, sans attendre son écriture disque.
@MainActor
final class SQConversationContinuity {
    private var current: MessageDraftAutosaver?
    private var focusedID: String?
    private var focusedInSplit = false
    /// Pièces jointes en préparation : comme le texte, elles suivent la conversation quand on
    /// plie ou déplie l'iPhone.
    var stagedAttachments: [StagedAttachment] = []

    func draft(for id: String) -> MessageDraftAutosaver {
        if let current, current.conversationId == id,
           current.ownerScopeId == LocalAccountScope.currentOwnerScopeId { return current }
        let next = MessageDraftAutosaver(conversationId: id)
        current = next
        focusedID = nil
        stagedAttachments = []
        return next
    }

    func focus(_ active: Bool, id: String, split: Bool) {
        if active {
            focusedID = id
            focusedInSplit = split
        } else if focusedID == id && focusedInSplit == split {
            focusedID = nil
        }
    }

    func shouldRestoreFocus(id: String, split: Bool) -> Bool {
        focusedID == id && focusedInSplit != split && current?.ownerScopeId == LocalAccountScope.currentOwnerScopeId
    }

    func clear() {
        current = nil
        focusedID = nil
        stagedAttachments = []
    }
}

private struct SQContinuityKey: EnvironmentKey {
    static let defaultValue: SQConversationContinuity? = nil
}

extension EnvironmentValues {
    var sqConversationContinuity: SQConversationContinuity? {
        get { self[SQContinuityKey.self] }
        set { self[SQContinuityKey.self] = newValue }
    }
}

struct MessagesView: View {
    @State private var continuity = SQConversationContinuity()
    @State private var keyboardCoversDock = false
    /// Deux colonnes ou une pile ; nil avant le premier affichage.
    @State private var showsColumns: Bool?
    /// L'écran vient de s'élargir : la pile se vide avant que les colonnes la remplacent.
    @State private var leavesStack = false
    /// Faux sous l'onglet Messages, dont la pile garde déjà la place du dock (`sqDockNavigationReserve`).
    @Environment(\.sqHasDock) private var hasDock
    @StateObject private var model: MessagesViewModel
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var session: AuthSessionViewModel
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var inAppNotifications: SQInAppNotificationCenter
    @EnvironmentObject private var networkPath: NetworkPathMonitor
    @EnvironmentObject private var historyRequests: E2EEAutoHistoryRequestCoordinator
    @EnvironmentObject private var historyKeyAlerts: E2EEAutoHistoryKeyAlertCoordinator
    @EnvironmentObject private var securityPrompt: SecurityPromptCoordinator
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.sqFitsTwoColumns) private var fitsTwoColumns
    /// Dernière conversation ouverte à côté de la liste (iPad), rétablie au lancement suivant.
    @SceneStorage("sq.messages.selectedConversationId") private var persistedSelection = ""
    private let service: MessagesServicing
    private let e2ee: E2EEServicing?
    @State private var showNewConversation = false
    /// Écrans venus du menu de Communauté avec la refonte de la navigation (16/12).
    @State private var showFriends = false
    @State private var showCalls = false
    @State private var showNotifications = false
    @State private var showE2EEUnlock = false
    /// Conversations v1 encore verrouillées : bandeau en tête de liste.
    @State private var offersE2EEUnlock = false
    @State private var routedConversationId: String?
    /// Quitter se confirme : le balayage suffisait à perdre la conversation (SOC-22).
    @State private var pendingLeave: MessageConversation?
    /// Dernier admin d'un groupe chiffré : successeur à nommer avant le départ (D.4).
    @State private var successorRequest: SuccessorRequest?

    struct SuccessorRequest: Identifiable {
        let conversation: MessageConversation
        let candidates: [String]
        var id: String { conversation.id }
    }
    /// Brouillons par conversation, lus sur l'appareil (plan 3, vague 1).
    @State private var drafts: [String: String] = [:]
    /// Recherche et filtre de la liste, appliqués sur l'appareil.
    @State private var query = ""
    @State private var filter: InboxFilter = .all
    /// Recherche dans le texte des messages (hors conversations chiffrées, lisibles seulement ici).
    @State private var messageHits: [MessageSearchResult] = []
    @State private var messageSearchTask: Task<Void, Never>?
    @State private var routedFocusMessageId: String?
    @State private var searchFocusRequest = 0
    /// Dossier choisi dans les puces ; `nil` quand une puce de filtre l'est.
    @State private var folderFilterId: String?
    /// Écran « Archivées » : même liste, alimentée par les conversations archivées.
    @State private var showingShelved = false
    /// Écran « Demandes de message » (DM-REQ-1).
    @State private var showingRequests = false
    @State private var folderSheet: FolderSheetRequest?
    @State private var showFocusSheet = false
    /// Feuille « Toutes ⌄ » sous le titre (page Messages allégée, choix d'Alexandre du 16/12).
    @State private var showListChoices = false
    /// Écran demandé depuis cette feuille, ouvert une fois la feuille partie.
    @State private var pendingListChoice: ListChoice?
    /// Champ de recherche ouvert par la loupe de l'en-tête.
    @State private var showsSearch = false

    enum ListChoice {
        case friends, calls, folders, focus
    }

    enum InboxFilter: String, CaseIterable {
        case all, unread, groups
        /// Conversations du mode focus en cours ; sans puce quand aucun focus ne court.
        case focus

        var title: LocalizedStringKey {
            switch self {
            case .all: "Toutes"
            case .unread: "Non lues"
            case .groups: "Groupes"
            case .focus: "Focus"
            }
        }

        var label: String {
            switch self {
            case .all: String(localized: "Toutes")
            case .unread: String(localized: "Non lues")
            case .groups: String(localized: "Groupes")
            case .focus: String(localized: "Focus")
            }
        }

        var systemImage: String {
            switch self {
            case .all: "bubble.left.and.bubble.right"
            case .unread: "message.badge"
            case .groups: "person.3"
            case .focus: "scope"
            }
        }
    }

    /// Ouverture de la feuille des dossiers, avec la conversation à y ranger dès
    /// la création d'un dossier (menu « Ranger dans un dossier › Nouveau dossier »).
    struct FolderSheetRequest: Identifiable {
        let id = UUID()
        var fileConversationId: String?
    }

    /// Insets des rangées : gap vertical de 14 pt entre cartes (2 × 7),
    /// marge d'écran 20 pt.
    private var cardRowInsets: EdgeInsets {
        EdgeInsets(top: 7, leading: SQSpace.xl, bottom: 7, trailing: SQSpace.xl)
    }

    init(service: MessagesServicing, e2ee: E2EEServicing? = nil) {
        self.service = service
        self.e2ee = e2ee
        _model = StateObject(wrappedValue: MessagesViewModel(service: service))
    }

    /// Relecture périodique de la liste : app au premier plan, aucune conversation ouverte.
    private var listIsPolling: Bool { scenePhase == .active && (usesSplitLayout || routedConversationId == nil) }

    /// iPad et iPhone Duo déplié : la liste à gauche, la conversation à droite. Un grand iPhone
    /// en paysage, large mais bas, garde la pile, comme un Duo déplié tenu en hauteur.
    private var hasRoomForColumns: Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular && fitsTwoColumns
    }

    /// La disposition affichée, qui suit `hasRoomForColumns` un instant après (`followRoom`).
    private var usesSplitLayout: Bool { showsColumns ?? hasRoomForColumns }

    /// Écran déplié, ou fenêtre agrandie : la page poussée se referme d'abord, puis les colonnes
    /// s'affichent. Passer droit aux colonnes laissait la conversation seule en pleine page, sans la
    /// liste, et son champ sous la barre d'onglets (vu sur iPad le 24/12).
    private func followRoom(_ hasRoom: Bool) {
        guard hasRoom else {
            leavesStack = false
            showsColumns = false
            return
        }
        guard showsColumns == false else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { leavesStack = true }
    }

    /// Pages ouvertes depuis l'en-tête et le menu de la liste.
    private var listPages: [SQPush] {
        [
            .page("friends", isPresented: $showFriends) {
                FriendsListView(service: services.friends)
            },
            .page("calls", isPresented: $showCalls) {
                CallHistoryView(service: services.calls)
            },
            .page("notifications", isPresented: $showNotifications) {
                NotificationsCenterView(service: services.notifications, badge: services)
            }
        ]
    }

    /// La conversation ouverte, poussée dans la pile (hors iPad en deux colonnes).
    private var conversationPush: SQPush {
        .item("conversation", $routedConversationId) { id in
            if let conversation = model.openableConversation(id: id) {
                ConversationDetailView(
                    conversation: conversation, service: service, e2ee: e2ee,
                    focusMessageId: routedFocusMessageId
                )
                .environment(\.sqConversationContinuity, continuity)
            }
        }
    }

    var body: some View {
        layout
            .onAppear { if showsColumns == nil { showsColumns = hasRoomForColumns } }
            .onChangeCompat(of: hasRoomForColumns) { _, hasRoom in followRoom(hasRoom) }
            .task(id: leavesStack) {
                guard leavesStack else { return }
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                showsColumns = true
                leavesStack = false
            }
    }

    @ViewBuilder
    private var layout: some View {
        if usesSplitLayout {
            NavigationSplitView(columnVisibility: .constant(.all)) {
                listColumn
                    .navigationSplitViewColumnWidth(min: SQTwoColumns.listMinimum, ideal: 400, max: 460)
            } detail: {
                splitDetail
                    .environment(\.sqWindowCornerInset, 0)
                    // Sans ce minimum, iOS gardait à la conversation une largeur plus grande et, dans une
                    // fenêtre moyenne, posait la liste par-dessus, la conversation grisée.
                    .navigationSplitViewColumnWidth(min: SQTwoColumns.detailMinimum, ideal: 520)
                    // La pile de l'onglet garde la place du dock, détail compris (17/12) ; hors
                    // d'elle, le détail l'ajoute lui-même.
                    .padding(.bottom, hasDock && SQDock.isInUse && !keyboardCoversDock ? SQDock.clearance : 0)
                    .background { SQPageSurface().ignoresSafeArea() }
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                              let screen = note.object as? UIScreen else { return }
                        keyboardCoversDock = frame.minY < screen.bounds.maxY && frame.maxY >= screen.bounds.maxY
                    }
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                        keyboardCoversDock = false
                    }
            }
            .navigationSplitViewStyle(.balanced)
            // Les colonnes commencent sous la barre d'onglets flottante : sans ce fond,
            // la bande derrière elle restait blanche au lieu du crème de l'app.
            .signalQuestBackground()
            // Poussée dans la pile du Feed : la barre de cette pile reste masquée,
            // le retour rond de la liste suffit.
            .toolbar(.hidden, for: .navigationBar)
            .sqKeepsSwipeBack()
            .onAppear { router.isDockHidden = false }
            .task { restorePersistedSelection() }
            .onChangeCompat(of: routedConversationId) { _, id in
                persistSelection(id)
                if id == nil { continuity.clear() }
                model.openConversationId = id
            }
        } else {
            listColumn
                .onChangeCompat(of: routedConversationId) { _, id in
                    model.openConversationId = id
                    // Retour à la liste : le dock revient dès le début du retour, pas
                    // après la fin de l'animation, où la conversation le rend (vidéo du 17/11).
                    if id == nil {
                        continuity.clear()
                        persistSelection(nil)
                        router.isDockHidden = false
                    }
                }
        }
    }

    /// Colonne de droite : la conversation choisie, ou l'invitation à en choisir une.
    @ViewBuilder
    private var splitDetail: some View {
        if let id = routedConversationId, let conversation = model.openableConversation(id: id) {
            ConversationDetailView(
                conversation: conversation, service: service, e2ee: e2ee,
                focusMessageId: routedFocusMessageId
            )
            .id(id)
            .environment(\.sqConversationContinuity, continuity)
            .environment(\.sqMessagesCloseDetail, { routedConversationId = nil })
        } else {
            EmptyStateView(
                title: "Choisis une conversation",
                message: "Elle s’affiche ici, à côté de ta liste.",
                systemImage: "bubble.left.and.bubble.right"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .signalQuestBackground()
            .accessibilityIdentifier("messages.split.placeholder")
        }
    }

    /// La conversation ouverte est gardée entre deux lancements (iPad seulement).
    private func persistSelection(_ id: String?) {
        persistedSelection = id ?? ""
    }

    private func restorePersistedSelection() {
        guard routedConversationId == nil, !persistedSelection.isEmpty else { return }
        let id = persistedSelection
        Task {
            if model.conversations.isEmpty { await model.load() }
            guard routedConversationId == nil else { return }
            await model.ensureLoaded(id: id)
            if model.openableConversation(id: id) != nil, routedConversationId == nil { routedConversationId = id }
        }
    }

    private var listColumn: some View {
        List {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                header
                if !networkPath.isOnline {
                    MessagesOfflineBanner()
                        .clipShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                }
                E2EEAutoLogAlertBanner()
                if historyKeyAlerts.showsBanner, !showingShelved, !showingRequests {
                    E2EEAutoHistoryKeyAlertBanner {
                        let api = services.api
                        Task { await historyKeyAlerts.open { E2EEAutoDevicesViewModel.live(api: api) } }
                    }
                }
                if !showingShelved, !showingRequests, let card = securityPrompt.card(for: currentUserId) {
                    SecurityPromptCardView(reason: card.reason, onAction: {
                        securityPrompt.dismissForAction()
                        router.route(toProfileScreen: .settings)
                    }, onLater: {
                        let service = SecurityPromptService(api: services.api)
                        Task { await securityPrompt.later(snooze: { try await service.snooze() }) }
                    })
                }
                if historyRequests.showsHistoryBanner, !showingShelved, !showingRequests {
                    historyBanner
                }
                if historyRequests.showsPasskeyBanner, !showingShelved, !showingRequests {
                    passkeyBanner
                }
                if offersE2EEUnlock, !showingShelved, !showingRequests {
                    e2eeUnlockBanner
                }
                if let focus = model.focus, !showingShelved, !showingRequests {
                    focusBanner(focus)
                }
                // Le champ ne s'affiche qu'à la demande (loupe de l'en-tête, ⌘F) ou avec une recherche
                // en cours ; les Archivées le gardent sous leur titre.
                if !showingRequests, showingShelved || showsSearch || !query.isEmpty {
                    HStack(spacing: SQSpace.sm) {
                        // Aux tailles d'accessibilité, l'intitulé long ne tient pas sur une ligne.
                        SQSearchField(
                            text: $query,
                            placeholder: dynamicTypeSize.isAccessibilitySize ? "Rechercher" : "Rechercher une conversation",
                            focusRequest: searchFocusRequest
                        )
                            .accessibilityIdentifier("messages.search")
                        if !showingShelved {
                            Button {
                                query = ""
                                showsSearch = false
                            } label: {
                                Text("Annuler")
                                    .font(SQType.callout(.semibold))
                                    .foregroundStyle(SQColor.label)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("messages.search.cancel")
                        }
                    }
                }
                if !showingShelved, !showingRequests {
                    inboxLinksLine
                }
            }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: SQSpace.sm, leading: SQSpace.xl, bottom: SQSpace.sm, trailing: SQSpace.xl))

            if showingRequests {
                requestsContent
            }
            if (!model.hasLoadedInbox || model.isLoading) && model.conversations.isEmpty && !showingRequests {
                ConversationListSkeleton()
                    .sqShimmer()
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(cardRowInsets)
            }
            let visible = visibleConversations
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, conversation in
                Button {
                    routedConversationId = conversation.id
                } label: {
                    conversationRow(conversation, isFirst: index == 0)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(usesSplitLayout && routedConversationId == conversation.id ? .isSelected : [])
                // Une seule carte pour toute la liste : chaque rangée en porte un
                // morceau, arrondi en haut pour la première, en bas pour la dernière.
                // À côté de la conversation (iPad), la rangée ouverte est teintée.
                // Liste nue, posée sur le fond (16/12) : plus de carte. À côté de la conversation
                // (iPad), la rangée ouverte reste teintée.
                .listRowBackground(
                    RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
                        .fill(usesSplitLayout && routedConversationId == conversation.id ? SQColor.accentSoft : Color.clear)
                        .padding(.horizontal, SQSpace.xl - SQSpace.lg)
                )
                .listRowSeparator(.hidden)
                // L'avatar s'aligne sur le titre de la page : la rangée a sa propre marge.
                .listRowInsets(EdgeInsets(top: 0, leading: SQSpace.xl - SQSpace.lg, bottom: 0,
                                          trailing: SQSpace.xl - SQSpace.lg))
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    if isUnread(conversation) {
                        Button { setRead(true, conversation) } label: {
                            Label("Lu", systemImage: "checkmark.message")
                        }
                        .tint(SQColor.brandRed)
                    } else if conversation.canMarkUnread(currentUserId: currentUserId) {
                        Button { setRead(false, conversation) } label: {
                            Label("Non lu", systemImage: "message.badge")
                        }
                        .tint(SQColor.brandRed)
                    }
                    pinButton(conversation)
                        .tint(SQColor.info)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    // « Quitter » n'existe que pour un groupe (09/11) : en tête-à-tête, il
                    // signait un départ du chiffrement alors que la conversation revenait
                    // dans la liste au message suivant, illisible. « Archiver » suffit.
                    if conversation.isGroup {
                        Button(role: .destructive) {
                            pendingLeave = conversation
                        } label: {
                            Label("Quitter", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                    shelveButton(conversation)
                        .tint(SQColor.info)
                }
                // Mêmes actions à l'appui long, et au clic secondaire sur iPad.
                .contextMenu {
                    pinButton(conversation)
                    muteButtons(conversation)
                    shelveButton(conversation)
                    folderMenu(conversation)
                    if isUnread(conversation) {
                        Button { setRead(true, conversation) } label: {
                            Label("Marquer comme lu", systemImage: "checkmark.message")
                        }
                    } else if conversation.canMarkUnread(currentUserId: currentUserId) {
                        Button { setRead(false, conversation) } label: {
                            Label("Marquer comme non lu", systemImage: "message.badge")
                        }
                    }
                    if conversation.isGroup {
                        Button(role: .destructive) {
                            pendingLeave = conversation
                        } label: {
                            Label("Quitter", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                }
            }
            if !messageHits.isEmpty {
                messageResultsSection
            }
            if model.hasMoreConversations && !showingShelved && !showingRequests {
                // Page suivante au défilement ; la tâche repart à chaque page reçue,
                // de sorte qu'un filtre encore vide continue de chercher (B01).
                if model.loadMoreFailed {
                    // La tâche ci-dessous ne repart pas toute seule (le nombre de
                    // conversations ne change pas) : le bouton relance la page.
                    VStack(spacing: SQSpace.xs) {
                        Text("Impossible de charger la suite")
                            .font(SQType.callout)
                            .foregroundStyle(SQColor.labelSecondary)
                            .sqAnnounce("Impossible de charger la suite")
                        Button {
                            Task { await model.loadMore() }
                        } label: {
                            Text("Réessayer")
                                .font(SQType.callout(.semibold))
                                .foregroundStyle(SQColor.accentInk)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(SQPressButtonStyle())
                        .accessibilityIdentifier("messages.loadMore.retry")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, SQSpace.md)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .padding(.vertical, SQSpace.md)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Chargement d’autres conversations")
                    .accessibilityIdentifier("messages.loadingMore")
                    .task(id: model.conversations.count) { await model.loadMore() }
                }
            }
            if showingShelved && model.shelvedConversations.isEmpty && !model.isLoadingShelved {
                EmptyStateView(
                    title: "Aucune conversation archivée",
                    message: "Une conversation archivée revient dans ta liste au prochain message, sauf si elle est en sourdine.",
                    systemImage: "archivebox"
                )
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .accessibilityIdentifier("messages.shelved.empty")
            } else if !listSource.isEmpty && visible.isEmpty && (showingShelved || !model.hasMoreConversations) {
                Text("Aucune conversation ne correspond.")
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, SQSpace.xl)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("messages.noMatch")
            }
            if !showingShelved && !showingRequests && model.hasLoadedInbox && !model.isLoading && model.conversations.isEmpty && model.errorMessage == nil {
                EmptyStateView(
                    title: "Aucune conversation",
                    message: "Démarre une discussion avec un membre de la communauté.",
                    systemImage: "bubble.left.and.bubble.right"
                )
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            if let error = model.errorMessage {
                // Pattern maison (titre + message + « Réessayer ») au lieu d'une ligne
                // rouge brute peu visible et sans action de relance (INT-09).
                ErrorStateView(title: "Messagerie indisponible", message: error) {
                    Task { await model.load() }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(cardRowInsets)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .sqDockAutoMinimize()
        .sqReadableWidth()
        // Comme la conversation : balayage retour rétabli malgré la barre
        // masquée (SOC-30).
        .toolbar(.hidden, for: .navigationBar)
        .sqKeepsSwipeBack()
        .signalQuestBackground()
        // Pendant une recherche, la pilule se retire : elle flottait sur les résultats, au-dessus du clavier.
        .sqTabAction("Nouveau message", systemImage: "square.and.pencil", identifier: "messages.new",
                     tab: .messages, isShown: !showingShelved && !showingRequests && !showsSearch && !(usesSplitLayout && routedConversationId != nil)) {
            showNewConversation = true
        }
        // Deux colonnes sur iPad : la colonne de gauche ne peut rien pousser, ces pages s'ouvrent en feuille.
        .sqPushes(usesSplitLayout || leavesStack ? [] : listPages + [conversationPush])
        .sqPushesInSheet(usesSplitLayout ? listPages : [], in: .messages)
        // Une demande d'ami ouvre Amis, ici depuis que Messages est un onglet.
        .onAppear { openFriendRequestsIfAsked() }
        .onChangeCompat(of: router.openFriendRequests) { _, _ in openFriendRequestsIfAsked() }
        .onChangeCompat(of: router.openMessagesInbox) { _, asked in
            if asked { router.openMessagesInbox = false }
        }
        .task {
            await reloadDrafts()
            if model.conversations.isEmpty { await model.load() }
            await model.loadOrganization()
            await refreshE2EEUnlockOffer()
            openNewConversationIfRequested()
            openRequestsIfRequested()
            await model.decryptPreviews(e2ee: e2ee, v2: services.e2eeV2Messaging)
            await openScheduledMessageIfAsked()
            await openRoutedConversationIfNeeded()
        }
        .onChangeCompat(of: router.pendingScheduledMessageId) { _, _ in
            Task { await openScheduledMessageIfAsked() }
        }
        // Message v2 reçu app ouverte : la liste (non-lus, ordre) se met à jour.
        .onReceive(NotificationCenter.default.publisher(for: PushNotificationService.e2eeV2EnvelopeReceived)) { _ in
            Task {
                await model.load()
                await model.decryptPreviews(e2ee: e2ee, v2: services.e2eeV2Messaging)
            }
        }
        // Message v1 reçu au premier plan : liste et badge se mettent à jour.
        .onReceive(NotificationCenter.default.publisher(for: PushNotificationService.inboxMessageReceived)) { _ in
            Task {
                let ticket = services.inboxRefreshTicket()
                await model.load(firstPageOnly: true)
                await model.decryptPreviews(e2ee: e2ee, v2: services.e2eeV2Messaging)
                await services.applyLoadedInbox(model.conversations, isComplete: !model.hasMoreConversations, serverUnread: model.serverUnreadCount, ticket: ticket)
            }
        }
        // Pas de flux au niveau de la boîte : la liste se relit toutes les ~15 s
        // tant qu'elle est à l'écran (la tâche s'annule quand elle disparaît), app
        // active et sans conversation ouverte par-dessus.
        .task(id: listIsPolling) {
            guard listIsPolling else { return }
            await evaluateSecurityPrompt()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled else { break }
                model.endFocusIfOver()
                let ticket = services.inboxRefreshTicket()
                await model.load(firstPageOnly: true)
                if showingRequests { await model.loadRequests() }
                await model.decryptPreviews(e2ee: e2ee, v2: services.e2eeV2Messaging)
                await services.applyLoadedInbox(model.conversations, isComplete: !model.hasMoreConversations, serverUnread: model.serverUnreadCount, ticket: ticket)
            }
        }
        // Au retour d'une conversation : la liste restait figée jusqu'au
        // tirer-pour-rafraîchir (SOC-23). Le premier affichage passe par `.task`.
        .onAppear {
            guard !model.conversations.isEmpty else { return }
            Task {
                let ticket = services.inboxRefreshTicket()
                await model.load()
                await model.loadOrganization()
                if showingRequests { await model.loadRequests() }
                await model.decryptPreviews(e2ee: e2ee, v2: services.e2eeV2Messaging)
                await services.applyLoadedInbox(model.conversations, isComplete: !model.hasMoreConversations, serverUnread: model.serverUnreadCount, ticket: ticket)
            }
        }
        .sqRefreshable {
            await model.load()
            await model.loadOrganization()
            if showingShelved { await model.loadShelved() }
            if showingRequests { await model.loadRequests() }
            await model.decryptPreviews(e2ee: e2ee, v2: services.e2eeV2Messaging)
        }
        .onReceive(NotificationCenter.default.publisher(for: MessageDraftStore.didChange)) { _ in
            Task { await reloadDrafts() }
        }
        .sqConfirmation(
            "Quitter cette conversation ?",
            isPresented: Binding(get: { pendingLeave != nil }, set: { if !$0 { pendingLeave = nil } }),
            presenting: pendingLeave
        ) { conversation in
            SQAction("Quitter", role: .destructive) {
                pendingLeave = nil
                if conversation.isGroup,
                   case .mustName(let candidates) = services.e2eeV2Messaging.successorNeed(conversationId: conversation.id) {
                    let request = SuccessorRequest(conversation: conversation, candidates: candidates)
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        successorRequest = request
                    }
                } else {
                    Task { await model.leave(conversation, v2: services.e2eeV2Messaging); await services.refreshInboxBadge(force: true) }
                }
            }
        } message: { _ in
            Text("Elle disparaîtra de ta liste et tu ne recevras plus ses messages.")
        }
        // Résultat d'un geste lancé depuis le bandeau passkey ; l'écran « Retrouver mes
        // messages » montre le sien lui-même.
        .alert(
            Text(historyRequests.passkeyMessage?.text ?? ""),
            isPresented: Binding(
                get: { historyRequests.passkeyMessage != nil && !historyRequests.presentsRequester },
                set: { if !$0 { historyRequests.passkeyMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { historyRequests.passkeyMessage = nil }
        }
        // Après la boîte de dialogue, jamais depuis elle : iOS 16 refuse une
        // feuille présentée pendant qu'elle se ferme.
        .sqPresent(item: $successorRequest) { request in
            SuccessorPickerSheet(
                candidates: request.candidates.compactMap { id in request.conversation.participants.first { $0.userId == id } }
            ) { successor in
                successorRequest = nil
                Task {
                    await model.leave(request.conversation, v2: services.e2eeV2Messaging, naming: successor)
                    await services.refreshInboxBadge(force: true)
                }
            }
        }
        .onChangeCompat(of: routedConversationId) { _, id in
            if id == nil { routedFocusMessageId = nil }
        }
        .onChangeCompat(of: query) { _, _ in scheduleMessageSearch() }
        // ⌘F : le curseur va dans la recherche de la liste.
        .background {
            Button("") { openSearch() }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onChangeCompat(of: router.openConversationId) { _, _ in
            Task { await openRoutedConversationIfNeeded() }
        }
        .onChangeCompat(of: model.actionError) { _, message in
            guard let message else { return }
            inAppNotifications.showError(message)
            model.actionError = nil
        }
        .onChangeCompat(of: router.openNewConversation) { _, requested in
            if requested { openNewConversationIfRequested() }
        }
        .onChangeCompat(of: router.openMessageRequests) { _, requested in
            if requested { openRequestsIfRequested() }
        }
        // Les appels se décrochent souvent écran verrouillé, où iOS ne peut pas
        // demander l'accès au micro : une carte explique pourquoi avant de le demander.
        // Plus de carte « Répondre aux appels écran verrouillé » (choix d'Alexandre,
        // 09/11) : la demande système directement, une fois, à l'ouverture.
        .task { await CallManager.requestMicrophoneAccessIfUndetermined() }
        .sqPresent(isPresented: $showNewConversation) {
            NewConversationSheet(
                service: service,
                onCreated: { await model.refreshAfterCreate() },
                existingDirect: { peerId in
                    model.conversations.first { conversation in
                        !conversation.isGroup && (conversation.directPeerUserId == peerId
                            || conversation.participants.contains { $0.userId == peerId })
                    }?.id
                },
                onOpenExisting: { id in
                    Task {
                        if model.openableConversation(id: id) == nil { await model.load() }
                        await model.ensureLoaded(id: id)
                        routedConversationId = id
                    }
                }
            )
        }
        .sqPresent(item: $folderSheet) { request in
            ConversationFoldersSheet(model: model, fileConversationId: request.fileConversationId)
        }
        .sqPresent(isPresented: $showFocusSheet) {
            FocusSheet(model: model, currentUserId: currentUserId) {
                filter = .focus
                folderFilterId = nil
            }
        }
        .onChangeCompat(of: model.folders) { _, folders in
            if let id = folderFilterId, !folders.contains(where: { $0.id == id }) { folderFilterId = nil }
        }
        .onChangeCompat(of: model.focus == nil) { _, ended in
            if ended, filter == .focus { filter = .all }
        }
        .sqPresent(isPresented: $showE2EEUnlock, onDismiss: {
            openNewConversationIfRequested()
            Task { await refreshE2EEUnlockOffer() }
        }) {
            if let e2ee = e2ee, case .authenticated(let user) = session.state {
                E2EEUnlockSheet(userId: user.id, service: e2ee) {
                    Task {
                        await model.load()
                        await model.decryptPreviews(e2ee: e2ee, v2: services.e2eeV2Messaging)
                    }
                }
            }
        }
    }

    /// Une conversation v1 encore verrouillée : un bandeau le dit en tête de
    /// liste, sans ouvrir la feuille d'office (audit final, choix du 04/11).
    /// Après le déverrouillage, toutes les conversations v1 partagent la clé.
    private func refreshE2EEUnlockOffer() async {
        guard let e2ee else { offersE2EEUnlock = false; return }
        // Le mot de passe v1 n'ouvre que les conversations v1 : un compte qui
        // n'a que des conversations v2 n'a rien à déverrouiller.
        // Une conversation que le serveur sert en v2 n'est jamais v1, même sans
        // état local (appareil neuf) : le mot de passe v1 ne l'ouvrirait pas.
        guard model.conversations.contains(where: {
            $0.e2eeEnabled == true && $0.e2eeProtocolVersion != 2 && !EncryptedConversationSurfaces.isV2($0)
        }) else { offersE2EEUnlock = false; return }
        guard !(await e2ee.isUnlocked()) else { offersE2EEUnlock = false; return }
        // Un compte sans clé v1 n'a rien à ouvrir : aucune clé ne se crée plus.
        // Un échec de lecture garde le bandeau, comme avant.
        offersE2EEUnlock = (try? await e2ee.bootstrap()).map { $0.hasKey && $0.key != nil } ?? true
    }

    /// Carte « Protège ton compte » (contrat 2FA r3.4, §6) : évaluée à chaque retour de la liste au
    /// premier plan, comme sur Android ; un moment armé ne la montre jamais d'ailleurs.
    private func evaluateSecurityPrompt() async {
        guard let userId = currentUserId else { return }
        let service = SecurityPromptService(api: services.api)
        await securityPrompt.evaluate(userID: userId, readPrompt: { try await session.readSecurityPrompt() },
                                      snooze: { try await service.snooze() })
    }

    private var securityBannerLayout: AnyLayout {
        dynamicTypeSize >= .xxxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.sm))
            : AnyLayout(HStackLayout(spacing: SQSpace.sm))
    }

    /// Historique chiffré absent de cet appareil (E2EE-AUTO §5.3) : un bandeau
    /// discret plutôt qu'un écran qui s'impose. Les nouveaux messages arrivent déjà.
    private var historyBanner: some View {
        HStack(spacing: 0) {
            Button {
                Haptics.light()
                historyRequests.openRequester()
            } label: {
                securityBannerLayout {
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(SQColor.accentInk)
                            .accessibilityHidden(true)
                    }
                    Text("Anciens messages à déverrouiller")
                        .font(SQType.subhead(.semibold))
                        .foregroundStyle(SQColor.label)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Déverrouiller")
                        .font(SQType.subhead(.semibold))
                        .foregroundStyle(SQColor.accentInk)
                }
                .padding(.leading, SQSpace.md)
                .frame(minHeight: 44)
                .padding(.vertical, SQSpace.xs)
                .contentShape(Rectangle())
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityHint(Text("Ouvre ton historique sur cet appareil, avec ta passkey ou un autre de tes appareils"))
            .accessibilityIdentifier("messages.history.banner")
            Button {
                Haptics.light()
                historyRequests.snoozeBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Plus tard"))
            .accessibilityHint(Text("Masque ce rappel pendant une semaine"))
            .accessibilityIdentifier("messages.history.later")
        }
        .background(SQColor.accentSoft, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
    }

    /// Invitation passkey (E2EE-AUTO §5.5) : « Retrouver mes messages partout » une fois, ou
    /// « Mettre à jour ma passkey » après une rotation de la clé d'historique. Un appui ouvre
    /// la feuille système ; rien de technique n'est montré.
    private var passkeyBanner: some View {
        let updating = historyRequests.passkeyInvitation != .create
        return HStack(spacing: 0) {
            Button {
                Haptics.light()
                Task { await historyRequests.acceptPasskeyInvitation() }
            } label: {
                securityBannerLayout {
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "person.badge.key")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(SQColor.accentInk)
                            .accessibilityHidden(true)
                    }
                    Group {
                        if updating { Text("Mettre à jour ma passkey") } else { Text("Retrouver mes messages partout") }
                    }
                        .font(SQType.subhead(.semibold))
                        .foregroundStyle(SQColor.label)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if historyRequests.passkeyActing {
                        ProgressView()
                    } else {
                        Group {
                            if updating { Text("Mettre à jour") } else { Text("Activer") }
                        }
                            .font(SQType.subhead(.semibold))
                            .foregroundStyle(SQColor.accentInk)
                    }
                }
                .padding(.leading, SQSpace.md)
                .frame(minHeight: 44)
                .padding(.vertical, SQSpace.xs)
                .contentShape(Rectangle())
            }
            .buttonStyle(SQPressButtonStyle())
            .disabled(historyRequests.passkeyActing)
            .accessibilityHint(updating
                ? Text("Ta clé d’historique a changé : ta passkey ouvrira aussi tes nouveaux messages")
                : Text("Crée une passkey qui ouvre tes anciens messages sur tes autres appareils"))
            .accessibilityIdentifier("messages.passkey.banner")
            Button {
                Haptics.light()
                historyRequests.postponePasskeyInvitation()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(historyRequests.passkeyActing)
            .accessibilityLabel(Text("Plus tard"))
            .accessibilityIdentifier("messages.passkey.later")
        }
        .background(SQColor.accentSoft, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
    }

    /// Bandeau des anciennes conversations chiffrées : la feuille s'ouvre au toucher.
    private var e2eeUnlockBanner: some View {
        Button {
            Haptics.light()
            showE2EEUnlock = true
        } label: {
            securityBannerLayout {
                if !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SQColor.accentInk)
                        .accessibilityHidden(true)
                    Text("Tes anciens messages chiffrés sont verrouillés")
                        .font(SQType.subhead(.semibold))
                        .foregroundStyle(SQColor.label)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Déverrouiller")
                        .font(SQType.subhead(.semibold))
                        .foregroundStyle(SQColor.accentInk)
                } else {
                    Text("Déverrouiller l’historique")
                        .font(SQType.subhead(.semibold))
                        .foregroundStyle(SQColor.accentInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Tes anciens messages chiffrés sont verrouillés")
                }
            }
            .padding(.horizontal, SQSpace.md)
            .frame(minHeight: 44)
            .padding(.vertical, SQSpace.xs)
            .background(SQColor.accentSoft, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityHint(Text("Ouvre le déverrouillage de tes conversations chiffrées avec l’ancien mot de passe"))
        .accessibilityIdentifier("messages.e2eeUnlock.banner")
    }

    /// Opens the conversation requested by a notification tap (via AppRouter),
    /// loading the list first if needed. Falls back to just landing on the
    /// Messages tab when the conversation isn't in the current list.
    private func openRoutedConversationIfNeeded() async {
        guard let id = router.openConversationId else { return }
        router.openConversationId = nil
        let focusId = router.openMessageId
        router.openMessageId = nil
        // Recharger si la liste est vide OU si le fil ciblé n'y est pas encore : le
        // cas fréquent d'une notification pour un NOUVEAU fil (premier message d'un
        // nouveau contact) échouait sinon en silence (UXP-10).
        if model.conversations.isEmpty || model.openableConversation(id: id) == nil {
            await model.load()
        }
        await model.ensureLoaded(id: id)
        // Une conversation archivée ou en demande s'ouvre aussi (listes déjà chargées).
        if model.openableConversation(id: id) != nil {
            routedFocusMessageId = focusId
            routedConversationId = id
        } else if router.pendingCall?.conversationId == id {
            // Conversation introuvable : le rappel demandé ne part jamais plus tard.
            router.pendingCall = nil
        } else if router.openScheduledMessagesIn == id {
            router.openScheduledMessagesIn = nil
        }
    }

    /// Alerte d'un message programmé qui n'est pas parti : sa conversation, puis sa page. Retiré entre-temps
    /// ou sans réseau, la liste des conversations reste à l'écran.
    private func openScheduledMessageIfAsked() async {
        guard let id = router.pendingScheduledMessageId else { return }
        router.pendingScheduledMessageId = nil
        guard let conversationId = try? await service.scheduledMessageConversationId(scheduledId: id) else { return }
        router.openScheduledMessagesIn = conversationId
        router.route(toConversation: conversationId)
    }

    private func openFriendRequestsIfAsked() {
        guard router.openFriendRequests else { return }
        router.openFriendRequests = false
        showFriends = true
    }

    /// ⌘N sur iPad : la messagerie s'ouvre sur une nouvelle conversation, une
    /// fois l'éventuel déverrouillage du chiffrement passé.
    private func openNewConversationIfRequested() {
        guard router.openNewConversation, !showE2EEUnlock else { return }
        router.openNewConversation = false
        showNewConversation = true
    }

    /// En-tête commun de l'onglet Messages (refonte de la navigation du 16/12) : avatar, titre,
    /// loupe (la recherche de la liste) et cloche, puis Amis et Appels. Les demandes et les
    /// archivées gardent leur retour et leur titre.
    private var header: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            if showingShelved || showingRequests {
                HStack(spacing: SQSpace.sm) {
                    SQIconButton("chevron.left", label: "Retour", identifier: "messages.back") {
                        if showingShelved { showingShelved = false } else { showingRequests = false }
                    }
                    Spacer(minLength: SQSpace.sm)
                }
                headerTitle
            } else {
                // Page allégée (choix d'Alexandre du 16/12) : le filtre sous le titre, comme « Débit ⌄ »
                // et « Fil ⌄ » ; la recherche derrière la loupe ; Amis et Appels dans la feuille.
                SQTabHeader(
                    title: "Messages",
                    titleIdentifier: "messages.title",
                    searchLabel: "Rechercher une conversation",
                    searchIdentifier: "messages.search.open",
                    onSearch: { openSearch() },
                    onNotifications: { showNotifications = true },
                    mode: AnyView(listModeButton)
                )
                // Les rangées de Messages ont 20 pt de marge, les autres pages 16 : l'en-tête commun se
                // recale sur les autres, pour que l'avatar et le titre ne bougent pas d'un onglet à
                // l'autre (retour d'Alexandre du 17/12).
                .padding(.horizontal, SQSpace.lg - SQSpace.xl)
                if usesSplitLayout && routedConversationId != nil && !showsSearch {
                    Button { showNewConversation = true } label: {
                        // Aux tailles d'accessibilité, l'icône seule : le libellé passait sur deux lignes.
                        Group {
                            if dynamicTypeSize.isAccessibilitySize {
                                Image(systemName: "square.and.pencil")
                            } else {
                                Label("Nouveau message", systemImage: "square.and.pencil")
                            }
                        }
                        .font(SQType.callout(.semibold))
                        .foregroundStyle(SQColor.accentInk)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Nouveau message"))
                    .accessibilityIdentifier("messages.new")
                }
            }
        }
    }

    /// Ouvre le champ de recherche et y pose le curseur, une fois le champ affiché.
    private func openSearch() {
        showsSearch = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 80_000_000)
            searchFocusRequest += 1
        }
    }

    /// « Toutes ⌄ » sous le titre : le filtre ou le dossier affiché ; il ouvre la feuille de la liste.
    private var listModeButton: some View {
        Button {
            Haptics.selection()
            showListChoices = true
        } label: {
            SQTabModeLabel(text: listModeTitle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Conversations"))
        .accessibilityValue(Text(verbatim: listModeTitle))
        .accessibilityIdentifier("messages.mode")
        .sqPresent(isPresented: $showListChoices, onDismiss: openPendingListChoice) { listChoicesSheet }
    }

    private var listModeTitle: String {
        if let id = folderFilterId, let folder = model.folders.first(where: { $0.id == id }) { return folder.name }
        return filter.label
    }

    /// Les filtres et les dossiers, coche sur celui affiché ; puis Amis et Appels, et de quoi
    /// organiser la liste. À la hauteur de son contenu.
    private var listChoicesSheet: some View {
        SQFittedSheet("Conversations", closeIdentifier: "messages.choices.close") {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                SQSheetCard {
                    ForEach(Array(listChips.enumerated()), id: \.element) { index, chip in
                        SQSheetChoiceRow(title: chipTitle(chip), systemImage: chipSymbol(chip),
                                         isSelected: isSelected(chip), identifier: chipIdentifier(chip),
                                         showsSeparator: index > 0) {
                            select(chip)
                            showListChoices = false
                        }
                    }
                }
                Text("Aller à")
                    .font(SQType.subhead(.semibold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .padding(.leading, SQSpace.cardPadding)
                    .padding(.top, SQSpace.xs)
                    .accessibilityAddTraits(.isHeader)
                SQSheetCard {
                    SQSheetLinkRow(title: "Amis", systemImage: "person.2", identifier: "messages.friends",
                                   showsSeparator: false) { chooseFromList(.friends) }
                    SQSheetLinkRow(title: "Appels", systemImage: "phone", identifier: "messages.calls") {
                        chooseFromList(.calls)
                    }
                }
                SQSheetCard {
                    SQSheetLinkRow(title: "Gérer les dossiers", systemImage: "folder",
                                   identifier: "messages.folders.manage", showsSeparator: false) {
                        chooseFromList(.folders)
                    }
                    SQSheetLinkRow(title: model.focus != nil ? "Modifier le mode focus" : "Mode focus",
                                   systemImage: "scope", identifier: "messages.focus.open") {
                        chooseFromList(.focus)
                    }
                }
            }
        }
    }

    private func chooseFromList(_ choice: ListChoice) {
        pendingListChoice = choice
        showListChoices = false
    }

    /// Un écran ne s'ouvre qu'une fois la feuille partie : présentés ensemble, l'un des deux
    /// serait refusé.
    private func openPendingListChoice() {
        guard let choice = pendingListChoice else { return }
        pendingListChoice = nil
        switch choice {
        case .friends: showFriends = true
        case .calls: showCalls = true
        case .folders: folderSheet = FolderSheetRequest()
        case .focus: showFocusSheet = true
        }
    }

    private var headerTitle: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Text(showingRequests ? "Demandes de message" : (showingShelved ? "Archivées" : "Messages"))
                .font(SQFont.display(30, .bold, relativeTo: .largeTitle))
                .foregroundStyle(SQColor.label)
                .sqHeader()
            let unread = model.conversations.filter(isUnread).count
            if showingRequests {
                Text("Ces personnes ne sont pas dans tes amis. Tant que tu n’acceptes pas, elles ne savent pas que tu as lu leur message.")
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("messages.requests.note")
            } else if showingShelved {
                Text("Une conversation archivée revient dans ta liste au prochain message, sauf si elle est en sourdine.")
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("messages.shelved.note")
            } else if unread > 0 {
                Text("\(unread) conversations non lues")
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .accessibilityIdentifier("messages.unreadCount")
            }
        }
    }

    /// Un choix de la feuille de la liste : un filtre ou un dossier.
    private enum ListChip: Hashable {
        case filter(InboxFilter)
        case folder(String)
    }

    private var listChips: [ListChip] {
        var chips: [ListChip] = []
        if model.focus != nil { chips.append(.filter(.focus)) }
        chips += [.filter(.all), .filter(.unread), .filter(.groups)]
        chips += model.folders.map { ListChip.folder($0.id) }
        return chips
    }

    private func isSelected(_ chip: ListChip) -> Bool {
        switch chip {
        case .filter(let option): return folderFilterId == nil && filter == option
        case .folder(let id): return folderFilterId == id
        }
    }

    private func select(_ chip: ListChip) {
        Haptics.selection()
        switch chip {
        case .filter(let option):
            folderFilterId = nil
            filter = option
        case .folder(let id):
            filter = .all
            folderFilterId = id
        }
    }

    private func chipTitle(_ chip: ListChip) -> Text {
        switch chip {
        case .filter(.unread):
            // Le nombre de non lues suit le filtre, comme l'ancienne puce.
            let count = model.conversations.filter(isUnread).count
            return count > 0 ? Text("Non lues") + Text(verbatim: " · \(count)") : Text("Non lues")
        case .filter(let option): return Text(option.title)
        case .folder(let id): return Text(verbatim: model.folders.first { $0.id == id }?.name ?? "")
        }
    }

    private func chipSymbol(_ chip: ListChip) -> String {
        switch chip {
        case .filter(let option): return option.systemImage
        case .folder: return "folder"
        }
    }

    private func chipIdentifier(_ chip: ListChip) -> String {
        switch chip {
        case .filter(let option): return "messages.filter.\(option.rawValue)"
        case .folder(let id): return "messages.folder.\(id)"
        }
    }

    /// Mode focus en cours : rappel discret au-dessus des filtres, avec de quoi le terminer.
    private func focusBanner(_ focus: MessageFocusSession) -> some View {
        HStack(spacing: SQSpace.sm) {
            Image(systemName: "scope")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(SQColor.ink2)
                .accessibilityHidden(true)
            Group {
                if let endsAt = focus.endsAt {
                    Text("Mode focus · jusqu’à \(endsAt.sqFormatted(date: .none))")
                } else {
                    Text("Mode focus")
                }
            }
            .font(SQType.subhead(.semibold))
            .foregroundStyle(SQColor.label)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                Task { await endFocus() }
            } label: {
                Text("Terminer")
                    .font(SQType.subhead(.semibold))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("messages.focus.end")
        }
        .padding(.leading, SQSpace.md)
        .padding(.trailing, SQSpace.sm)
        .background(SQColor.chip, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("messages.focus.banner")
    }

    /// Demandes et Archivées sur une seule ligne discrète, au-dessus des conversations (16/12) ;
    /// rien quand il n'y a ni l'une ni l'autre.
    @ViewBuilder
    private var inboxLinksLine: some View {
        let requests = model.requestsSummary.flatMap { $0.count > 0 ? $0 : nil }
        let shelved = model.shelvedSummary.flatMap { $0.count > 0 ? $0 : nil }
        if requests != nil || shelved != nil {
            // Très grand texte : l'une sous l'autre, chacune garde sa ligne.
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(spacing: SQSpace.lg))
            layout {
                if let requests { requestsRow(requests) }
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                if let shelved { shelvedRow(shelved) }
            }
        }
    }

    /// « Archivées » : le nombre, et un point quand certaines ne sont pas lues.
    private func shelvedRow(_ summary: ShelvedSummary) -> some View {
        Button {
            Haptics.selection()
            showingShelved = true
            filter = .all
            folderFilterId = nil
            query = ""
            Task { await model.loadShelved() }
        } label: {
            HStack(spacing: SQSpace.xs2) {
                Image(systemName: "archivebox")
                    .font(.system(size: 14, weight: .medium))
                    .accessibilityHidden(true)
                Text("\(summary.count) archivées")
                    .font(SQType.callout(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                // Des archivées non lues : un point carmin, sans pastille.
                if summary.unreadCount > 0 {
                    Circle()
                        .fill(SQColor.brandRed)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(SQColor.labelSecondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle(scale: 0.99))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shelvedRowLabel(summary))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("messages.shelved.row")
    }

    private func shelvedRowLabel(_ summary: ShelvedSummary) -> String {
        if summary.unreadCount > 0 {
            return String(localized: "Archivées : \(summary.count), non lues : \(summary.unreadCount)")
        }
        return String(localized: "Archivées : \(summary.count)")
    }

    // MARK: - Demandes de message (DM-REQ-1)

    /// « Demandes » : le nombre, à l'encre, pas au carmin : une demande n'est pas une alerte.
    private func requestsRow(_ summary: MessageRequestsSummary) -> some View {
        Button {
            Haptics.selection()
            showingRequests = true
            filter = .all
            folderFilterId = nil
            query = ""
            Task { await model.loadRequests() }
        } label: {
            HStack(spacing: SQSpace.xs2) {
                Image(systemName: "tray")
                    .font(.system(size: 14, weight: .medium))
                    .accessibilityHidden(true)
                Text("\(summary.count) demandes")
                    .font(SQType.callout(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(SQColor.label)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle(scale: 0.99))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Demandes de message") + ", " + String(localized: "\(summary.count) personnes veulent t’écrire"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("messages.requests.row")
    }

    /// Les demandes, sous l'en-tête de leur écran.
    @ViewBuilder
    private var requestsContent: some View {
        let requests = model.requestConversations
        ForEach(Array(requests.enumerated()), id: \.element.id) { index, conversation in
            Button {
                routedConversationId = conversation.id
            } label: {
                requestRow(conversation)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(usesSplitLayout && routedConversationId == conversation.id ? .isSelected : [])
            .listRowBackground(
                MessagesCardSegment(top: index == 0, bottom: index == requests.count - 1)
                    .fill(usesSplitLayout && routedConversationId == conversation.id ? SQColor.accentSoft : SQColor.surface)
                    .overlay {
                        MessagesCardSegment(top: index == 0, bottom: index == requests.count - 1)
                            .strokeBorder(SQOledPalette.cardStroke, lineWidth: 1)
                    }
                    .padding(.horizontal, SQSpace.xl)
            )
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: SQSpace.xl, bottom: 0, trailing: SQSpace.xl))
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button { Task { await model.decideRequest(conversation, accept: true) } } label: {
                    Label("Accepter", systemImage: "checkmark")
                }
                .tint(SQColor.info)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) { Task { await model.decideRequest(conversation, accept: false) } } label: {
                    Label("Refuser", systemImage: "xmark")
                }
            }
        }
        if requests.isEmpty && !model.isLoadingRequests {
            EmptyStateView(
                title: "Aucune demande",
                message: "Quand une personne qui n’est pas dans tes amis t’écrit pour la première fois, sa demande arrive ici.",
                systemImage: "tray"
            )
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .accessibilityIdentifier("messages.requests.empty")
        }
    }

    /// Rangée d'une demande : nom, palier, premier message et heure.
    private func requestRow(_ conversation: MessageConversation) -> some View {
        let sender = conversation.request?.sender
        let fallback = conversation.displayTitle(excluding: currentUserId)
        let name = sender?.displayName ?? (fallback.isEmpty ? MemberIdentity.someone : fallback)
        let preview = lastMessagePreview(conversation)
        let date = conversation.lastMessageAt ?? conversation.request?.createdAt
        let tier = sender?.tier
        let avatarUrl = sender?.avatarUrl ?? conversation.participants.first { $0.userId != currentUserId }?.user.avatarUrl
        return HStack(spacing: SQSpace.md) {
            SQAvatar(url: avatarUrl, name: name, size: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: SQSpace.xs) {
                    Text(verbatim: name)
                        .font(SQType.rowTitle)
                        .foregroundStyle(SQColor.label)
                        .lineLimit(1)
                    if let tier {
                        Text(verbatim: tier.label)
                            .font(SQType.micro(.semibold))
                            .foregroundStyle(SQColor.chipInk)
                            .padding(.horizontal, SQSpace.xs2)
                            .padding(.vertical, 2)
                            .sqGlassFill(SQColor.chip, in: Capsule(), interactive: false)
                            .fixedSize()
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: SQSpace.sm)
                    if let date { rowDate(date, unread: false) }
                }
                Text(verbatim: preview)
                    .font(SQType.subhead(.regular))
                    .foregroundStyle(SQColor.labelSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, SQSpace.md)
        .padding(.horizontal, SQSpace.lg)
        .frame(minHeight: 64)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([name, tier?.label, preview].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("messages.requests.item")
    }

    /// Ouvre l'écran des demandes quand une notification `message_request` le demande.
    private func openRequestsIfRequested() {
        guard router.openMessageRequests else { return }
        router.openMessageRequests = false
        routedConversationId = nil
        showingShelved = false
        showingRequests = true
        filter = .all
        folderFilterId = nil
        query = ""
        Task {
            await model.load()
            await model.loadRequests()
        }
    }

    private func endFocus() async {
        await model.endFocus()
        if filter == .focus { filter = .all }
    }

    /// Recherche dans le texte des messages, après une courte pause de frappe. Le mot cherché part
    /// au serveur pour les conversations ordinaires ; les conversations chiffrées n'y sont pas
    /// incluses (leur texte ne se lit que sur l'appareil, et la liste n'en garde que l'aperçu).
    private func scheduleMessageSearch() {
        messageSearchTask?.cancel()
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count >= 3, !AppEnvironment.usesDemoData else {
            messageHits = []
            return
        }
        messageSearchTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            let found = (try? await service.searchMessages(query: needle, filters: .empty, take: 20)) ?? []
            guard !Task.isCancelled else { return }
            messageHits = found.filter {
                !$0.message.isEncrypted && $0.message.deletedAt == nil && $0.conversation?.id.isEmpty == false
                    && !ProtectedConversationList.contains($0.conversation?.id ?? "")
            }
        }
    }

    private var messageResultsSection: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text("Dans les messages")
                .sqKicker()
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(messageHits) { hit in
                    if hit.id != messageHits.first?.id { Divider().padding(.leading, SQSpace.md) }
                    messageHitRow(hit)
                }
            }
            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
            Text("Les conversations chiffrées ne sont pas incluses : leurs messages ne se lisent que sur ton téléphone.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(cardRowInsets)
        .accessibilityIdentifier("messages.searchResults")
    }

    private func messageHitRow(_ hit: MessageSearchResult) -> some View {
        let message = hit.message
        let title = hit.conversation?.title.flatMap { $0.isEmpty ? nil : $0 }
            ?? message.sender?.displayName ?? String(localized: "Conversation")
        return Button {
            guard let conversationId = hit.conversation?.id else { return }
            Task {
                await model.ensureLoaded(id: conversationId)
                guard model.openableConversation(id: conversationId) != nil else { return }
                routedFocusMessageId = message.id
                routedConversationId = conversationId
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(SQType.caption.weight(.bold))
                        .foregroundStyle(SQColor.label)
                        .lineLimit(1)
                    Spacer(minLength: SQSpace.sm)
                    if let date = message.createdAt {
                        Text(date.sqFormatted(date: .medium))
                            .font(SQType.micro)
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                }
                Text(message.content ?? "")
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, SQSpace.md)
            .padding(.vertical, SQSpace.sm2)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    /// La liste affichée : les conversations, ou les archivées sur leur écran.
    private var listSource: [MessageConversation] {
        // L'écran des demandes a ses propres rangées (`requestsContent`).
        showingRequests ? [] : (showingShelved ? model.shelvedConversations : model.conversations)
    }

    /// Conversations après le filtre et la recherche (titre, puis aperçu).
    private var visibleConversations: [MessageConversation] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let focusIds = Set(model.focus?.conversationIds ?? [])
        let folderIds = folderFilterId.flatMap { id in model.folders.first { $0.id == id }?.conversationIds }.map(Set.init)
        return listSource.filter { conversation in
            if let folderIds { guard folderIds.contains(conversation.id) else { return false } }
            switch filter {
            case .all: break
            case .unread: guard isUnread(conversation) else { return false }
            case .groups: guard conversation.isGroup else { return false }
            case .focus: guard focusIds.contains(conversation.id) else { return false }
            }
            guard !needle.isEmpty else { return true }
            return conversation.displayTitle(excluding: currentUserId).localizedStandardContains(needle)
                || lastMessagePreview(conversation).localizedStandardContains(needle)
        }
    }

    /// Aperçu du dernier message : déchiffré quand la clé E2EE est disponible,
    /// cadenas sinon ; mention explicite pour les pièces jointes.
    /// Les replis passent par `String(localized:)` : rendus en `Text(String)`,
    /// ils restaient en français dans l'app anglaise.
    private func lastMessagePreview(_ conversation: MessageConversation) -> String {
        // Conversation protégée : la liste ne montre rien du dernier message, comme la notification.
        if ProtectedConversationList.contains(conversation.id) {
            return String(localized: "Conversation protégée")
        }
        // Message v2 : le serveur n'en sert qu'un aperçu vide (lot A7) ; le texte
        // vient du message déchiffré ici ; « Nouveau message » seulement quand cet
        // appareil n'a pas encore l'enveloppe : il n'en connaît alors pas le type
        // (décision d'Alexandre, 08/11, commune aux trois apps).
        if conversation.e2eeV2?.lastMessage != nil {
            return model.decryptedPreviews[conversation.id].flatMap { $0.isEmpty ? nil : ShareTextV1.preview($0) ?? $0 }
                ?? String(localized: "Nouveau message")
        }
        // Le serveur dit que tous les messages éphémères ont expiré : ce n'est ni « aucun message » ni un message à venir.
        if conversation.e2eeV2?.allMessagesExpired == true {
            return String(localized: "Messages expirés")
        }
        guard let last = conversation.lastMessage else {
            return String(localized: "Aucun message")
        }
        if last.deletedAt != nil { return String(localized: "Message supprimé") }
        let attachmentHint = last.attachments.isEmpty ? "" : "📎 "
        if last.isEncrypted {
            if let plain = model.decryptedPreviews[conversation.id], !plain.isEmpty {
                // Jamais l'en-tête brut d'un partage v1 (share-text §5).
                return attachmentHint + (ShareTextV1.preview(plain) ?? plain)
            }
            return attachmentHint.isEmpty ? String(localized: "Message chiffré") : String(localized: "📎 Pièce jointe")
        }
        if let content = last.content, !content.isEmpty {
            return attachmentHint + (ShareTextV1.preview(content) ?? content)
        }
        return last.attachments.isEmpty ? String(localized: "Aucun message") : String(localized: "📎 Pièce jointe")
    }

    private func reloadDrafts() async {
        drafts = await MessageDraftStore.shared.all(ownerScopeId: LocalAccountScope.currentOwnerScopeId)
    }

    /// « Brouillon · … » à la place du dernier message, comme dans les
    /// messageries courantes : on retrouve ce qu'on avait commencé.
    private func draftPreview(_ draft: String) -> some View {
        (Text("Brouillon").foregroundColor(SQColor.label)
            + Text(verbatim: " · " + draft.replacingOccurrences(of: "\n", with: " ")))
            .font(SQType.subhead(.regular))
            .foregroundStyle(SQColor.labelSecondary)
            .sqSingleLine()
            .accessibilityIdentifier("messages.row.draft")
    }

    private var currentUserId: String? {
        if case .authenticated(let user) = session.state { return user.id }
        return nil
    }

    private func rowDate(_ date: Date, unread: Bool) -> some View {
        // Date à l'encre : le non-lu se lit à la graisse et à la pastille de la rangée.
        Text(verbatim: ConversationListDate.label(for: date))
            .font(SQType.micro(unread ? .bold : .medium))
            .monospacedDigit()
            .foregroundStyle(unread ? SQColor.label : SQColor.labelSecondary)
            .fixedSize()
            .accessibilityIdentifier("messages.row.date")
    }

    /// Rangée de la carte des conversations : avatar 44 et présence, nom avec
    /// cadenas, sourdine et épingle, heure (carmin si non lu), aperçu et pastille.
    private func conversationRow(_ conversation: MessageConversation, isFirst: Bool) -> some View {
        let unread = isUnread(conversation)
        let title = conversation.displayTitle(excluding: currentUserId)
        let unreadCount = conversation.e2eeV2?.unreadCount ?? 0
        return HStack(spacing: SQSpace.md) {
            ConversationAvatar(conversation: conversation, currentUserId: currentUserId, size: 44)
                .accessibilityHidden(true)
                .overlay(alignment: .bottomTrailing) {
                    if let presence = conversation.otherPresence(excluding: currentUserId) {
                        Circle()
                            .fill(presence.dotColor)
                            .frame(width: 13, height: 13)
                            .overlay { Circle().stroke(SQColor.bg, lineWidth: 2.5) }
                            .offset(x: 2, y: 2)
                            .accessibilityLabel(presence.label)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(title.isEmpty ? String(localized: "Conversation") : title)
                        .font(unread ? SQType.body(.bold) : SQType.rowTitle)
                        .foregroundStyle(SQColor.label)
                        // Aux tailles d'accessibilité, le nom passe à la ligne autant
                        // qu'il faut : un mot plus large que la ligne n'est pas coupé.
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .layoutPriority(1)
                        .accessibilityIdentifier("messages.row.title")
                    // Badges de l'interlocuteur, comme dans le fil.
                    SQUserBadges(badges: conversation.otherParticipantBadges(excluding: currentUserId), size: 12)
                    if conversation.muted {
                        Image(systemName: "bell.slash.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(SQColor.labelSecondary)
                            .accessibilityLabel("En sourdine")
                            .accessibilityIdentifier("messages.row.muted")
                    }
                    if conversation.pinnedAt != nil {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(SQColor.labelSecondary)
                            .accessibilityLabel("Épinglée")
                            .accessibilityIdentifier("messages.row.pinned")
                    }
                    Spacer(minLength: SQSpace.xs)
                    if !dynamicTypeSize.isAccessibilitySize, let date = conversation.listDate {
                        rowDate(date, unread: unread)
                    }
                }
                HStack(spacing: SQSpace.sm) {
                    if let draft = drafts[conversation.id], !ProtectedConversationList.contains(conversation.id) {
                        draftPreview(draft)
                    } else {
                        Text(lastMessagePreview(conversation))
                            .font(unread ? SQType.subhead : SQType.subhead(.regular))
                            .foregroundStyle(unread ? SQColor.label : SQColor.labelSecondary)
                            .sqSingleLine()
                            .accessibilityIdentifier("messages.row.preview")
                    }
                    Spacer(minLength: 0)
                    if unread {
                        // Le nombre quand le serveur le sert (v2), sinon un point.
                        Group {
                            if unreadCount > 0 {
                                Text(verbatim: "\(unreadCount)")
                                    .font(SQType.micro(.heavy))
                                    .monospacedDigit()
                                    .foregroundStyle(SQColor.onAccent)
                                    .padding(.horizontal, 6)
                                    .frame(minWidth: 20, minHeight: 20)
                                    .background(SQColor.brandRed, in: Capsule())
                            } else {
                                Circle()
                                    .fill(SQColor.brandRed)
                                    .frame(width: 10, height: 10)
                            }
                        }
                        .accessibilityLabel("Non lu")
                    }
                }
                // Aux tailles d'accessibilité, l'heure laisse toute la largeur au nom.
                if dynamicTypeSize.isAccessibilitySize, let date = conversation.listDate {
                    rowDate(date, unread: unread)
                }
            }
        }
        .padding(.vertical, SQSpace.md)
        .padding(.horizontal, SQSpace.lg)
        .frame(minHeight: 68)
        .overlay(alignment: .top) {
            if !isFirst {
                Rectangle()
                    .fill(SQColor.separator)
                    .frame(height: 1)
                    .padding(.leading, SQSpace.lg + 44 + SQSpace.md)
                    // Le trait s'arrête à la marge, comme le texte de la rangée.
                    .padding(.trailing, SQSpace.lg)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func pinButton(_ conversation: MessageConversation) -> some View {
        let pinned = conversation.pinnedAt != nil
        // Limite d'épinglage atteinte (P2-46) : seul « Désépingler » reste. Une
        // conversation archivée ne s'épingle pas : archiver retire l'épingle.
        if !showingShelved && (pinned || model.canPinMore) {
            Button {
                Haptics.light()
                Task { await model.setPinned(!pinned, conversation) }
            } label: {
                Label(pinned ? "Désépingler" : "Épingler", systemImage: pinned ? "pin.slash" : "pin")
            }
        }
    }

    @ViewBuilder
    private func muteButtons(_ conversation: MessageConversation) -> some View {
        Button {
            Haptics.light()
            Task { await model.setMuted(!conversation.muted, mentionsMuted: nil, conversation) }
        } label: {
            Label(conversation.muted ? "Réactiver les notifications" : "Mettre en sourdine",
                  systemImage: conversation.muted ? "bell" : "bell.slash")
        }
        // En v2, le serveur ne voit pas les mentions : la sourdine coupe tout.
        if conversation.muted, !EncryptedConversationSurfaces.isV2(conversation) {
            Toggle(isOn: Binding(
                get: { conversation.mentionsMuted },
                set: { value in Task { await model.setMuted(true, mentionsMuted: value, conversation) } }
            )) {
                Label("Couper aussi les mentions", systemImage: "at")
            }
        }
    }

    /// « Archiver » / « Désarchiver » : seulement quand le serveur sait archiver.
    @ViewBuilder
    private func shelveButton(_ conversation: MessageConversation) -> some View {
        if model.supportsShelving {
            if showingShelved {
                Button {
                    unshelve(conversation)
                } label: {
                    Label("Désarchiver", systemImage: "tray.and.arrow.up")
                }
            } else {
                Button {
                    shelve(conversation)
                } label: {
                    Label("Archiver", systemImage: "archivebox")
                }
            }
        }
    }

    /// Archive, puis propose d'annuler : la conversation revient d'un toucher.
    private func shelve(_ conversation: MessageConversation) {
        let unread = isUnread(conversation)
        Haptics.light()
        Task {
            guard await model.setShelved(true, conversation, isUnread: unread) else { return }
            await services.refreshInboxBadge(force: true)
            inAppNotifications.showUndo(
                body: String(localized: "Conversation archivée"),
                actionLabel: String(localized: "Annuler")
            ) {
                Task {
                    await model.setShelved(false, conversation, isUnread: unread)
                    await model.load()
                    await services.refreshInboxBadge(force: true)
                }
            }
        }
    }

    private func unshelve(_ conversation: MessageConversation) {
        let unread = isUnread(conversation)
        Haptics.light()
        Task {
            guard await model.setShelved(false, conversation, isUnread: unread) else { return }
            await model.load()
            await services.refreshInboxBadge(force: true)
        }
    }

    /// « Ranger dans un dossier » : une coche par dossier, et la création d'un nouveau.
    @ViewBuilder
    private func folderMenu(_ conversation: MessageConversation) -> some View {
        Menu {
            ForEach(model.folders) { folder in
                Toggle(isOn: Binding(
                    get: { folder.conversationIds.contains(conversation.id) },
                    set: { contained in Task { await model.setConversation(conversation.id, in: folder, contained: contained) } }
                )) {
                    Text(verbatim: folder.name)
                }
                // Dans un menu système, l'interrupteur reste une coche de menu.
                .toggleStyle(.automatic)
            }
            Button {
                folderSheet = FolderSheetRequest(fileConversationId: conversation.id)
            } label: {
                Label("Nouveau dossier…", systemImage: "folder.badge.plus")
            }
        } label: {
            Label("Ranger dans un dossier", systemImage: "folder")
        }
    }

    private func setRead(_ read: Bool, _ conversation: MessageConversation) {
        Task {
            if read { await model.markRead(conversation) } else { await model.markUnread(conversation) }
            await services.refreshInboxBadge(force: true)
        }
    }

    /// Conversation non lue (MSG-UX-02) : dernier message reçu d'un autre, postérieur
    /// au marqueur de lecture courant.
    private func isUnread(_ conversation: MessageConversation) -> Bool {
        conversation.isUnread(currentUserId: currentUserId)
    }
}

// MARK: - Dossiers

/// Gestion des dossiers : création, renommage, suppression. Ouverte aussi depuis
/// « Ranger dans un dossier › Nouveau dossier… », où le dossier créé reçoit la conversation.
private struct ConversationFoldersSheet: View {
    @ObservedObject var model: MessagesViewModel
    var fileConversationId: String? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var isCreating = false
    @State private var renaming: ConversationFolder?
    @State private var renameText = ""
    @State private var pendingDelete: ConversationFolder?

    private var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous) }
    private var canCreate: Bool { !MessagesViewModel.cleanFolderName(newName).isEmpty && !isCreating }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                Text(verbatim: String(localized: "Range tes conversations et retrouve-les d’une puce."))
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)

                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    Text("Nouveau dossier")
                        .sqKicker()
                        .padding(.leading, SQSpace.xs)
                        .accessibilityAddTraits(.isHeader)
                    TextField("Nom du dossier", text: $newName)
                        .submitLabel(.done)
                        .onSubmit { Task { await create() } }
                        .sqHaloField()
                        .accessibilityIdentifier("folders.name")
                    GradientButton("Créer le dossier", systemImage: "folder.badge.plus", isBusy: isCreating) {
                        Task { await create() }
                    }
                    .disabled(!canCreate)
                    .accessibilityIdentifier("folders.create")
                }

                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    Text("Tes dossiers")
                        .sqKicker()
                        .padding(.leading, SQSpace.xs)
                        .accessibilityAddTraits(.isHeader)
                    if model.folders.isEmpty {
                        Text("Aucun dossier pour l’instant.")
                            .font(SQType.callout)
                            .foregroundStyle(SQColor.labelSecondary)
                            .padding(.horizontal, SQSpace.xs)
                            .accessibilityIdentifier("folders.empty")
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(model.folders.enumerated()), id: \.element.id) { index, folder in
                                if index > 0 { Divider().padding(.leading, SQSpace.md + 28 + SQSpace.md) }
                                folderRow(folder)
                            }
                        }
                        .sqSurface(SQColor.surface, in: cardShape)
                    }
                }
            }
            .padding(SQSpace.lg)
        }
        .scrollDismissesKeyboard(.interactively)
        .sqSheetBar("Dossiers", closeIdentifier: "folders.close", closeLabel: "Annuler")
        .sqSheet(background: SQColor.bg)
        .onChangeCompat(of: newName) { _, value in
            if value.count > ConversationFolder.maxNameLength { newName = String(value.prefix(ConversationFolder.maxNameLength)) }
        }
        .alert("Renommer le dossier", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nom du dossier", text: $renameText)
            Button("Renommer") {
                if let folder = renaming { Task { await model.renameFolder(folder, to: renameText) } }
                renaming = nil
            }
            Button("Annuler", role: .cancel) { renaming = nil }
        }
        .sqConfirmation(
            "Supprimer ce dossier ?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { folder in
            SQAction("Supprimer", role: .destructive) {
                pendingDelete = nil
                Task { await model.deleteFolder(folder) }
            }
        } message: { _ in
            Text("Les conversations ne sont pas supprimées : elles quittent seulement le dossier.")
        }
    }

    private func folderRow(_ folder: ConversationFolder) -> some View {
        HStack(spacing: SQSpace.md) {
            Image(systemName: "folder")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(SQColor.chipInk)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: folder.name)
                    .font(SQType.body(.semibold))
                    .foregroundStyle(SQColor.label)
                    .lineLimit(2)
                Text("Conversations : \(folder.conversationIds.count)")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SQMenu(Text(verbatim: folder.name)) {
                SQActionSection {
                    SQAction("Renommer", systemImage: "pencil") {
                        renameText = folder.name
                        renaming = folder
                    }
                }
                SQActionSection {
                    SQAction("Supprimer", systemImage: "trash", role: .destructive) { pendingDelete = folder }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(SQColor.label)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Options du dossier \(folder.name)")
        }
        .padding(.leading, SQSpace.md)
        .frame(minHeight: 56)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("folders.row")
    }

    private func create() async {
        guard canCreate else { return }
        isCreating = true
        defer { isCreating = false }
        guard let folder = await model.createFolder(named: newName) else { return }
        newName = ""
        Haptics.success()
        if let fileConversationId {
            await model.setConversation(fileConversationId, in: folder, contained: true)
            dismiss()
        }
    }
}

// MARK: - Mode focus

/// Durées proposées au lancement du mode focus.
enum FocusDuration: String, CaseIterable, Identifiable {
    case oneHour, fourHours, untilTomorrow, untilStopped

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .oneHour: "1 h"
        case .fourHours: "4 h"
        case .untilTomorrow: "Jusqu’à demain matin"
        case .untilStopped: "Jusqu’à l’arrêt"
        }
    }

    /// Heure de fin ; `nil` : le mode dure jusqu'à ce qu'on le termine.
    func endsAt(from now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .oneHour: return now.addingTimeInterval(3_600)
        case .fourHours: return now.addingTimeInterval(4 * 3_600)
        case .untilTomorrow:
            return calendar.nextDate(after: now, matching: DateComponents(hour: 8, minute: 0), matchingPolicy: .nextTime)
        case .untilStopped: return nil
        }
    }
}

/// Mode focus : on choisit les conversations à garder en avant et pour combien de
/// temps. La liste n'affiche alors que celles-là, les autres restent dans « Toutes ».
private struct FocusSheet: View {
    @ObservedObject var model: MessagesViewModel
    let currentUserId: String?
    let onStarted: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String>
    @State private var duration: FocusDuration = .fourHours
    @State private var isBusy = false

    init(model: MessagesViewModel, currentUserId: String?, onStarted: @escaping () -> Void) {
        self.model = model
        self.currentUserId = currentUserId
        self.onStarted = onStarted
        let current = model.focus?.conversationIds ?? model.conversations.filter { $0.pinnedAt != nil }.map(\.id)
        _selected = State(initialValue: Set(current))
    }

    private var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                Text(verbatim: String(localized: "Garde en avant les conversations qui comptent."))
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)

                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    Text("Conversations")
                        .sqKicker()
                        .padding(.leading, SQSpace.xs)
                        .accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) {
                        ForEach(Array(model.conversations.enumerated()), id: \.element.id) { index, conversation in
                            if index > 0 { Divider().padding(.leading, SQSpace.md + 36 + SQSpace.md) }
                            conversationRow(conversation)
                        }
                    }
                    .sqSurface(SQColor.surface, in: cardShape)
                }

                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    Text("Durée")
                        .sqKicker()
                        .padding(.leading, SQSpace.xs)
                        .accessibilityAddTraits(.isHeader)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: SQSpace.sm) {
                            ForEach(FocusDuration.allCases) { option in
                                durationChip(option)
                            }
                        }
                    }
                }

                Text("Tant que le mode est actif, la liste n’affiche que ces conversations. Les autres restent à un toucher, dans « Toutes ».")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                GradientButton("Activer le mode focus", systemImage: "scope", isBusy: isBusy) {
                    Task { await start() }
                }
                .disabled(selected.isEmpty || isBusy)
                .accessibilityIdentifier("focus.start")
            }
            .padding(SQSpace.lg)
        }
        .sqSheetBar("Mode focus", closeIdentifier: "focus.close", closeLabel: "Annuler")
        .sqSheet(background: SQColor.bg)
    }

    private func durationChip(_ option: FocusDuration) -> some View {
        let isSelected = duration == option
        return Button {
            Haptics.selection()
            duration = option
        } label: {
            Text(option.title)
                .font(SQType.subhead(.semibold))
                .sqSingleLine()
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, SQSpace.md2)
                .frame(minHeight: 34)
                .foregroundStyle(isSelected ? SQColor.onInk : SQColor.chipInk)
                .background(isSelected ? SQColor.label : SQColor.chip, in: Capsule(style: .continuous))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle(scale: 0.97))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func conversationRow(_ conversation: MessageConversation) -> some View {
        let isSelected = selected.contains(conversation.id)
        let title = conversation.displayTitle(excluding: currentUserId)
        return Button {
            Haptics.selection()
            if isSelected { selected.remove(conversation.id) } else { selected.insert(conversation.id) }
        } label: {
            HStack(spacing: SQSpace.md) {
                ConversationAvatar(conversation: conversation, currentUserId: currentUserId, size: 36)
                    .accessibilityHidden(true)
                Text(verbatim: title.isEmpty ? String(localized: "Conversation") : title)
                    .font(SQType.body(.semibold))
                    .foregroundStyle(SQColor.label)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(isSelected ? SQColor.accentInk : SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, SQSpace.md)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func start() async {
        isBusy = true
        defer { isBusy = false }
        // Dans l'ordre de la liste, pour un envoi stable.
        let ids = model.conversations.map(\.id).filter { selected.contains($0) }
        await model.startFocus(conversationIds: ids, endsAt: duration.endsAt(from: Date()))
        guard model.focus != nil else { return }
        Haptics.success()
        onStarted()
        dismiss()
    }
}

private struct NewConversationSheet: View {
    let service: MessagesServicing
    let onCreated: () async -> Void
    /// Un tête-à-tête avec cette personne existe déjà : on l'ouvre au lieu
    /// d'en créer un second (v1 comme v2).
    var existingDirect: (String) -> String? = { _ in nil }
    var onOpenExisting: (String) -> Void = { _ in }

    @EnvironmentObject private var services: AppServices
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var title = ""
    @State private var e2ee = true
    @State private var results: [MessageSearchUser] = []
    @State private var selected: [MessageSearchUser] = []
    @State private var isBusy = false
    @State private var errorMessage: String?
    /// Plafond quotidien de demandes de message atteint (DM-REQ-1) : une alerte, pas une erreur de plus.
    @State private var requestLimit: MessageRequestLimitError?
    /// Recherche en vol, et dernière requête dont la réponse est arrivée (pour
    /// ne dire « aucun résultat » que pour ce qui est tapé).
    @State private var isSearching = false
    @State private var searchedQuery = ""

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var showsNoResult: Bool {
        !isSearching && errorMessage == nil && !trimmedQuery.isEmpty && searchedQuery == trimmedQuery && results.isEmpty
    }

    private var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                // La recherche d'abord : c'est par elle qu'on commence.
                section("Destinataire") {
                    SQSearchField(text: $query, placeholder: "Nom, nom d’utilisateur ou e-mail", onSubmit: { Task { await search() } })
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("newConversation.search")
                }

                if !selected.isEmpty {
                    selectedChips
                }

                section("Groupe") {
                    VStack(spacing: 0) {
                        TextField("Nom du groupe optionnel", text: $title,
                                  prompt: SQFormPrompt.text("Nom du groupe optionnel"))
                            .font(SQType.body)
                            .padding(.horizontal, SQSpace.md)
                            .frame(minHeight: 48)
                        // Une fois la bascule faite, toute conversation naît chiffrée
                        // (E2EE-AUTO §7) : le serveur refuserait la création en clair.
                        if !E2EEV2ServerGate.autoActive {
                            Divider().padding(.leading, SQSpace.md)
                            Toggle(isOn: $e2ee) {
                                HStack(spacing: SQSpace.xs) {
                                    Text("Conversation chiffrée")
                                        .font(SQType.body(.semibold))
                                        .foregroundStyle(SQColor.label)
                                    SQInfoButton(term: .endToEndEncryption)
                                }
                            }
                            .tint(SQColor.brandRed)
                            .padding(.horizontal, SQSpace.md)
                            .frame(minHeight: 52)
                        }
                    }
                    .sqSurface(SQColor.surface, in: cardShape)
                }

                if isSearching || showsNoResult || !results.isEmpty {
                    section("Résultats") {
                        VStack(spacing: 0) {
                            if isSearching || showsNoResult {
                                UserSearchStatusRow(isSearching: isSearching)
                                    .padding(.horizontal, SQSpace.md)
                                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            }
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, user in
                                if index > 0 || isSearching || showsNoResult { Divider().padding(.leading, SQSpace.md + 36 + SQSpace.md) }
                                resultRow(user)
                            }
                        }
                        .sqSurface(SQColor.surface, in: cardShape)
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.dangerInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("newConversation.error")
                }

                GradientButton(startLabel, isBusy: isBusy) {
                    Task { await create() }
                }
                .disabled(selected.isEmpty || isBusy)
                .accessibilityIdentifier("newConversation.create")
            }
            .padding(SQSpace.lg)
        }
        .scrollDismissesKeyboard(.interactively)
        .sqSheetBar("Nouveau message", closeIdentifier: "newConversation.cancel", closeLabel: "Annuler")
        .sqGlassSheetPaper()
        .sqSheet(background: SQColor.bg)
        .alert(
            "Plus de demandes pour aujourd’hui",
            isPresented: Binding(get: { requestLimit != nil }, set: { if !$0 { requestLimit = nil } })
        ) {
            Button("OK", role: .cancel) { requestLimit = nil }
        } message: {
            Text("Un compte récent peut envoyer 5 demandes de message par jour. Tu pourras écrire à \(selected.first?.displayName ?? "") demain, ou dès maintenant s’il t’ajoute en ami.")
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

    /// « Démarrer », puis le nombre de personnes choisies.
    private var startLabel: String {
        if isBusy { return String(localized: "Création…") }
        if selected.isEmpty { return String(localized: "Démarrer") }
        return String(localized: "Démarrer · \(selected.count) personnes")
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text(title)
                .sqKicker()
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, SQSpace.xs)
            content()
        }
    }

    /// Personnes choisies en pastilles, chacune avec sa croix pour la retirer.
    private var selectedChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: SQSpace.sm) {
                ForEach(selected) { user in
                    Button {
                        Haptics.selection()
                        selected.removeAll { $0.id == user.id }
                    } label: {
                        HStack(spacing: SQSpace.xs) {
                            Text(verbatim: user.displayName)
                                .sqSingleLine()
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                                .accessibilityHidden(true)
                        }
                        .font(SQType.subhead(.semibold))
                        .foregroundStyle(SQColor.accentInk)
                        .padding(.horizontal, SQSpace.md)
                        .frame(minHeight: 32)
                        .background(SQColor.accentSoft, in: Capsule(style: .continuous))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Retirer \(user.displayName)")
                }
            }
        }
    }

    /// Résultat de recherche : un toucher coche ou décoche la personne.
    private func resultRow(_ user: MessageSearchUser) -> some View {
        let isSelected = selected.contains { $0.id == user.id }
        return Button {
            Haptics.selection()
            if isSelected {
                selected.removeAll { $0.id == user.id }
            } else {
                selected.append(user)
            }
        } label: {
            HStack(spacing: SQSpace.md) {
                SQAvatar(url: user.avatarUrl, name: user.displayName, size: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: user.displayName)
                        .font(SQType.body(.semibold))
                        .foregroundStyle(SQColor.label)
                    if let subtitle = user.publicSubtitle {
                        Text(verbatim: subtitle)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(isSelected ? SQColor.accentInk : SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, SQSpace.md)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func search() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            searchedQuery = ""
            isSearching = false
            return
        }
        isSearching = true
        do {
            let found = try await service.searchUsers(query: trimmed)
            guard !Task.isCancelled else { return }
            results = found
            searchedQuery = trimmed
            // Une erreur de recherche (ou de création) précédente ne survit pas à une recherche réussie.
            errorMessage = nil
        } catch {
            guard !error.isCancellation, !Task.isCancelled else { return }
            errorMessage = error.userFacingMessage
        }
        isSearching = false
    }

    private func create() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let isGroup = selected.count > 1
            if !isGroup, let peer = selected.first, let existing = existingDirect(peer.id) {
                dismiss()
                onOpenExisting(existing)
                return
            }
            // Chiffrée : naît en v2, jamais en v1 (E2EE-AUTO §7). Appareil pas
            // encore inscrit (§4.1) : on le dit et l'inscription automatique repart.
            if e2ee, services.e2eeV2Messaging.writesEnabled,
               let session = LocalAccountScope.sessionSnapshot(),
               services.e2eeV2Messaging.lacksV2Readiness(session) {
                errorMessage = String(localized: "Le chiffrement n’est pas encore prêt sur cet appareil. Réessaie.")
                Task { await services.enrollE2EEAutoDevice() }
                return
            }
            if e2ee, services.e2eeV2Messaging.writesEnabled,
               let session = LocalAccountScope.sessionSnapshot(),
               !services.e2eeV2Messaging.lacksV2Readiness(session) {
                switch await services.e2eeV2Messaging.create(
                    participantIds: selected.map(\.id), isGroup: isGroup,
                    title: isGroup && !normalizedTitle.isEmpty ? normalizedTitle : nil, excludesWeb: false
                ) {
                case .created(let conversationId, _):
                    Haptics.success()
                    await onCreated()
                    dismiss()
                    onOpenExisting(conversationId)
                    return
                // Créé entre-temps ailleurs (autre appareil, autre plateforme) : on l'ouvre.
                case .failure(let failure) where failure.code == "E2EE_DIRECT_CONVERSATION_EXISTS":
                    if case .string(let existing)? = failure.details?["conversationId"] {
                        await onCreated()
                        dismiss()
                        onOpenExisting(existing)
                        return
                    }
                    throw E2EEV2MessagingError(String(localized: "La conversation chiffrée n’a pas pu être créée."))
                case .failure(let failure) where MessageRequestLimitError.isLimit(failure):
                    // Plafond quotidien : on le dit, sans rejouer la création.
                    requestLimit = MessageRequestLimitError(failure: failure)
                    Haptics.error()
                    return
                case .failure(let failure):
                    throw E2EEV2MessagingError(EncryptedConversationSurfaces.contactFailureText(
                        failure, names: Dictionary(selected.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first }),
                        otherwise: String(localized: "La conversation chiffrée n’a pas pu être créée.")
                    ))
                }
            }
            // Plus de création en v1 : le serveur la refuserait (409 E2EE_REQUIRED).
            guard !e2ee else {
                throw E2EEV2MessagingError(String(localized: "La conversation chiffrée n’a pas pu être créée."))
            }
            let created = try await service.createConversation(
                participantIds: selected.map(\.id),
                title: normalizedTitle.isEmpty ? nil : normalizedTitle,
                e2ee: false
            )
            Haptics.success()
            await onCreated()
            dismiss()
            // « Démarrer » ouvre la conversation créée, comme une conversation existante.
            onOpenExisting(created.conversationId)
        } catch {
            if let limit = error.messageRequestLimit {
                requestLimit = limit
                Haptics.error()
                return
            }
            errorMessage = error.userFacingMessage
            Haptics.error()
        }
    }
}

// MARK: - Demandes de message (DM-REQ-1) — mode démo

extension Array where Element == MessageConversation {
    /// Deux demandes reçues : un compte récent et un membre.
    static var demoRequests: [MessageConversation] {
        func request(
            id: String, senderId: String, name: String, handle: String, tier: String, text: String, minutesAgo: Double
        ) -> MessageConversation {
            let sentAt = Date().addingTimeInterval(-minutesAgo * 60)
            let sender = MessageRequestSender(id: senderId, handle: handle, name: name, avatarUrl: nil, reputation: tier)
            var conversation = MessageConversation(
                id: id, title: nil, isGroup: false, e2eeEnabled: false, groupPhotoUrl: nil,
                createdAt: sentAt, updatedAt: sentAt, lastMessageAt: sentAt, lastReadAt: nil, pinnedAt: nil,
                participants: [
                    ConversationParticipant(
                        userId: "mock-user", role: "member", joinedAt: sentAt, lastReadAt: nil,
                        user: MessageUser(id: "mock-user", name: "SignalQuest iOS", email: "ios@signalquest.fr", avatarUrl: nil),
                        presence: nil
                    ),
                    ConversationParticipant(
                        userId: senderId, role: "member", joinedAt: sentAt, lastReadAt: nil,
                        user: MessageUser(id: senderId, name: name, email: "\(handle)@signalquest.fr", avatarUrl: nil),
                        presence: nil
                    )
                ],
                lastMessage: MessageItem(
                    id: "\(id)-message", conversationId: id, senderId: senderId, kind: "TEXT", content: text,
                    e2eeVersion: nil, e2eeIvB64: nil, e2eeCiphertextB64: nil, e2eeAadB64: nil, metadata: nil,
                    createdAt: sentAt, editedAt: nil, deletedAt: nil, replyToId: nil, threadReplyCount: 0,
                    sender: MessageUser(id: senderId, name: name, email: "\(handle)@signalquest.fr", avatarUrl: nil),
                    attachments: [], reactions: []
                )
            )
            conversation.request = MessageRequest(
                role: .recipient, status: "pending", id: "\(id)-request", createdAt: sentAt, sender: sender
            )
            return conversation
        }
        return [
            request(id: "demo-request-1", senderId: "demo-requester-1", name: "Kevin R.", handle: "kevin_r", tier: "new",
                    text: "Salut, tu connais le relais de la Croix-Rousse ? Il capte mal chez moi.", minutesAgo: 25),
            request(id: "demo-request-2", senderId: "demo-requester-2", name: "Inès Marchand", handle: "ines_m", tier: "member",
                    text: "Bonjour, j’ai vu ton relevé sur Lyon 7e, tu aurais le détail de la bande ?", minutesAgo: 180)
        ]
    }

    /// Deux têtes-à-têtes bloqués : par moi, puis par l'autre.
    static var demoBlocked: [MessageConversation] {
        func blocked(id: String, peerId: String, name: String, text: String, block: ConversationBlock) -> MessageConversation {
            let at = Date().addingTimeInterval(-9 * 86_400)
            let peer = MessageUser(id: peerId, name: name, email: "\(peerId)@signalquest.fr", avatarUrl: nil)
            let me = MessageUser(id: "mock-user", name: "SignalQuest iOS", email: "ios@signalquest.fr", avatarUrl: nil)
            var conversation = MessageConversation(
                id: id, title: nil, isGroup: false, e2eeEnabled: false, groupPhotoUrl: nil,
                createdAt: at, updatedAt: at, lastMessageAt: at, lastReadAt: at, pinnedAt: nil,
                participants: [me, peer].map {
                    ConversationParticipant(userId: $0.id, role: "member", joinedAt: at, lastReadAt: nil, user: $0, presence: nil)
                },
                lastMessage: MessageItem(
                    id: "\(id)-message", conversationId: id, senderId: peerId, kind: "TEXT", content: text,
                    e2eeVersion: nil, e2eeIvB64: nil, e2eeCiphertextB64: nil, e2eeAadB64: nil, metadata: nil,
                    createdAt: at, editedAt: nil, deletedAt: nil, replyToId: nil, threadReplyCount: 0,
                    sender: peer, attachments: [], reactions: []
                )
            )
            conversation.block = block
            return conversation
        }
        return [
            blocked(id: "demo-blocked-by-me", peerId: "demo-peer-3", name: "Théo Garnier",
                    text: "Tu peux me passer tes relevés ?", block: ConversationBlock(byMe: true)),
            blocked(id: "demo-blocked-by-contact", peerId: "demo-peer-4", name: "Marc Fontaine",
                    text: "Merci pour l’info sur le relais.", block: ConversationBlock(byContact: true))
        ]
    }

    /// Deux conversations où je suis l'expéditeur d'une demande : avant et après le premier message.
    static var demoSenderRequests: [MessageConversation] {
        func outgoing(id: String, peerId: String, name: String, remaining: Int, text: String?) -> MessageConversation {
            let at = Date().addingTimeInterval(remaining == 0 ? -1_800 : -600)
            var conversation = MessageConversation(
                id: id, title: nil, isGroup: false, e2eeEnabled: false, groupPhotoUrl: nil,
                createdAt: at, updatedAt: at, lastMessageAt: text == nil ? nil : at, lastReadAt: at, pinnedAt: nil,
                participants: [
                    ConversationParticipant(
                        userId: "mock-user", role: "member", joinedAt: at, lastReadAt: nil,
                        user: MessageUser(id: "mock-user", name: "SignalQuest iOS", email: "ios@signalquest.fr", avatarUrl: nil),
                        presence: nil
                    ),
                    ConversationParticipant(
                        userId: peerId, role: "member", joinedAt: at, lastReadAt: nil,
                        user: MessageUser(id: peerId, name: name, email: "\(peerId)@signalquest.fr", avatarUrl: nil),
                        presence: nil
                    )
                ],
                lastMessage: text.map { content in
                    MessageItem(
                        id: "\(id)-message", conversationId: id, senderId: "mock-user", kind: "TEXT", content: content,
                        e2eeVersion: nil, e2eeIvB64: nil, e2eeCiphertextB64: nil, e2eeAadB64: nil, metadata: nil,
                        createdAt: at, editedAt: nil, deletedAt: nil, replyToId: nil, threadReplyCount: 0,
                        sender: MessageUser(id: "mock-user", name: "SignalQuest iOS", email: "ios@signalquest.fr", avatarUrl: nil),
                        attachments: [], reactions: []
                    )
                }
            )
            conversation.request = MessageRequest(role: .sender, status: "pending", remaining: remaining)
            return conversation
        }
        return [
            outgoing(id: "demo-request-out-1", peerId: "demo-peer-1", name: "Hugo Lemaire", remaining: 1, text: nil),
            outgoing(id: "demo-request-out-0", peerId: "demo-peer-2", name: "Sofia Benali", remaining: 0,
                     text: "Bonjour Sofia, je cherche un avis sur la couverture 5G de ton quartier.")
        ]
    }
}

extension Array where Element == MessageConversation {
    static var demo: [MessageConversation] {
        [
            MessageConversation(
                id: "demo-conv-1",
                title: "SignalQuest iOS",
                isGroup: false,
                e2eeEnabled: false,
                groupPhotoUrl: nil,
                createdAt: Date(),
                updatedAt: Date(),
                lastMessageAt: Date(),
                lastReadAt: nil,
                pinnedAt: nil,
                participants: [
                    ConversationParticipant(
                        userId: "demo-user",
                        role: "member",
                        joinedAt: Date(),
                        lastReadAt: nil,
                        user: MessageUser(id: "demo-user", name: "Camille", email: "camille@signalquest.fr", avatarUrl: nil),
                        presence: SocialPresence(status: "online", customStatus: nil, lastSeenAt: Date(), isOnline: true)
                    )
                ],
                lastMessage: MessageItem.demo.first
            ),
            MessageConversation(
                id: "demo-conv-2",
                title: "Conversation chiffrée",
                isGroup: false,
                e2eeEnabled: true,
                groupPhotoUrl: nil,
                createdAt: Date(),
                updatedAt: Date(),
                // Une heure plus tôt : la liste se trie par date affichée.
                lastMessageAt: Date().addingTimeInterval(-3_600),
                lastReadAt: nil,
                pinnedAt: nil,
                // Deux personnes, comme une vraie conversation chiffrée : sans
                // elles, « Appeler » s'arrête sur « Aucun autre participant ».
                participants: [
                    ConversationParticipant(
                        userId: "mock-user",
                        role: "member",
                        joinedAt: Date(),
                        lastReadAt: nil,
                        user: MessageUser(id: "mock-user", name: "SignalQuest iOS", email: "ios@signalquest.fr", avatarUrl: nil),
                        presence: nil
                    ),
                    ConversationParticipant(
                        userId: "demo-user-2",
                        role: "member",
                        joinedAt: Date(),
                        lastReadAt: nil,
                        user: MessageUser(id: "demo-user-2", name: "Léa", email: "lea@signalquest.fr", avatarUrl: nil),
                        presence: nil
                    )
                ],
                lastMessage: nil
            ),
            // Groupe non chiffré : les mentions n'existent que là.
            MessageConversation(
                id: "demo-conv-3",
                title: "Équipe terrain",
                isGroup: true,
                e2eeEnabled: false,
                groupPhotoUrl: nil,
                createdAt: Date(),
                updatedAt: Date(),
                lastMessageAt: Date().addingTimeInterval(-7_200),
                lastReadAt: Date(),
                pinnedAt: nil,
                participants: [
                    ConversationParticipant(
                        userId: "mock-user", role: "owner", joinedAt: Date(), lastReadAt: nil,
                        user: MessageUser(id: "mock-user", name: "SignalQuest iOS", email: "ios@signalquest.fr", avatarUrl: nil),
                        presence: nil
                    ),
                    ConversationParticipant(
                        userId: "demo-user", role: "member", joinedAt: Date(), lastReadAt: nil,
                        user: MessageUser(id: "demo-user", name: "Camille", email: "camille@signalquest.fr", avatarUrl: nil),
                        presence: nil
                    ),
                    ConversationParticipant(
                        userId: "demo-user-2", role: "member", joinedAt: Date(), lastReadAt: nil,
                        user: MessageUser(id: "demo-user-2", name: "Léa", email: "lea@signalquest.fr", avatarUrl: nil),
                        presence: nil
                    )
                ],
                lastMessage: MessageItem(
                    id: "demo-group-message-1", conversationId: "demo-conv-3", senderId: "demo-user-2", kind: "TEXT",
                    content: "On se retrouve au pylône nord samedi ? https://signalquest.fr/carte", e2eeVersion: nil, e2eeIvB64: nil,
                    e2eeCiphertextB64: nil, e2eeAadB64: nil, metadata: nil,
                    createdAt: Date().addingTimeInterval(-7_200), editedAt: nil, deletedAt: nil, replyToId: nil,
                    threadReplyCount: 0,
                    sender: MessageUser(id: "demo-user-2", name: "Léa", email: "lea@signalquest.fr", avatarUrl: nil),
                    attachments: [], reactions: []
                )
            )
        ]
    }
}

extension Array where Element == MessageConversation {
    /// Conversations archivées du mode démo.
    static var demoShelved: [MessageConversation] {
        [
            MessageConversation(
                id: "demo-conv-shelved-1",
                title: "Collectif ANFR",
                isGroup: true,
                e2eeEnabled: false,
                groupPhotoUrl: nil,
                createdAt: Date(),
                updatedAt: Date(),
                lastMessageAt: Date().addingTimeInterval(-259_200),
                lastReadAt: nil,
                pinnedAt: nil,
                participants: [
                    ConversationParticipant(
                        userId: "mock-user", role: "member", joinedAt: Date(), lastReadAt: nil,
                        user: MessageUser(id: "mock-user", name: "SignalQuest iOS", email: "ios@signalquest.fr", avatarUrl: nil),
                        presence: nil
                    ),
                    ConversationParticipant(
                        userId: "demo-user", role: "member", joinedAt: Date(), lastReadAt: nil,
                        user: MessageUser(id: "demo-user", name: "Camille", email: "camille@signalquest.fr", avatarUrl: nil),
                        presence: nil
                    )
                ],
                lastMessage: MessageItem(
                    id: "demo-shelved-message-1", conversationId: "demo-conv-shelved-1", senderId: "demo-user", kind: "TEXT",
                    content: "Le relevé de jeudi est dans le dossier partagé.", e2eeVersion: nil, e2eeIvB64: nil,
                    e2eeCiphertextB64: nil, e2eeAadB64: nil, metadata: nil,
                    createdAt: Date().addingTimeInterval(-259_200), editedAt: nil, deletedAt: nil, replyToId: nil,
                    threadReplyCount: 0,
                    sender: MessageUser(id: "demo-user", name: "Camille", email: "camille@signalquest.fr", avatarUrl: nil),
                    attachments: [], reactions: []
                )
            )
        ].map { conversation in
            var archived = conversation
            archived.shelved = true
            archived.shelvedAt = Date()
            return archived
        }
    }
}

extension ConversationFolder {
    /// Dossiers du mode démo.
    static var demo: [ConversationFolder] {
        [
            ConversationFolder(id: "demo-folder-1", name: "Terrain", conversationIds: ["demo-conv-3"]),
            ConversationFolder(id: "demo-folder-2", name: "Amis", conversationIds: ["demo-conv-1", "demo-conv-2"])
        ]
    }
}

extension CallThreadEvent {
    /// Appels du mode démo : un appel passé, un manqué, un refusé, pour la conversation donnée.
    static func demo(conversationId: String) -> [CallThreadEvent] {
        let peerId = conversationId == "demo-conv-3" ? "demo-user-2" : "demo-user"
        return [
            CallThreadEvent(callId: "demo-call-\(conversationId)-1", mode: .audio, outcome: .completed,
                            startedAt: Date().addingTimeInterval(-5_400), durationSec: 252, callerId: "mock-user"),
            CallThreadEvent(callId: "demo-call-\(conversationId)-2", mode: .video, outcome: .missed,
                            startedAt: Date().addingTimeInterval(-1_800), durationSec: nil, callerId: peerId),
            CallThreadEvent(callId: "demo-call-\(conversationId)-3", mode: .audio, outcome: .declined,
                            startedAt: Date().addingTimeInterval(-600), durationSec: nil, callerId: "mock-user")
        ]
    }
}

extension MessageItem {
    static var demo: [MessageItem] {
        [
            MessageItem(
                id: "demo-message-1",
                conversationId: "demo-conv-1",
                senderId: "demo-user",
                kind: "TEXT",
                content: "Tu peux partager un post, une photo ou un speedtest vers cette conversation.",
                e2eeVersion: nil,
                e2eeIvB64: nil,
                e2eeCiphertextB64: nil,
                e2eeAadB64: nil,
                metadata: nil,
                createdAt: Date(),
                editedAt: nil,
                deletedAt: nil,
                replyToId: nil,
                threadReplyCount: 0,
                sender: MessageUser(id: "demo-user", name: "Camille", email: "camille@signalquest.fr", avatarUrl: nil),
                attachments: [],
                reactions: []
            ),
            // Sites partagés au format commun (P2-47) : l'un reçu, l'autre envoyé.
            demoSiteMessage(
                id: "demo-site-1", senderId: "demo-user", name: "Camille", minutesAgo: 6,
                text: ["Antenne Orange (eNB 812345)", "Opérateur: Orange", "Technologies: 4G, 5G", "eNB: 812345", "PCI: 211",
                       "Support: 1234567", "ANFR: 0691234567", "Marché: FR", "Adresse: 45, rue de Gerland, 69007 Lyon",
                       "Position: 45.72869, 4.83312",
                       "Lien: https://signalquest.fr/carte?lat=45.72869&lng=4.83312&siteId=1234567&market=FR&operator=ORANGE&open=antenna"]
            ),
            demoSiteMessage(
                id: "demo-site-2", senderId: "mock-user", name: "SignalQuest iOS", minutesAgo: 2,
                text: ["Antenne Bouygues Telecom (ANFR 0381234567)", "Opérateur: Bouygues Telecom", "Technologies: 4G", "Support: 7654321",
                       "ANFR: 0381234567", "Marché: FR", "Adresse: Rue du Port, 38000 Grenoble"]
            )
        ]
    }

    private static func demoSiteMessage(id: String, senderId: String, name: String, minutesAgo: Double, text: [String]) -> MessageItem {
        MessageItem(
            id: id, conversationId: "demo-conv-1", senderId: senderId, kind: "TEXT",
            content: text.joined(separator: "\n"), e2eeVersion: nil, e2eeIvB64: nil, e2eeCiphertextB64: nil, e2eeAadB64: nil,
            metadata: nil, createdAt: Date().addingTimeInterval(-minutesAgo * 60), editedAt: nil, deletedAt: nil, replyToId: nil,
            threadReplyCount: 0,
            sender: MessageUser(id: senderId, name: name, email: "demo@signalquest.fr", avatarUrl: nil),
            attachments: [], reactions: []
        )
    }
}

/// Date d'une conversation dans la liste, comme les messageries : l'heure
/// aujourd'hui, « Hier », le jour de la semaine, puis la date. « il y a 2 m. »
/// se lisait minutes ou mois (UI-12).
enum ConversationListDate {
    static func label(for date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(.dateTime.hour().minute().locale(locale))
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return String(localized: "Hier")
        }
        let startOfToday = calendar.startOfDay(for: now)
        if let weekAgo = calendar.date(byAdding: .day, value: -6, to: startOfToday), date >= weekAgo, date < now {
            return date.formatted(.dateTime.weekday(.wide).locale(locale))
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.sqFirstOfMonth(date.formatted(.dateTime.day().month(.abbreviated).locale(locale)), calendar: calendar, locale: locale)
        }
        return date.sqFirstOfMonth(date.formatted(.dateTime.day().month(.abbreviated).year().locale(locale)), calendar: calendar, locale: locale)
    }
}

extension View {
    /// Échec d'une action sur une liste déjà remplie (retrait, suppression) :
    /// bandeau collé en bas, annoncé à VoiceOver. Sans lui, l'erreur n'apparaissait
    /// que sur une liste vide et la rangée revenait sans explication.
    func actionErrorBar(_ message: String?) -> some View {
        // Banc : la barre sans provoquer d'échec.
        let message = message ?? (AppEnvironment.showsBottomNoticesQA ? String(localized: "Le retrait n’a pas abouti. Réessaie.") : nil)
        return safeAreaInset(edge: .bottom, spacing: 0) {
            if let message {
                SQInlineError(message: message)
                    .padding(SQSpace.md)
                    .background(SQColor.dangerSoft)
                    .background(SQColor.surface)
                    // Posée sur le bas de la zone sûre, elle tombait derrière le dock ; la pile de
                    // l'onglet Messages lui garde maintenant sa place (17/12).
                    .modifier(SQDockOverlayInset())
            }
        }
    }
}

/// Marge d'un calque posé sur le bas de la zone sûre : la place du dock seulement quand la pile ne
/// la garde pas déjà (`sqHasDock`).
private struct SQDockOverlayInset: ViewModifier {
    @Environment(\.sqHasDock) private var hasDock

    func body(content: Content) -> some View {
        content.padding(.bottom, SQDock.floatingOverlayInset(0, hasDock: hasDock))
    }
}

/// Ligne d'état d'une recherche d'utilisateurs : chargement, puis « aucun
/// résultat » (une recherche réussie mais vide ne doit pas ressembler à un
/// champ resté inactif).
struct UserSearchStatusRow: View {
    let isSearching: Bool

    var body: some View {
        if isSearching {
            HStack(spacing: SQSpace.sm) {
                SQSpinner().tint(SQColor.brandRed)
                Text("Recherche en cours")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
            .accessibilityElement(children: .combine)
        } else {
            Text("Aucun résultat")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .task { UIAccessibility.post(notification: .announcement, argument: String(localized: "Aucun résultat")) }
        }
    }
}

/// Morceau de la carte unique des conversations : coins arrondis en haut pour
/// la première rangée, en bas pour la dernière, droits entre les deux.
struct MessagesCardSegment: InsettableShape {
    var top: Bool
    var bottom: Bool
    var radius: CGFloat = SQRadius.xl
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let r = min(max(radius - insetAmount, 0), rect.height / 2)
        let topRadius = top ? r : 0
        let bottomRadius = bottom ? r : 0
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + topRadius))
        if topRadius > 0 {
            path.addArc(center: CGPoint(x: rect.minX + topRadius, y: rect.minY + topRadius), radius: topRadius,
                        startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        }
        path.addLine(to: CGPoint(x: rect.maxX - topRadius, y: rect.minY))
        if topRadius > 0 {
            path.addArc(center: CGPoint(x: rect.maxX - topRadius, y: rect.minY + topRadius), radius: topRadius,
                        startAngle: .degrees(270), endAngle: .degrees(0), clockwise: false)
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottomRadius))
        if bottomRadius > 0 {
            path.addArc(center: CGPoint(x: rect.maxX - bottomRadius, y: rect.maxY - bottomRadius), radius: bottomRadius,
                        startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        }
        path.addLine(to: CGPoint(x: rect.minX + bottomRadius, y: rect.maxY))
        if bottomRadius > 0 {
            path.addArc(center: CGPoint(x: rect.minX + bottomRadius, y: rect.maxY - bottomRadius), radius: bottomRadius,
                        startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        }
        path.closeSubpath()
        return path
    }

    func inset(by amount: CGFloat) -> MessagesCardSegment {
        var shape = self
        shape.insetAmount += amount
        return shape
    }
}

/// Avatar d'une conversation : la photo du groupe ou de l'interlocuteur ; un
/// groupe sans photo montre deux de ses membres superposés. Partagé par la
/// liste et la barre du haut de la conversation.
struct ConversationAvatar: View {
    let conversation: MessageConversation
    let currentUserId: String?
    var size: CGFloat = 44

    var body: some View {
        let others = conversation.participants.filter { $0.userId != currentUserId }
        if conversation.isGroup, conversation.groupPhotoUrl == nil, others.count >= 2 {
            // Deux avatars en diagonale : leurs lettres, au centre, ne se recouvrent pas, et le liseré
            // du second reste dans le cadre.
            let small = (size * 0.6).rounded()
            ZStack(alignment: .topLeading) {
                SQAvatar(url: others[0].user.avatarUrl, name: others[0].user.displayName, size: small)
                SQAvatar(url: others[1].user.avatarUrl, name: others[1].user.displayName, size: small)
                    .padding(2)
                    .background(SQColor.surface, in: RoundedRectangle(cornerRadius: small * 0.36, style: .continuous))
                    .offset(x: size - small - 4, y: size - small - 4)
            }
            .frame(width: size, height: size, alignment: .topLeading)
        } else {
            let title = conversation.displayTitle(excluding: currentUserId)
            // À deux : la photo de l'interlocuteur ; en groupe : seulement celle du groupe.
            let personal = conversation.isGroup ? nil : others.first?.user.avatarUrl
            SQAvatar(
                url: conversation.groupPhotoUrl ?? personal,
                name: title.isEmpty ? "Conversation" : title,
                size: size
            )
        }
    }
}

/// « Partage reçu » : ce que l'extension « Partager vers SignalQuest » a déposé.
///
/// Rien ne part d'ici. Choisir une conversation l'ouvre avec le compositeur
/// prérempli (texte par le brouillon, pièces jointes mises en attente) ; choisir
/// le fil ouvre le composer de publication. L'envoi reste celui de ces écrans,
/// chiffrement compris.
///
/// En mode `isOutgoing` (P2-47), la feuille sert de sélecteur de conversation à un
/// texte écrit par l'app elle-même (un site à envoyer) : pas de fil, « Annuler » à
/// la place d'« Ignorer », même remise par le brouillon.
struct ReceivedShareSheet: View {
    let entry: ShareInbox.Entry
    /// Brouillon écrit, pièces jointes lues : la conversation peut s'ouvrir.
    let onDelivered: (MessageConversation, [ShareHandoffAttachment]) -> Void
    let onFeed: (ComposerSharedContent) -> Void
    let onIgnore: () -> Void
    var isOutgoing = false

    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var session: AuthSessionViewModel
    @State private var conversations: [MessageConversation] = []
    /// Conversations archivées pour soi : proposées sous « Archivées ».
    @State private var archived: [MessageConversation] = []
    @State private var routes: [String: EncryptedConversationSurfaces.ForwardRoute] = [:]
    @State private var hasLoaded = false
    @State private var loadError: String?
    @State private var busyId: String?
    @State private var actionError: String?
    @State private var thumbnails: [UIImage] = []
    @State private var query = ""

    private var manifest: ShareInbox.Manifest { entry.manifest }
    private var currentUserId: String? {
        if case .authenticated(let user) = session.state { return user.id }
        return nil
    }

    /// Les conversations qui peuvent recevoir ce partage, et combien en sont écartées.
    private var targets: [MessageConversation] {
        conversations.filter { accepts($0) }
    }

    private var archivedTargets: [MessageConversation] {
        archived.filter { accepts($0) }
    }

    private var hiddenEncryptedCount: Int {
        (conversations + archived).filter { $0.e2eeEnabled == true && !accepts($0) }.count
    }

    /// Vidéo ou fichier trop lourd pour une conversation en clair : la note dit pourquoi il en manque.
    private var isTooHeavyForPlain: Bool { !ShareDestinationPolicy.fits(manifest, route: .plain) }

    private var destinationNote: String? {
        if isTooHeavyForPlain {
            return String(localized: "Au-delà de 10 Mo, une vidéo ou un fichier ne part que dans une conversation chiffrée.")
        }
        guard hiddenEncryptedCount > 0 else { return nil }
        return String(localized: "Les conversations pas encore passées au nouveau chiffrement ne reçoivent que du texte.")
    }

    private func accepts(_ conversation: MessageConversation) -> Bool {
        ShareDestinationPolicy.conversationAccepts(
            manifest, toEncrypted: conversation.e2eeEnabled == true,
            route: routes[conversation.id] ?? .plain
        )
    }

    private var visibleTargets: [MessageConversation] { filtered(targets) }
    private var visibleArchivedTargets: [MessageConversation] { filtered(archivedTargets) }

    private func filtered(_ list: [MessageConversation]) -> [MessageConversation] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return list }
        return list.filter {
            $0.displayTitle(excluding: currentUserId).localizedCaseInsensitiveContains(needle)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                Text(verbatim: isOutgoing
                        ? String(localized: "Choisis la conversation. Tu relis le message avant de l’envoyer.")
                        : String(localized: "Choisis où le déposer. Rien ne part sans ton accord."))
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                previewCard
                conversationsSection
                if !isOutgoing { feedSection }
                Button(role: .destructive) { onIgnore() } label: {
                    Text(isOutgoing ? LocalizedStringKey("Annuler") : LocalizedStringKey("Ignorer"))
                        .font(SQType.body.weight(.semibold))
                        .foregroundStyle(isOutgoing ? SQColor.accentInk : SQColor.dangerInk)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(busyId != nil)
                .accessibilityIdentifier("share.ignore")
            }
            .padding(SQSpace.lg)
        }
        .sqSheetBar(isOutgoing ? Text("Envoyer dans une conversation") : Text("Partage reçu"),
                    closeIdentifier: "share.close", closeLabel: "Annuler")
        .sqSheet(background: SQColor.bg)
        .presentationDetents([.large])
        .task { await load() }
        .task { thumbnails = await Self.thumbnails(for: entry) }
    }

    // MARK: Aperçu

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            if isOutgoing, let text = manifest.text, let site = SiteShareCard.parse(text) {
                // Ce qui va partir, tel que le destinataire le verra.
                SiteShareCardBubble(card: site, mine: false, onOpenSite: { _, _ in }, interactive: false)
            } else if let text = manifest.text {
                Text(verbatim: text)
                    .font(SQType.body)
                    .foregroundStyle(SQColor.label)
                    .lineLimit(6)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let raw = manifest.url, let url = URL(string: raw) {
                let host = Self.displayHost(of: url)
                Label {
                    Text(verbatim: host).font(SQType.body.weight(.medium)).foregroundStyle(SQColor.label)
                } icon: {
                    Image(systemName: "link").foregroundStyle(SQColor.accentInk)
                }
                .frame(minHeight: 44, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Lien web : \(host)"))
            }
            if manifest.imageCount > 0 {
                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: SQSpace.sm) {
                            ForEach(Array(thumbnails.enumerated()), id: \.offset) { _, image in
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 76, height: 76)
                                    .clipShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                            }
                        }
                    }
                    .accessibilityHidden(true)
                    Text("\(manifest.imageCount) image")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                }
                .accessibilityElement(children: .combine)
            }
            if let file = manifest.attachment {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: file.fileName)
                            .font(SQType.body.weight(.medium))
                            .foregroundStyle(SQColor.label)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file))
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                } icon: {
                    Image(systemName: file.kind == .video ? "film" : "doc").foregroundStyle(SQColor.ink2)
                }
                .frame(minHeight: 44, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(SQSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        .accessibilityIdentifier("share.preview")
    }

    // MARK: Conversations

    private var conversationsSection: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text("Dans une conversation")
                .sqKicker()
                .padding(.leading, SQSpace.xs)
                .accessibilityAddTraits(.isHeader)
            if let loadError {
                ErrorStateView(title: "Conversations indisponibles", message: loadError) {
                    Task { await load() }
                }
            } else if !hasLoaded {
                SQSpinner()
                    .tint(SQColor.brandRed)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, SQSpace.xl)
            } else if targets.isEmpty && archivedTargets.isEmpty {
                // Écartées parce que chiffrées en v1 : on dit pourquoi, plutôt qu'un vide.
                EmptyStateView(
                    title: String(localized: "Aucune conversation"),
                    message: destinationNote ?? String(localized: "Aucune conversation ne peut recevoir ce partage."),
                    systemImage: "bubble.left.and.bubble.right"
                )
            } else {
                if targets.count + archivedTargets.count > 6 {
                    TextField("Rechercher une conversation", text: $query)
                        .submitLabel(.search)
                        .sqHaloField()
                        .accessibilityIdentifier("share.search")
                }
                if !visibleTargets.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(visibleTargets) { target in
                            if target.id != visibleTargets.first?.id { Divider().padding(.leading, 64) }
                            row(for: target)
                        }
                    }
                    .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                }
                if !visibleArchivedTargets.isEmpty {
                    Text("Archivées")
                        .sqKicker()
                        .padding(.leading, SQSpace.xs)
                        .padding(.top, SQSpace.xs)
                        .accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) {
                        ForEach(visibleArchivedTargets) { target in
                            if target.id != visibleArchivedTargets.first?.id { Divider().padding(.leading, 64) }
                            row(for: target)
                        }
                    }
                    .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                    .accessibilityIdentifier("share.archived")
                }
                if let destinationNote {
                    Text(verbatim: destinationNote)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .padding(.horizontal, SQSpace.xs)
                        .accessibilityIdentifier("share.encryptedNote")
                }
            }
            if let actionError {
                Text(verbatim: actionError)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.dangerInk)
                    .accessibilityIdentifier("share.error")
            }
        }
    }

    private func row(for target: MessageConversation) -> some View {
        Button {
            Task { await choose(target) }
        } label: {
            HStack(spacing: SQSpace.md) {
                ConversationAvatar(conversation: target, currentUserId: currentUserId, size: 40)
                    .accessibilityHidden(true)
                Text(verbatim: target.displayTitle(excluding: currentUserId))
                    .font(SQType.rowTitle)
                    .foregroundStyle(SQColor.label)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if busyId == target.id { SQSpinner().tint(SQColor.brandRed) }
            }
            .padding(.horizontal, SQSpace.md)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busyId != nil)
    }

    // MARK: Fil

    private var feedSection: some View {
        let blocker = ShareDestinationPolicy.feedBlocker(for: manifest)
        return VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text("Dans le fil")
                .sqKicker()
                .padding(.leading, SQSpace.xs)
                .accessibilityAddTraits(.isHeader)
            Button {
                Task { await postToFeed() }
            } label: {
                HStack(spacing: SQSpace.md) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(blocker == nil ? SQColor.accentInk : SQColor.labelSecondary)
                        .frame(width: 40, height: 40)
                        .sqGlassFill(SQColor.chip, in: Circle(), interactive: false)
                        .accessibilityHidden(true)
                    Text("Publier dans le fil")
                        .font(SQType.rowTitle)
                        .foregroundStyle(blocker == nil ? SQColor.label : SQColor.labelSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, SQSpace.md)
                .frame(minHeight: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(blocker != nil || busyId != nil)
            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
            .accessibilityIdentifier("share.feed")
            if let blocker {
                Text(verbatim: Self.explanation(for: blocker))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .padding(.horizontal, SQSpace.xs)
                    .accessibilityIdentifier("share.feedBlocker")
            }
        }
    }

    // MARK: Actions

    private func load() async {
        loadError = nil
        do {
            // Mode démo : les conversations de la liste, comme l'écran Messages.
            let loaded = AppEnvironment.usesDemoData
                ? [MessageConversation].demo.inDisplayOrder()
                : try await services.messages.conversations()
            let v2Enabled = services.e2eeV2Messaging.readsEnabled && services.e2eeV2Messaging.writesEnabled
            // Les archivées se proposent aussi, sans doublon ; un échec ne retire pas la liste principale.
            let known = Set(loaded.map(\.id))
            let shelved = AppEnvironment.usesDemoData
                ? []
                : ((try? await services.messages.shelvedConversations()) ?? []).filter { !known.contains($0.id) }
            conversations = loaded
            archived = shelved
            routes = Dictionary((loaded + shelved).map { conversation -> (String, EncryptedConversationSurfaces.ForwardRoute) in
                let encrypted = conversation.e2eeEnabled == true
                return (conversation.id, EncryptedConversationSurfaces.forwardRoute(
                    toEncrypted: encrypted,
                    targetIsV2: encrypted && EncryptedConversationSurfaces.isV2(conversation),
                    v2Enabled: v2Enabled
                ))
            }, uniquingKeysWith: { first, _ in first })
            hasLoaded = true
        } catch {
            loadError = error.userFacingMessage
        }
    }

    private func choose(_ target: MessageConversation) async {
        guard busyId == nil else { return }
        busyId = target.id
        actionError = nil
        do {
            let attachments = try await Self.attachments(of: entry)
            let composed = manifest.composedText
            if !composed.isEmpty {
                let scope = LocalAccountScope.currentOwnerScopeId
                let existing = await MessageDraftStore.shared.text(conversationId: target.id, ownerScopeId: scope)
                try await MessageDraftStore.shared.save(
                    Self.mergedDraft(existing: existing, shared: composed),
                    conversationId: target.id, ownerScopeId: scope
                )
            }
            onDelivered(target, attachments)
        } catch {
            actionError = String(localized: "Impossible de lire ce partage. Réessaie.")
            busyId = nil
            Haptics.error()
        }
    }

    private func postToFeed() async {
        guard busyId == nil, ShareDestinationPolicy.feedBlocker(for: manifest) == nil else { return }
        busyId = "feed"
        actionError = nil
        do {
            let image = try await Self.attachments(of: entry).first { $0.kind == .image }
            onFeed(ComposerSharedContent(text: manifest.composedText, imageData: image?.data))
        } catch {
            actionError = String(localized: "Impossible de lire ce partage. Réessaie.")
            busyId = nil
            Haptics.error()
        }
    }

    // MARK: Logique pure et lectures

    /// Le texte partagé après le brouillon déjà là, sans l'écraser.
    nonisolated static func mergedDraft(existing: String?, shared: String) -> String {
        guard let existing, !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return shared }
        if existing.contains(shared) { return existing }
        return existing + "\n" + shared
    }

    static func explanation(for blocker: ShareDestinationPolicy.FeedBlocker) -> String {
        switch blocker {
        case .videoOrFile: return String(localized: "Une publication ne porte ni vidéo ni fichier.")
        case .severalImages: return String(localized: "Une publication ne porte qu’une seule photo.")
        }
    }

    static func displayHost(of url: URL) -> String {
        let host = url.host ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func attachments(of entry: ShareInbox.Entry) async throws -> [ShareHandoffAttachment] {
        try await Task.detached(priority: .userInitiated) {
            try entry.manifest.items.map {
                ShareHandoffAttachment(data: try entry.data(for: $0), fileName: $0.fileName, uti: $0.uti, kind: $0.kind)
            }
        }.value
    }

    /// Vignettes décodées depuis les fichiers, à la taille voulue.
    private static func thumbnails(for entry: ShareInbox.Entry) async -> [UIImage] {
        await Task.detached(priority: .userInitiated) {
            entry.manifest.items.filter { $0.kind == .image }.compactMap { item -> UIImage? in
                guard let source = CGImageSourceCreateWithURL(entry.fileURL(for: item) as CFURL, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 240,
                ]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
            }
        }.value
    }
}

// MARK: Envoi d'un site dans une conversation (P2-47)

/// Texte de site à envoyer, prêt pour le sélecteur de conversation.
struct SiteShareDraft: Identifiable, Equatable {
    let id = UUID()
    let text: String
}

private struct SiteSharePickerModifier: ViewModifier {
    @Binding var draft: SiteShareDraft?
    /// Appelé une fois la conversation choisie : la fiche d'où part le site se ferme.
    let onDelivered: () -> Void
    @EnvironmentObject private var router: AppRouter

    func body(content: Content) -> some View {
        content.sqPresent(item: $draft) { draft in
            ReceivedShareSheet(
                // Un dépôt sans fichier : seul le texte compte, le dossier n'est jamais lu.
                entry: ShareInbox.Entry(
                    manifest: ShareInbox.Manifest(id: draft.id.uuidString, createdAt: Date(), text: draft.text, url: nil, items: []),
                    directory: FileManager.default.temporaryDirectory
                ),
                onDelivered: { conversation, _ in
                    // Le texte est déjà dans le brouillon de la conversation : elle s'ouvre,
                    // l'utilisateur relit et envoie lui-même.
                    self.draft = nil
                    router.pendingShare = ShareHandoff(conversationId: conversation.id, attachments: [])
                    router.route(toConversation: conversation.id)
                    onDelivered()
                },
                onFeed: { _ in },
                onIgnore: { self.draft = nil },
                isOutgoing: true
            )
        }
    }
}

extension View {
    /// Présente le sélecteur de conversation d'un site à envoyer (P2-47). Le texte
    /// arrive prérempli dans le compositeur de la conversation choisie, chiffrée
    /// comprise : c'est du texte.
    func siteSharePicker(_ draft: Binding<SiteShareDraft?>, onDelivered: @escaping () -> Void) -> some View {
        modifier(SiteSharePickerModifier(draft: draft, onDelivered: onDelivered))
    }
}
