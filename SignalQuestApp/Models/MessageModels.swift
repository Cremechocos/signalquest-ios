import Foundation
import os

struct ConversationsResponse: Decodable {
    let conversations: [MessageConversation]
    let hasMore: Bool?
    let nextCursor: String?
    /// Nombre maximal de conversations épinglées par compte (P2-46, clé
    /// additive) ; lue de façon tolérante, `nil` si le serveur ne la sert pas.
    let pinLimit: Int?
    /// Archivées sans avoir quitté : nombre et non-lues, servis avec la liste par
    /// défaut seulement. Absent sur un serveur qui ne propose pas l'archivage.
    let shelvedSummary: ShelvedSummary?
    /// Demandes de message en attente (DM-REQ-1), servies avec la liste par défaut
    /// seulement. Absent sur un serveur qui ne propose pas les demandes.
    let requestsSummary: MessageRequestsSummary?
    /// Conversations non lues de toute la liste, comptées par le serveur avec la règle de
    /// `isUnread` ; servi avec la première page seulement, `nil` s'il manque ou ne se lit pas.
    let unreadCount: Int?

    private enum CodingKeys: String, CodingKey {
        case conversations, hasMore, nextCursor, pinLimit, shelvedSummary, requestsSummary, listSummary
    }

    private struct ListSummary: Decodable { let unreadCount: Int }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // IOS-018 : clé exigée (sans elle, une erreur vaut mieux qu'une boîte vide à
        // tort), puis élément par élément : une conversation mal formée ne vide plus la liste.
        guard c.contains(.conversations) else {
            throw DecodingError.keyNotFound(
                CodingKeys.conversations, .init(codingPath: c.codingPath, debugDescription: "conversations")
            )
        }
        conversations = c.decodeLossyArray([MessageConversation].self, forKey: .conversations)
        hasMore = try? c.decodeIfPresent(Bool.self, forKey: .hasMore)
        nextCursor = try? c.decodeIfPresent(String.self, forKey: .nextCursor)
        pinLimit = (try? c.decodeIfPresent(Int.self, forKey: .pinLimit))
            ?? (try? c.decodeIfPresent(String.self, forKey: .pinLimit)).flatMap { $0.flatMap(Int.init) }
        shelvedSummary = (try? c.decodeIfPresent(ShelvedSummary.self, forKey: .shelvedSummary)) ?? nil
        requestsSummary = (try? c.decodeIfPresent(MessageRequestsSummary.self, forKey: .requestsSummary)) ?? nil
        let summary = (try? c.decodeIfPresent(ListSummary.self, forKey: .listSummary)) ?? nil
        unreadCount = summary.flatMap { $0.unreadCount >= 0 ? $0.unreadCount : nil }
    }
}

/// `{count, unreadCount}` de la ligne « Archivées ». Une valeur manquante vaut 0 ;
/// seule la présence de la clé dit que le serveur sait archiver.
struct ShelvedSummary: Decodable, Equatable, Sendable {
    let count: Int
    let unreadCount: Int

    private enum CodingKeys: String, CodingKey { case count, unreadCount }

    init(count: Int, unreadCount: Int) {
        self.count = max(0, count)
        self.unreadCount = max(0, unreadCount)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        count = max(0, (try? c.decodeIfPresent(Int.self, forKey: .count)) ?? 0)
        unreadCount = max(0, (try? c.decodeIfPresent(Int.self, forKey: .unreadCount)) ?? 0)
    }
}

// MARK: - Demandes de message (DM-REQ-1)

/// `{count, unreadCount}` de la ligne « Demandes de message ». Comme `ShelvedSummary`,
/// seule la présence de la clé dit que le serveur propose les demandes.
struct MessageRequestsSummary: Decodable, Equatable, Sendable {
    let count: Int
    let unreadCount: Int

    private enum CodingKeys: String, CodingKey { case count, unreadCount }

    init(count: Int, unreadCount: Int) {
        self.count = max(0, count)
        self.unreadCount = max(0, unreadCount)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        count = max(0, (try? c.decodeIfPresent(Int.self, forKey: .count)) ?? 0)
        unreadCount = max(0, (try? c.decodeIfPresent(Int.self, forKey: .unreadCount)) ?? 0)
    }
}

/// Palier de réputation (REP-1) de l'expéditeur d'une demande. Une valeur inconnue
/// n'affiche aucune pastille plutôt qu'un texte inventé.
enum MessageRequestTier: String, Equatable, Sendable {
    case new, member, contributor, trusted

    var label: String {
        switch self {
        case .new: return String(localized: "Nouveau")
        case .member: return String(localized: "Membre")
        case .contributor: return String(localized: "Contributeur")
        case .trusted: return String(localized: "Confiance")
        }
    }
}

/// L'expéditeur d'une demande reçue : pseudo, avatar et palier. Jamais d'e-mail.
struct MessageRequestSender: Codable, Equatable, Sendable {
    let id: String
    let handle: String?
    let name: String?
    let avatarUrl: URL?
    /// Chaîne du palier REP-1 (`new`, `member`, `contributor`, `trusted`), absente sans palier.
    let reputation: String?

    var tier: MessageRequestTier? { reputation.flatMap(MessageRequestTier.init(rawValue:)) }

    var displayName: String { MemberIdentity.displayName(name, handle: handle) }

    init(id: String, handle: String?, name: String?, avatarUrl: URL?, reputation: String?) {
        self.id = id
        self.handle = handle
        self.name = name
        self.avatarUrl = avatarUrl
        self.reputation = reputation
    }

    private enum CodingKeys: String, CodingKey { case id, handle, name, avatarUrl, reputation }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        handle = c.decodeFlexibleString(forKey: .handle)
        name = c.decodeFlexibleString(forKey: .name)
        avatarUrl = c.decodeLossyURL(forKey: .avatarUrl)
        reputation = c.decodeFlexibleString(forKey: .reputation)
    }
}

/// Blocage d'un tête-à-tête : posé par moi, par l'autre, ou par les deux. Servi par la liste et
/// le détail d'une conversation (`blockedByMe`, `blockedMe`), et par `details.block` d'un refus.
struct ConversationBlock: Equatable, Sendable {
    var byMe = false
    var byContact = false

    /// Code d'un refus dû à un blocage (`APIError`), suivi de la valeur de `details.block`.
    static let codePrefix = "FORBIDDEN.BLOCK."

    init(byMe: Bool = false, byContact: Bool = false) {
        self.byMe = byMe
        self.byContact = byContact
    }

    /// `details.block` d'un 403 (signalquest#2102) : `by_me` ou `by_contact`, rien d'autre.
    init?(refusalDetails details: [String: JSONValue]?) {
        guard case .string(let side)? = details?["block"] else { return nil }
        self.init(refusalCode: Self.codePrefix + side)
    }

    init?(refusalCode code: String?) {
        switch code {
        case Self.codePrefix + "by_me": self.init(byMe: true)
        case Self.codePrefix + "by_contact": self.init(byContact: true)
        default: return nil
        }
    }

    var refusalCode: String { Self.codePrefix + (byMe ? "by_me" : "by_contact") }

    var isActive: Bool { byMe || byContact }

    /// Mon blocage d'abord : c'est le seul que je peux lever.
    var title: String {
        byMe ? String(localized: "Tu as bloqué ce contact") : String(localized: "Ce contact t’a bloqué")
    }

    var detail: String {
        byMe
            ? String(localized: "Pour lui écrire ou l’appeler, débloque ce contact.")
            : String(localized: "Tu ne peux plus lui écrire ni l’appeler.")
    }

    /// Une seule phrase d'erreur, pour un appel ou un envoi refusé.
    var message: String { "\(title). \(detail)" }
}

/// Le bloc `request` d'une conversation (contrat DM-REQ-1, §7). `role` distingue les deux
/// côtés : le destinataire voit `id`, `createdAt` et l'expéditeur ; l'expéditeur voit
/// `remaining` (1 : le premier message n'est pas parti, 0 : « Demande envoyée »). Pour
/// l'expéditeur, `status` reste `pending` même après un refus (le refus est invisible).
struct MessageRequest: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable { case sender, recipient }

    let role: Role
    let status: String
    let id: String?
    let createdAt: Date?
    let remaining: Int?
    let sender: MessageRequestSender?

    init(role: Role, status: String = "pending", id: String? = nil, createdAt: Date? = nil,
         remaining: Int? = nil, sender: MessageRequestSender? = nil) {
        self.role = role
        self.status = status
        self.id = id
        self.createdAt = createdAt
        self.remaining = remaining
        self.sender = sender
    }

    private enum CodingKeys: String, CodingKey { case role, status, id, createdAt, remaining, sender }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Un rôle inconnu n'est pas une demande que cette version sache afficher.
        role = try c.decode(Role.self, forKey: .role)
        status = c.decodeFlexibleString(forKey: .status) ?? "pending"
        id = c.decodeFlexibleString(forKey: .id)
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? nil
        remaining = (try? c.decodeIfPresent(Int.self, forKey: .remaining))
            ?? (try? c.decodeIfPresent(String.self, forKey: .remaining)).flatMap { $0.flatMap(Int.init) }
        sender = (try? c.decodeIfPresent(MessageRequestSender.self, forKey: .sender)) ?? nil
    }

    /// Demande reçue qui attend ma décision : la conversation s'ouvre en aperçu.
    var isIncomingPending: Bool { role == .recipient && status == "pending" }

    /// Demande envoyée dont le premier message est parti : « Demande envoyée » remplace le compositeur.
    var locksSenderComposer: Bool { role == .sender && (remaining ?? 0) <= 0 }

    /// Demande envoyée dont le premier message n'est pas encore parti : le rappel s'affiche.
    var remindsSender: Bool { role == .sender && (remaining ?? 0) >= 1 }

    /// Après l'envoi du premier message (ou un 403 `MESSAGE_REQUEST_PENDING`) : plus rien à envoyer.
    static let senderSent = MessageRequest(role: .sender, status: "pending", remaining: 0)
}

/// Les changements d'état d'une demande connus hors de la conversation ouverte : le reçu d'un
/// envoi v1 en porte un (`{message, request}`), et la conversation ouverte le lit ici.
enum MessageRequestEvents {
    static let didChange = Notification.Name("SignalQuest.MessageRequestDidChange")
    static let conversationIdKey = "conversationId"
    static let requestKey = "request"

    /// Le dernier état annoncé par conversation, pour la conversation qui s'ouvre juste après la
    /// création (l'événement part avant qu'elle n'écoute). Court : une valeur plus vieille ne sert plus.
    private static let recent = OSAllocatedUnfairLock<[String: (request: MessageRequest, at: Date)]>(initialState: [:])
    static let recentLifetime: TimeInterval = 60

    static func recentRequest(conversationId: String, now: Date = Date()) -> MessageRequest? {
        recent.withLock { entries in
            guard let entry = entries[conversationId], now.timeIntervalSince(entry.at) <= recentLifetime else {
                entries[conversationId] = nil
                return nil
            }
            return entry.request
        }
    }

    static func post(conversationId: String, request: MessageRequest) {
        recent.withLock { $0[conversationId] = (request, Date()) }
        NotificationCenter.default.post(
            name: didChange, object: nil,
            userInfo: [conversationIdKey: conversationId, requestKey: request]
        )
    }

    static func request(in notification: Notification, conversationId: String) -> MessageRequest? {
        guard notification.userInfo?[conversationIdKey] as? String == conversationId else { return nil }
        return notification.userInfo?[requestKey] as? MessageRequest
    }
}

extension E2EEV2MessageRequestBlock {
    /// L'état de demande côté expéditeur que porte un reçu v2 (`role: sender`, `status: pending`).
    var messageRequest: MessageRequest {
        MessageRequest(role: .sender, status: "pending", remaining: remaining)
    }
}

/// Plafond quotidien de demandes atteint (429 `MESSAGE_REQUEST_LIMIT`, contrat §3) : un compte
/// récent ouvre au plus 5 demandes par jour. `until` est la fin de la fenêtre (`details.until`
/// en v2, `Retry-After` en v1) ; le texte, lui, ne dépend pas de l'heure.
struct MessageRequestLimitError: Error, LocalizedError, Equatable {
    let until: Date?

    static let code = "MESSAGE_REQUEST_LIMIT"
    static let pendingCode = "MESSAGE_REQUEST_PENDING"

    var errorDescription: String? {
        String(localized: "Un compte récent peut envoyer 5 demandes de message par jour. Tu pourras écrire demain, ou dès maintenant si la personne t’ajoute en ami.")
    }

    /// 429 `MESSAGE_REQUEST_LIMIT` d'une route v2 : `details.until` (date ISO 8601).
    init(failure: E2EEV2TransportFailure) {
        if case .string(let text)? = failure.details?["until"] {
            until = SQDateParsing.parse(text)
        } else {
            until = nil
        }
    }

    /// 429 `MESSAGE_REQUEST_LIMIT` d'une route v1 : seul `Retry-After` (secondes) est retenu.
    init(retryAfter: Int?, now: Date = Date()) {
        until = retryAfter.map { now.addingTimeInterval(TimeInterval(max(0, $0))) }
    }

    init(until: Date?) { self.until = until }

    static func isLimit(_ failure: E2EEV2TransportFailure) -> Bool {
        failure.statusCode == 429 && failure.code == code
    }

    static func isPending(_ failure: E2EEV2TransportFailure) -> Bool {
        failure.statusCode == 403 && failure.code == pendingCode
    }
}

extension Error {
    /// Le plafond quotidien de demandes, v1 (`APIError`) ou déjà converti (v2).
    var messageRequestLimit: MessageRequestLimitError? {
        if let limit = self as? MessageRequestLimitError { return limit }
        if let api = self as? APIError, case .http(let status, let code, _, _, let retryAfter) = api,
           status == 429, code == MessageRequestLimitError.code {
            return MessageRequestLimitError(retryAfter: retryAfter)
        }
        return nil
    }

    /// 403 `MESSAGE_REQUEST_PENDING` d'une route v1 : la demande n'est pas encore acceptée.
    var isMessageRequestPending: Bool {
        if let api = self as? APIError, case .http(let status, let code, _, _, _) = api {
            return status == 403 && code == MessageRequestLimitError.pendingCode
        }
        return false
    }
}

/// La liste des conversations et la limite d'épinglage servie avec elle.
struct ConversationList: Sendable {
    let conversations: [MessageConversation]
    let pinLimit: Int?
    /// Page suivante disponible côté serveur (B01) : `nextCursor` la désigne.
    var hasMore = false
    var nextCursor: String? = nil
    /// Présent seulement quand le serveur sait archiver une conversation.
    var shelvedSummary: ShelvedSummary? = nil
    /// Présent seulement quand le serveur propose les demandes de message (DM-REQ-1).
    var requestsSummary: MessageRequestsSummary? = nil
    /// Conversations non lues de toute la liste (première page seulement).
    var unreadCount: Int? = nil
}

struct MessageConversation: Decodable, Identifiable, Equatable {
    let id: String
    var title: String?
    let isGroup: Bool
    let e2eeEnabled: Bool?
    let groupPhotoUrl: URL?
    let createdAt: Date?
    let updatedAt: Date?
    let lastMessageAt: Date?
    let lastReadAt: Date?
    let pinnedAt: Date?
    var participants: [ConversationParticipant]
    let lastMessage: MessageItem?
    /// L'autre participant d'un tête-à-tête, archivé ou non (clé additive du
    /// serveur, A3c) ; `participants` cache un participant qui a archivé.
    var directPeerUserId: String? = nil
    /// État v2 de la liste (lot serveur A7) : `null` en v1. Le dernier message
    /// v2 et le nombre de non-lus, sans contenu ; lu de façon tolérante.
    var e2eeV2: E2EEV2ConversationListState? = nil
    /// Sourdine (#354, clés additives de la liste) : plus de notification
    /// push. `mentionsMuted` coupe aussi les mentions, en v1 seulement : en v2,
    /// le serveur ne voit pas les mentions et une conversation coupée l'est en entier.
    var muted = false
    var mentionsMuted = false
    /// Protégée par Face ID, réglé sur un des appareils du membre (clé additive de la liste et
    /// du détail) ; `nil` si le serveur ne la sert pas.
    var requireBiometric: Bool? = nil
    /// Archivée pour soi, sans avoir quitté (clé additive de la liste).
    var shelved = false
    var shelvedAt: Date? = nil
    /// Demande de message (DM-REQ-1) : servie seulement aux clients qui déclarent
    /// `message_requests_v1`, et absente quand la conversation n'en est pas une.
    var request: MessageRequest? = nil
    /// Blocage du tête-à-tête (clés additives de la liste et du détail) ; jamais dans un groupe.
    var block = ConversationBlock()
    /// Numéro de la première époque marquée (E2EE-AUTO §7.2, révision 13), lu de
    /// façon tolérante : servi avec `e2eeAuto: true` seulement, en chaîne décimale
    /// canonique. Une paire fautive est ignorée pour cette conversation seule.
    var firstAutoEpochNumber: Int? = nil
    /// Protocole servi (1 = v1, 2 = v2), lu de façon tolérante : un appareil neuf
    /// n'a pas encore l'état local d'une conversation déjà passée en v2.
    var e2eeProtocolVersion: Int? = nil

    /// Membres v1 d'une genèse de migration (§14.2, v0.4.20) : dans un
    /// tête-à-tête, les deux participants même archivés ; dans un groupe, les
    /// participants non archivés.
    var migrationMemberIds: [String] {
        var ids = participants.map(\.userId)
        if !isGroup, let directPeerUserId, !ids.contains(directPeerUserId) { ids.append(directPeerUserId) }
        return ids
    }

    var displayTitle: String {
        displayTitle(excluding: nil)
    }

    /// Titre d'affichage en EXCLUANT l'utilisateur courant : une conversation 1:1
    /// montre le nom de l'autre, un groupe sans titre montre les noms des autres
    /// participants — jamais le sien.
    func displayTitle(excluding currentUserId: String?) -> String {
        if let title, !title.trimmingCharacters(in: .whitespaces).isEmpty { return title }
        let others = participants
            .filter { currentUserId == nil || $0.userId != currentUserId }
            .map(\.user.displayName)
            .filter { !$0.isEmpty }
        // Tête-à-tête dont l'autre a supprimé la conversation : il n'est plus dans
        // `participants`, le repli sur les noms rendrait le nom du membre lui-même.
        if others.isEmpty, !isGroup, currentUserId != nil, !participants.isEmpty {
            return String(localized: "Conversation avec un ancien membre")
        }
        let names = others.isEmpty
            ? participants.map(\.user.displayName).filter { !$0.isEmpty }
            : others
        return names.joined(separator: ", ")
    }

    /// Avatar d'affichage : la photo du groupe, sinon celle du premier autre
    /// participant — jamais la sienne quand on connaît le compte courant (IOS-011).
    func displayAvatarURL(excluding currentUserId: String?) -> URL? {
        if let groupPhotoUrl { return groupPhotoUrl }
        let other = participants.first { currentUserId == nil || $0.userId != currentUserId }
        // Jamais sa propre photo quand l'autre membre n'est plus listé.
        return (other ?? (currentUserId == nil ? participants.first : nil))?.user.avatarUrl
    }

    /// La présence des autres membres ; en groupe, la plus disponible. Le serveur liste aussi le compte
    /// courant : sans l'écarter, tout le monde paraissait en ligne dès qu'on l'était soi-même.
    func otherPresence(excluding currentUserId: String?, now: Date = Date()) -> SocialPresenceStatus? {
        guard let currentUserId else { return nil }
        let shown = participants.filter { $0.userId != currentUserId }.compactMap { $0.presence?.shownStatus(now: now) }
        return [.online, .away, .dnd].first(where: shown.contains)
    }

    /// Le tête-à-tête avec ce membre.
    func isDirect(with userId: String) -> Bool {
        !isGroup && (directPeerUserId == userId || participants.contains { $0.userId == userId })
    }

    /// Badges de l'INTERLOCUTEUR, en tête-à-tête seulement.
    ///
    /// Dans un groupe, empiler les badges de tous les participants à côté du nom
    /// du groupe ne dirait rien de personne — et un groupe porte souvent son
    /// propre titre, sans rapport avec ses membres.
    func otherParticipantBadges(excluding currentUserId: String?) -> [SocialUserBadge] {
        guard !isGroup else { return [] }
        let others = participants.filter { currentUserId == nil || $0.userId != currentUserId }
        guard others.count == 1, let other = others.first else { return [] }
        return other.user.badges
    }

    enum CodingKeys: String, CodingKey {
        case id, title, isGroup, e2eeEnabled, groupPhotoUrl, createdAt, updatedAt, lastMessageAt, lastReadAt, pinnedAt, participants, lastMessage
        case directPeerUserId, e2eeV2, muted, mentionsMuted, shelved, shelvedAt, request
        case blockedByMe, blockedMe
        case e2eeAuto, firstAutoEpochNumber, e2eeProtocolVersion, requireBiometric
    }

    init(
        id: String,
        title: String?,
        isGroup: Bool,
        e2eeEnabled: Bool?,
        groupPhotoUrl: URL?,
        createdAt: Date?,
        updatedAt: Date?,
        lastMessageAt: Date?,
        lastReadAt: Date?,
        pinnedAt: Date?,
        participants: [ConversationParticipant],
        lastMessage: MessageItem?,
        directPeerUserId: String? = nil,
        e2eeV2: E2EEV2ConversationListState? = nil
    ) {
        self.id = id
        self.title = title
        self.isGroup = isGroup
        self.e2eeEnabled = e2eeEnabled
        self.groupPhotoUrl = groupPhotoUrl
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastMessageAt = lastMessageAt
        self.lastReadAt = lastReadAt
        self.pinnedAt = pinnedAt
        self.participants = participants
        self.lastMessage = lastMessage
        self.directPeerUserId = directPeerUserId
        self.e2eeV2 = e2eeV2
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        title = c.decodeFlexibleString(forKey: .title)
        isGroup = (try? c.decode(Bool.self, forKey: .isGroup)) ?? false
        e2eeEnabled = try c.decodeIfPresent(Bool.self, forKey: .e2eeEnabled)
        groupPhotoUrl = c.decodeLossyURL(forKey: .groupPhotoUrl)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        lastMessageAt = try c.decodeIfPresent(Date.self, forKey: .lastMessageAt)
        lastReadAt = try c.decodeIfPresent(Date.self, forKey: .lastReadAt)
        pinnedAt = try c.decodeIfPresent(Date.self, forKey: .pinnedAt)
        participants = c.decodeLossyArray([ConversationParticipant].self, forKey: .participants)
        lastMessage = try c.decodeIfPresent(MessageItem.self, forKey: .lastMessage)
        directPeerUserId = try? c.decodeIfPresent(String.self, forKey: .directPeerUserId)
        e2eeV2 = try? c.decodeIfPresent(E2EEV2ConversationListState.self, forKey: .e2eeV2)
        muted = ((try? c.decodeIfPresent(Bool.self, forKey: .muted)) ?? nil) ?? false
        mentionsMuted = ((try? c.decodeIfPresent(Bool.self, forKey: .mentionsMuted)) ?? nil) ?? false
        shelvedAt = (try? c.decodeIfPresent(Date.self, forKey: .shelvedAt)) ?? nil
        shelved = ((try? c.decodeIfPresent(Bool.self, forKey: .shelved)) ?? nil) ?? (shelvedAt != nil)
        // Lecture tolérante : une demande illisible vaut « pas de demande ».
        request = (try? c.decodeIfPresent(MessageRequest.self, forKey: .request)) ?? nil
        if !isGroup {
            block = ConversationBlock(
                byMe: ((try? c.decodeIfPresent(Bool.self, forKey: .blockedByMe)) ?? nil) ?? false,
                byContact: ((try? c.decodeIfPresent(Bool.self, forKey: .blockedMe)) ?? nil) ?? false
            )
        }
        e2eeProtocolVersion = (try? c.decodeIfPresent(Int.self, forKey: .e2eeProtocolVersion)) ?? nil
        requireBiometric = (try? c.decodeIfPresent(Bool.self, forKey: .requireBiometric)) ?? nil
        let e2eeAuto = (try? c.decodeIfPresent(Bool.self, forKey: .e2eeAuto)) ?? nil
        let first = (try? c.decodeIfPresent(String.self, forKey: .firstAutoEpochNumber)) ?? nil
        if e2eeAuto == true, let first, let number = E2EEAutoLog.decimal(first, in: 1...E2EEV2Canonical.maxSafeInteger) {
            firstAutoEpochNumber = Int(number)
        }
    }
}

struct ConversationParticipant: Decodable, Equatable, Identifiable {
    var id: String { userId }
    let userId: String
    let role: String?
    let joinedAt: Date?
    let lastReadAt: Date?
    let user: MessageUser
    let presence: SocialPresence?
}

/// Nom et membres d'un groupe changés dans le fil ouvert (réglages, ou lecture après la ligne d'un
/// autre admin). Ils cèdent dès que la liste rend autre chose que ce qu'elle rendait : plus fraîche,
/// elle fait foi, et tout le reste (blocage, demande, dernière lecture) vient toujours d'elle.
struct ConversationGroupChange: Equatable {
    private let listedTitle: String?
    private let listedParticipants: [ConversationParticipant]
    private let title: String?
    private let participants: [ConversationParticipant]

    init(from listed: MessageConversation, title: String?, participants: [ConversationParticipant]) {
        (listedTitle, listedParticipants) = (listed.title, listed.participants)
        (self.title, self.participants) = (title, participants)
    }

    func applied(to listed: MessageConversation) -> MessageConversation? {
        guard listed.title == listedTitle, listed.participants == listedParticipants else { return nil }
        var changed = listed
        changed.title = title
        changed.participants = participants
        return changed
    }
}

struct MessageUser: Decodable, Identifiable, Equatable {
    let id: String
    let name: String?
    /// Nom d'utilisateur, servi à côté du nom depuis l'identité membre v1 (13/11).
    let handle: String?
    let email: String
    let avatarUrl: URL?
    /// Badges sociaux : ceux accordés par l'équipe, plus celui dérivé de
    /// l'abonnement actif. Même contrat que `SocialFeedAuthor.badges`.
    let badges: [SocialUserBadge]

    /// Nom affiché, sinon @nom d'utilisateur ; `nil` quand rien n'est connu, pour
    /// l'appelant qui choisit sa formule. Jamais l'e-mail, même tronqué : il apparaîtrait
    /// dans la liste, l'en-tête et les Récents de CallKit.
    var knownName: String? { MemberIdentity.name(name, handle: handle) }

    /// Le nom lu partout : `knownName`, sinon « Quelqu'un ».
    var displayName: String { knownName ?? MemberIdentity.someone }

    enum CodingKeys: String, CodingKey { case id, name, handle, email, avatarUrl, badges }

    init(id: String, name: String?, handle: String? = nil, email: String, avatarUrl: URL?, badges: [SocialUserBadge] = []) {
        self.id = id
        self.name = name
        self.handle = handle
        self.email = email
        self.avatarUrl = avatarUrl
        self.badges = badges
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = c.decodeFlexibleString(forKey: .name)
        handle = c.decodeFlexibleString(forKey: .handle)
        email = c.decodeFlexibleString(forKey: .email) ?? ""
        avatarUrl = c.decodeLossyURL(forKey: .avatarUrl)
        badges = c.decodeLossyArray([SocialUserBadge].self, forKey: .badges)
    }
}

struct MessageSearchUser: Decodable, Identifiable, Equatable {
    let id: String
    let name: String?
    let handle: String?
    let email: String
    let avatarUrl: URL?
    let isFriend: Bool?
    let hasPendingRequest: Bool?
    let blockedByMe: Bool?
    let blockedMe: Bool?

    /// Jamais dérivé de l'e-mail : l'adresse d'un autre membre ne doit pas
    /// s'afficher, même tronquée (SOC-09).
    var displayName: String { MemberIdentity.displayName(name, handle: handle) }

    /// Ce qu'on montre sous le nom dans une recherche : le @pseudo, jamais l'e-mail. Sans nom
    /// affiché, le titre est déjà « @pseudo » (identité v1) : pas de seconde ligne identique.
    var publicSubtitle: String? {
        guard MemberIdentity.name(name, handle: nil) != nil else { return nil }
        return MemberIdentity.name(nil, handle: handle)
    }

    enum CodingKeys: String, CodingKey { case id, name, handle, email, avatarUrl, isFriend, hasPendingRequest, blockedByMe, blockedMe }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = c.decodeFlexibleString(forKey: .name)
        handle = c.decodeFlexibleString(forKey: .handle)
        email = c.decodeFlexibleString(forKey: .email) ?? ""
        avatarUrl = c.decodeLossyURL(forKey: .avatarUrl)
        isFriend = try c.decodeIfPresent(Bool.self, forKey: .isFriend)
        hasPendingRequest = try c.decodeIfPresent(Bool.self, forKey: .hasPendingRequest)
        blockedByMe = try c.decodeIfPresent(Bool.self, forKey: .blockedByMe)
        blockedMe = try c.decodeIfPresent(Bool.self, forKey: .blockedMe)
    }
}

struct CreateConversationRequest: Encodable {
    let participantIds: [String]
    let title: String?
    let e2ee: Bool
}

struct CreateConversationResponse: Codable, Equatable {
    let conversationId: String
    let reused: Bool?
    let e2eePendingUserIds: [String]?
    /// Demande de message ouverte par cette création (DM-REQ-1), pour un client qui
    /// déclare `message_requests_v1` ; absente sinon.
    let request: MessageRequest?

    private enum CodingKeys: String, CodingKey { case conversationId, reused, e2eePendingUserIds, request }

    init(conversationId: String, reused: Bool? = nil, e2eePendingUserIds: [String]? = nil, request: MessageRequest? = nil) {
        self.conversationId = conversationId
        self.reused = reused
        self.e2eePendingUserIds = e2eePendingUserIds
        self.request = request
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conversationId = try c.decode(String.self, forKey: .conversationId)
        reused = try c.decodeIfPresent(Bool.self, forKey: .reused)
        e2eePendingUserIds = try c.decodeIfPresent([String].self, forKey: .e2eePendingUserIds)
        // Une demande illisible ne fait pas échouer une conversation déjà créée.
        request = (try? c.decodeIfPresent(MessageRequest.self, forKey: .request)) ?? nil
    }
}

// MARK: - Partage live

/// Participant résumé inclus par les lectures de session live. Les réponses de
/// mutation ne le renvoient pas toujours : il reste donc optionnel dans
/// `LiveShareSession` et l'interface sait retomber sur les participants de la
/// conversation.
struct LiveShareUser: Codable, Equatable, Sendable {
    let id: String
    let name: String?
}

/// Données réseau qu'iOS est autorisé à lire. CoreTelephony expose la techno et
/// parfois le PLMN/opérateur, mais pas les niveaux RSRP/RSRQ/SINR : ces champs
/// restent optionnels pour décoder les sessions produites par Android.
struct LiveShareRadio: Codable, Equatable, Sendable {
    let connectionType: String?
    let technology: String?
    let operatorName: String?
    let operatorKey: String?
    let mcc: Int?
    let mnc: Int?
    let observedPlmn: String?
    let simPlmn: String?
    let simOperatorName: String?
    let marketCode: String?
    let isRoaming: Bool?
    let networkIdentitySource: String?
    let band: Int?
    let rsrp: Int?
    let rsrq: Int?
    let snr: Int?

    init(
        connectionType: String? = nil,
        technology: String? = nil,
        operatorName: String? = nil,
        operatorKey: String? = nil,
        mcc: Int? = nil,
        mnc: Int? = nil,
        observedPlmn: String? = nil,
        simPlmn: String? = nil,
        simOperatorName: String? = nil,
        marketCode: String? = nil,
        isRoaming: Bool? = nil,
        networkIdentitySource: String? = nil,
        band: Int? = nil,
        rsrp: Int? = nil,
        rsrq: Int? = nil,
        snr: Int? = nil
    ) {
        self.connectionType = connectionType
        self.technology = technology
        self.operatorName = operatorName
        self.operatorKey = operatorKey
        self.mcc = mcc
        self.mnc = mnc
        self.observedPlmn = observedPlmn
        self.simPlmn = simPlmn
        self.simOperatorName = simOperatorName
        self.marketCode = marketCode
        self.isRoaming = isRoaming
        self.networkIdentitySource = networkIdentitySource
        self.band = band
        self.rsrp = rsrp
        self.rsrq = rsrq
        self.snr = snr
    }

    enum CodingKeys: String, CodingKey {
        case connectionType, technology, operatorKey, mcc, mnc, observedPlmn, simPlmn
        case simOperatorName, marketCode, isRoaming, networkIdentitySource
        case band, rsrp, rsrq, snr
        case operatorName = "operator"
    }

    var displayOperatorName: String? {
        if let operatorName = operatorName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !operatorName.isEmpty {
            return operatorName
        }
        if let simOperatorName = simOperatorName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !simOperatorName.isEmpty {
            return "SIM \(simOperatorName)"
        }
        return nil
    }
}

struct LiveShareLocation: Codable, Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let accuracy: Double?
    let altitude: Double?
    let speed: Double?
    let heading: Double?
}

struct LiveSharePayload: Codable, Equatable, Sendable {
    let radio: LiveShareRadio?
    let location: LiveShareLocation?
    let at: String?
}

/// Une session active ne prouve pas que sa dernière position est encore actuelle.
/// `at` décrit la capture GPS, tandis que `lastUpdateAt` peut décrire une mise à
/// jour radio ou serveur : il ne peut donc pas rafraîchir une ancienne position.
enum LiveShareLocationFreshness {
    static let maximumAge: TimeInterval = 30

    static func observedAt(_ payload: LiveSharePayload?) -> Date? {
        payload?.at.flatMap(SQDateParsing.parse)
    }

    static func isCurrent(_ payload: LiveSharePayload?, at now: Date) -> Bool {
        guard let location = payload?.location,
              location.latitude.isFinite, (-90...90).contains(location.latitude),
              location.longitude.isFinite, (-180...180).contains(location.longitude),
              let observedAt = observedAt(payload) else { return false }
        return (0...maximumAge).contains(now.timeIntervalSince(observedAt))
    }
}

struct LiveShareSession: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let conversationId: String
    let requesterId: String
    let sharerId: String
    var status: String
    let message: String?
    var lastPayload: String?
    var lastLocation: String?
    var lastUpdateAt: Date?
    let createdAt: Date?
    let acceptedAt: Date?
    var endedAt: Date?
    let expiresAt: Date?
    let e2eeV2Required: Bool?
    var requester: LiveShareUser?
    var sharer: LiveShareUser?

    var isOpen: Bool { status == "pending" || status == "active" }

    /// Le backend stocke le payload et la position sous forme de JSON sérialisé.
    /// On tolère aussi une session qui ne contient que `lastLocation`, afin qu'un
    /// client ancien ne fasse pas disparaître la carte.
    var decodedPayload: LiveSharePayload? {
        if e2eeV2Required == true { return nil }
        if let lastPayload,
           let data = lastPayload.data(using: .utf8),
           let payload = try? JSONDecoder.signalQuest.decode(LiveSharePayload.self, from: data) {
            return payload
        }
        if let lastLocation,
           let data = lastLocation.data(using: .utf8),
           let location = try? JSONDecoder.signalQuest.decode(LiveShareLocation.self, from: data) {
            return LiveSharePayload(radio: nil, location: location, at: nil)
        }
        return nil
    }
}

struct LiveShareCreateResponse: Decodable, Equatable, Sendable {
    let mode: String
    let createdCount: Int
    let skippedCount: Int
    let sessions: [LiveShareSession]
}

enum LiveShareStreamEvent: Equatable, Sendable {
    case status(String)
    case update(status: String?, lastUpdateAt: Date?, payload: LiveSharePayload?)
}

struct MessagesPageResponse: Decodable {
    let hasMore: Bool?
    let nextCursor: String?
    let readReceipts: [ReadReceipt]?
    let messages: [MessageItem]
}

struct ReadReceipt: Codable, Equatable {
    let userId: String
    let name: String?
    let lastReadAt: Date?
}

/// Dernier message reçu par un autre participant (max du distribué et du lu côté serveur).
struct DeliveryReceipt: Codable, Equatable {
    let userId: String
    let name: String?
    let lastDeliveredAt: Date?
}

/// Réponse de `GET …/conversations/{id}/receipts` : les autres participants seulement.
/// Une clé absente vaut une liste vide.
struct ConversationReceipts: Decodable, Equatable {
    let readReceipts: [ReadReceipt]
    let deliveryReceipts: [DeliveryReceipt]

    private enum CodingKeys: String, CodingKey { case readReceipts, deliveryReceipts }

    init(readReceipts: [ReadReceipt] = [], deliveryReceipts: [DeliveryReceipt] = []) {
        self.readReceipts = readReceipts
        self.deliveryReceipts = deliveryReceipts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        readReceipts = (try? c.decodeIfPresent([ReadReceipt].self, forKey: .readReceipts)) ?? []
        deliveryReceipts = (try? c.decodeIfPresent([DeliveryReceipt].self, forKey: .deliveryReceipts)) ?? []
    }
}

/// Statut affiché sous mon dernier message : Envoyé, Distribué ou Lu.
enum OwnMessageReceiptStatus: Equatable {
    case sent
    case delivered
    case read
    /// Groupe, lecture partielle : les prénoms de ceux qui l'ont lu.
    case seenBy([String])

    /// Calcul pur. `participantIds` sert à savoir si TOUS les autres ont reçu ou lu
    /// (groupe) ; sans lui, les identifiants des accusés tiennent lieu d'autres membres.
    /// Un lu vaut aussi un distribué : sans `deliveryReceipts`, seul le lu avance le statut.
    static func resolve(
        messageDate: Date,
        isGroup: Bool,
        currentUserId: String?,
        participantIds: [String],
        readReceipts: [ReadReceipt],
        deliveryReceipts: [DeliveryReceipt]
    ) -> OwnMessageReceiptStatus {
        let readers = readReceipts.filter {
            $0.userId != currentUserId && ($0.lastReadAt ?? .distantPast) >= messageDate
        }
        let readerIds = Set(readers.map(\.userId))
        let deliveredIds = readerIds.union(
            deliveryReceipts
                .filter { $0.userId != currentUserId && ($0.lastDeliveredAt ?? .distantPast) >= messageDate }
                .map(\.userId)
        )
        guard isGroup else {
            if !readerIds.isEmpty { return .read }
            return deliveredIds.isEmpty ? .sent : .delivered
        }
        var others = Set(participantIds).subtracting([currentUserId].compactMap { $0 })
        if others.isEmpty {
            others = Set(readReceipts.map(\.userId) + deliveryReceipts.map(\.userId)).subtracting([currentUserId].compactMap { $0 })
        }
        if !others.isEmpty, others.isSubset(of: readerIds) { return .read }
        let names = readers.compactMap(\.name)
        if !names.isEmpty { return .seenBy(names) }
        if !others.isEmpty, others.isSubset(of: deliveredIds) { return .delivered }
        return .sent
    }
}

/// « Infos » d'un de mes messages : qui l'a lu, qui l'a seulement reçu, qui ne l'a pas
/// encore. L'heure d'un membre est celle de sa dernière lecture (ou réception) de la
/// conversation : le serveur ne garde pas l'heure de lecture de chaque message.
struct MessageReadInfo: Equatable {
    struct Member: Equatable, Identifiable {
        let id: String
        let name: String?
        let at: Date?
    }

    var read: [Member] = []
    var delivered: [Member] = []
    var pending: [Member] = []

    /// Calcul pur. `participants` donne les autres membres et leur nom ; sans eux,
    /// les identifiants des accusés tiennent lieu de membres. Mêmes règles que
    /// `OwnMessageReceiptStatus` : un accusé daté du message ou après le couvre.
    static func resolve(
        messageDate: Date,
        currentUserId: String?,
        participants: [(id: String, name: String?)],
        readReceipts: [ReadReceipt],
        deliveryReceipts: [DeliveryReceipt]
    ) -> MessageReadInfo {
        var names: [String: String] = [:]
        for receipt in readReceipts { if let name = receipt.name { names[receipt.userId] = name } }
        for receipt in deliveryReceipts where names[receipt.userId] == nil {
            if let name = receipt.name { names[receipt.userId] = name }
        }
        for participant in participants { if let name = participant.name { names[participant.id] = name } }
        var ids = participants.map(\.id)
        if ids.isEmpty { ids = readReceipts.map(\.userId) + deliveryReceipts.map(\.userId) }
        var seen = Set<String>()
        ids = ids.filter { $0 != currentUserId && seen.insert($0).inserted }

        let readAt = Dictionary(readReceipts.compactMap { r in r.lastReadAt.map { (r.userId, $0) } }, uniquingKeysWith: max)
        let deliveredAt = Dictionary(deliveryReceipts.compactMap { r in r.lastDeliveredAt.map { (r.userId, $0) } }, uniquingKeysWith: max)
        var info = MessageReadInfo()
        for id in ids {
            if let at = readAt[id], at >= messageDate {
                info.read.append(Member(id: id, name: names[id], at: at))
            } else if let at = deliveredAt[id], at >= messageDate {
                info.delivered.append(Member(id: id, name: names[id], at: at))
            } else {
                info.pending.append(Member(id: id, name: names[id], at: nil))
            }
        }
        info.read.sort { ($0.at ?? .distantPast) < ($1.at ?? .distantPast) }
        info.delivered.sort { ($0.at ?? .distantPast) < ($1.at ?? .distantPast) }
        info.pending.sort { ($0.name ?? "").localizedStandardCompare($1.name ?? "") == .orderedAscending }
        return info
    }
}

struct MessageAttachment: Decodable, Identifiable, Equatable {
    let id: String?
    let kind: String
    let url: URL?
    let fileName: String?
    let contentType: String?
    let size: Int?
    let width: Int?
    let height: Int?

    enum CodingKeys: String, CodingKey { case id, kind, url, fileName, contentType, size, width, height }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeFlexibleString(forKey: .id)
        kind = c.decodeFlexibleString(forKey: .kind) ?? "FILE"
        url = c.decodeLossyURL(forKey: .url)
        fileName = c.decodeFlexibleString(forKey: .fileName)
        contentType = c.decodeFlexibleString(forKey: .contentType)
        size = try c.decodeIfPresent(Int.self, forKey: .size)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
    }

    init(id: String?, kind: String, url: URL?, fileName: String?, contentType: String?, size: Int?, width: Int?, height: Int?) {
        self.id = id
        self.kind = kind
        self.url = url
        self.fileName = fileName
        self.contentType = contentType
        self.size = size
        self.width = width
        self.height = height
    }
}

struct MessageReaction: Codable, Equatable {
    let emoji: String
    let userId: String
}

extension MessageConversation {
    /// Règle unique de non-lu, pour la liste ET le badge : son propre dernier
    /// message ne compte pas (SOC-23).
    func isUnread(currentUserId: String?) -> Bool {
        // Conversation v2 : le dernier message v2, à l'heure du serveur.
        if let last = e2eeV2?.lastMessage {
            guard last.senderUserId != currentUserId, let at = last.serverTime else { return false }
            if let read = lastReadAt { return at > read }
            return true
        }
        guard let last = lastMessage, last.senderId != currentUserId,
              let lastAt = lastMessageAt else { return false }
        if let read = lastReadAt { return lastAt > read }
        return true
    }

    /// « Non lu » ne se propose que sur un dernier message reçu et déjà lu :
    /// son propre message ne compte jamais comme non lu.
    func canMarkUnread(currentUserId: String?) -> Bool {
        guard let last = lastMessage, last.senderId != currentUserId, lastMessageAt != nil else { return false }
        return !isUnread(currentUserId: currentUserId)
    }

    /// Date montrée sur la rangée de la liste.
    var listDate: Date? { lastMessageAt ?? updatedAt }

    /// Conversation réduite à son identifiant, pour la file d'envoi d'une
    /// réponse depuis une notification quand le réseau manque.
    static func replyTarget(id: String) -> MessageConversation {
        MessageConversation(
            id: id, title: nil, isGroup: false, e2eeEnabled: false, groupPhotoUrl: nil,
            createdAt: nil, updatedAt: nil, lastMessageAt: nil, lastReadAt: nil, pinnedAt: nil,
            participants: [], lastMessage: nil
        )
    }

    func with(lastReadAt: Date?) -> MessageConversation { copy(lastReadAt: lastReadAt, pinnedAt: pinnedAt) }

    func with(pinnedAt: Date?) -> MessageConversation { copy(lastReadAt: lastReadAt, pinnedAt: pinnedAt) }

    func with(muted: Bool, mentionsMuted: Bool) -> MessageConversation {
        var copy = self
        copy.muted = muted
        copy.mentionsMuted = muted && mentionsMuted
        return copy
    }

    private func copy(lastReadAt: Date?, pinnedAt: Date?) -> MessageConversation {
        var copy = MessageConversation(
            id: id, title: title, isGroup: isGroup, e2eeEnabled: e2eeEnabled, groupPhotoUrl: groupPhotoUrl,
            createdAt: createdAt, updatedAt: updatedAt, lastMessageAt: lastMessageAt,
            lastReadAt: lastReadAt, pinnedAt: pinnedAt, participants: participants, lastMessage: lastMessage,
            directPeerUserId: directPeerUserId, e2eeV2: e2eeV2
        )
        copy.muted = muted
        copy.mentionsMuted = mentionsMuted
        copy.shelved = shelved
        copy.shelvedAt = shelvedAt
        copy.request = request
        copy.block = block
        return copy
    }
}

/// Lot serveur A7 : `{lastMessage: {envelopeId, sequence, senderUserId,
/// senderDeviceId, serverTimeMs} | null, unreadCount}`, entiers en chaînes.
/// Une forme inattendue se lit comme « rien », sans faire échouer la liste.
struct E2EEV2ConversationListState: Decodable, Equatable, Sendable {
    struct LastMessage: Equatable, Sendable {
        let envelopeId: String
        let senderUserId: String
        let serverTime: Date?
    }

    let lastMessage: LastMessage?
    let unreadCount: Int
    /// Il y a eu des messages et le dernier éphémère a expiré (`allMessagesExpired`, absent sinon).
    let allMessagesExpired: Bool

    init(lastMessage: LastMessage?, unreadCount: Int, allMessagesExpired: Bool = false) {
        self.lastMessage = lastMessage
        self.unreadCount = unreadCount
        self.allMessagesExpired = allMessagesExpired
    }

    private enum Keys: String, CodingKey {
        case lastMessage, unreadCount, envelopeId, senderUserId, serverTimeMs, allMessagesExpired
    }

    init(from decoder: Decoder) throws {
        let root = try? decoder.container(keyedBy: Keys.self)
        let last = try? root?.nestedContainer(keyedBy: Keys.self, forKey: .lastMessage)
        if let last, let envelopeId = try? last.decode(String.self, forKey: .envelopeId),
           let sender = try? last.decode(String.self, forKey: .senderUserId) {
            let ms = (try? last.decode(String.self, forKey: .serverTimeMs)).flatMap { Int64($0) }
            lastMessage = LastMessage(
                envelopeId: envelopeId, senderUserId: sender,
                serverTime: ms.map { Date(timeIntervalSince1970: Double($0) / 1_000) }
            )
        } else {
            lastMessage = nil
        }
        unreadCount = (try? root?.decode(String.self, forKey: .unreadCount)).flatMap { Int($0) } ?? 0
        allMessagesExpired = (try? root?.decode(Bool.self, forKey: .allMessagesExpired)) == true
    }
}

extension Array where Element == MessageConversation {
    /// Épinglées d'abord, la dernière épinglée en tête, puis les autres par
    /// date affichée : les dates de la liste restent dans l'ordre, et une
    /// conversation désépinglée retrouve sa place sans recharger. L'ordre est
    /// calculé ici, sans dépendre de celui du serveur.
    func inDisplayOrder() -> [MessageConversation] {
        func newestFirst(_ items: [(offset: Int, element: MessageConversation)], by key: (MessageConversation) -> Date?) -> [MessageConversation] {
            items.sorted { lhs, rhs in
                let left = key(lhs.element) ?? .distantPast, right = key(rhs.element) ?? .distantPast
                return left != right ? left > right : lhs.offset < rhs.offset
            }.map(\.element)
        }
        let indexed = Array<(offset: Int, element: MessageConversation)>(enumerated())
        return newestFirst(indexed.filter { $0.element.pinnedAt != nil }, by: \.pinnedAt)
            + newestFirst(indexed.filter { $0.element.pinnedAt == nil }, by: \.listDate)
    }
}

struct MessageItem: Decodable, Identifiable, Equatable {
    let id: String
    let conversationId: String?
    let senderId: String?
    let kind: String
    let content: String?
    let e2eeVersion: Int?
    let e2eeIvB64: String?
    let e2eeCiphertextB64: String?
    let e2eeAadB64: String?
    let metadata: String?
    let createdAt: Date?
    let editedAt: Date?
    let deletedAt: Date?
    /// Échéance d'auto-destruction (messages éphémères, parité Android). Le
    /// backend ne renvoie plus les messages expirés ; ce champ sert à afficher
    /// un indicateur « disparaît bientôt » sur un message encore vivant.
    let expiresAt: Date?
    let replyToId: String?
    let threadReplyCount: Int?
    let sender: MessageUser?
    let attachments: [MessageAttachment]
    var reactions: [MessageReaction]

    var isEncrypted: Bool {
        e2eeVersion != nil || e2eeCiphertextB64 != nil
    }

    /// Note vocale : la seule forme de message qui peut avoir une transcription.
    var hasVoiceNote: Bool {
        kind.uppercased() == "AUDIO" || attachments.contains {
            $0.kind.uppercased() == "AUDIO" || ($0.contentType?.lowercased().hasPrefix("audio/") ?? false)
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, conversationId, senderId, kind, content, e2eeVersion, e2eeIvB64, e2eeCiphertextB64, e2eeAadB64
        case metadata, createdAt, editedAt, deletedAt, expiresAt, replyToId, threadReplyCount, sender, attachments, reactions
    }

    init(
        id: String,
        conversationId: String?,
        senderId: String?,
        kind: String,
        content: String?,
        e2eeVersion: Int?,
        e2eeIvB64: String?,
        e2eeCiphertextB64: String?,
        e2eeAadB64: String?,
        metadata: String?,
        createdAt: Date?,
        editedAt: Date?,
        deletedAt: Date?,
        expiresAt: Date? = nil,
        replyToId: String?,
        threadReplyCount: Int?,
        sender: MessageUser?,
        attachments: [MessageAttachment],
        reactions: [MessageReaction]
    ) {
        self.id = id
        self.conversationId = conversationId
        self.senderId = senderId
        self.kind = kind
        self.content = content
        self.e2eeVersion = e2eeVersion
        self.e2eeIvB64 = e2eeIvB64
        self.e2eeCiphertextB64 = e2eeCiphertextB64
        self.e2eeAadB64 = e2eeAadB64
        self.metadata = metadata
        self.createdAt = createdAt
        self.editedAt = editedAt
        self.deletedAt = deletedAt
        self.expiresAt = expiresAt
        self.replyToId = replyToId
        self.threadReplyCount = threadReplyCount
        self.sender = sender
        self.attachments = attachments
        self.reactions = reactions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        conversationId = c.decodeFlexibleString(forKey: .conversationId)
        let flatSenderId = c.decodeFlexibleString(forKey: .senderId)
        kind = c.decodeFlexibleString(forKey: .kind) ?? "TEXT"
        content = c.decodeFlexibleString(forKey: .content)
        e2eeVersion = try c.decodeIfPresent(Int.self, forKey: .e2eeVersion)
        e2eeIvB64 = c.decodeFlexibleString(forKey: .e2eeIvB64)
        e2eeCiphertextB64 = c.decodeFlexibleString(forKey: .e2eeCiphertextB64)
        e2eeAadB64 = c.decodeFlexibleString(forKey: .e2eeAadB64)
        if let rawMetadata = c.decodeFlexibleString(forKey: .metadata) {
            // `/messages` renvoie metadata en chaîne JSON.
            metadata = rawMetadata
        } else if let json = try? c.decodeIfPresent(JSONValue.self, forKey: .metadata),
                  let data = try? JSONEncoder().encode(json),
                  let jsonString = String(data: data, encoding: .utf8) {
            // Certaines routes (création de sondage) renvoient metadata en OBJET :
            // on le ré-encode en vraie chaîne JSON pour rester parsable
            // (`String(describing:)` produirait une description Swift, pas du JSON).
            metadata = jsonString
        } else {
            metadata = nil
        }
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        editedAt = try c.decodeIfPresent(Date.self, forKey: .editedAt)
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        expiresAt = try c.decodeIfPresent(Date.self, forKey: .expiresAt)
        replyToId = c.decodeFlexibleString(forKey: .replyToId)
        threadReplyCount = try c.decodeIfPresent(Int.self, forKey: .threadReplyCount)
        sender = try c.decodeIfPresent(MessageUser.self, forKey: .sender)
        // Le résumé du dernier message de la liste ne sert que `sender.id`.
        senderId = flatSenderId ?? sender?.id
        attachments = c.decodeLossyArray([MessageAttachment].self, forKey: .attachments)
        reactions = c.decodeLossyArray([MessageReaction].self, forKey: .reactions)
    }
}

struct CreatedMessageResponse: Decodable {
    let message: MessageItem
    /// État de la demande après l'envoi (DM-REQ-1) : `{role: sender, remaining: 0}` pour le
    /// premier message d'une demande, avec la capacité `message_requests_v1`.
    let request: MessageRequest?

    private enum CodingKeys: String, CodingKey { case message, request }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        message = try c.decode(MessageItem.self, forKey: .message)
        request = (try? c.decodeIfPresent(MessageRequest.self, forKey: .request)) ?? nil
    }
}

// MARK: Messages enregistrés (favoris — parité Android)

struct SavedMessagesResponse: Decodable {
    let savedMessages: [SavedMessageEntry]
}

/// Une entrée « message enregistré » : le message + le contexte de sa
/// conversation (imbriqué côté backend dans `message.conversation`) pour
/// permettre la navigation depuis l'écran des favoris.
struct SavedMessageEntry: Decodable, Identifiable, Equatable {
    let savedAt: Date?
    let message: MessageItem
    let conversation: SearchConversationContext?

    var id: String { message.id }

    enum CodingKeys: String, CodingKey { case savedAt, message }
    enum MessageKeys: String, CodingKey { case conversation }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt)
        message = try c.decode(MessageItem.self, forKey: .message)
        if let mc = try? c.nestedContainer(keyedBy: MessageKeys.self, forKey: .message) {
            conversation = try? mc.decodeIfPresent(SearchConversationContext.self, forKey: .conversation)
        } else {
            conversation = nil
        }
    }
}

struct SendMessageRequest: Codable, Equatable, Sendable {
    let kind: String
    let content: String?
    let e2ee: E2EEPayload?
    let replyToId: String?
    let attachments: [UploadedAttachment]?
    /// Durée de vie (messages éphémères, parité Android) → le backend en dérive
    /// `expiresAt`. Optionnel : omis (nil) = message permanent.
    var ttlSeconds: Int? = nil
    /// Cle stable partagee avec Android et le backend pour les reprises apres kill process.
    var clientRequestId: String? = nil
}

struct E2EEPayload: Codable, Equatable, Sendable {
    let v: Int
    let ivB64: String
    let ciphertextB64: String
    let aadB64: String?
}

struct E2EEBootstrapResponse: Codable {
    let hasKey: Bool
    let key: E2EEBootstrapKey?
}

struct E2EEBootstrapKey: Codable, Equatable {
    let publicKeyJwk: String
    let encryptedPrivateJwk: String
    let kdfSaltB64: String
    let kdfIterations: Int
}

struct ConversationKeyResponse: Codable {
    let wrappedKeyB64: String
    let createdAt: Date?
}

// MARK: - Messagerie avancée (parité Android)

// MARK: Recherche

struct MessageSearchResponse: Decodable {
    let total: Int?
    let messages: [MessageSearchResult]
}

/// Résultat de recherche : un message enrichi du contexte de sa conversation
/// (id/titre/groupe) pour permettre la navigation depuis les résultats.
struct MessageSearchResult: Decodable, Identifiable, Equatable {
    let message: MessageItem
    let conversation: SearchConversationContext?

    var id: String { message.id }

    enum CodingKeys: String, CodingKey { case conversation }

    /// Résultat trouvé sur l'appareil (conversation chiffrée, E2E-04).
    init(message: MessageItem, conversation: SearchConversationContext? = nil) {
        self.message = message
        self.conversation = conversation
    }

    init(from decoder: Decoder) throws {
        // Le backend renvoie le message à plat (mêmes clés que MessageItem) avec
        // un objet `conversation` imbriqué — on décode les deux depuis le même
        // conteneur.
        message = try MessageItem(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conversation = try c.decodeIfPresent(SearchConversationContext.self, forKey: .conversation)
    }
}

struct SearchConversationContext: Decodable, Equatable {
    let id: String
    let title: String?
    let isGroup: Bool?

    enum CodingKeys: String, CodingKey { case id, title, isGroup }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        title = c.decodeFlexibleString(forKey: .title)
        isGroup = try c.decodeIfPresent(Bool.self, forKey: .isGroup)
    }
}

/// Filtres optionnels de recherche, repris des paramètres de `/api/messages/search`.
/// Membre qu'on peut mentionner dans un groupe (plan 3, vague 2), tel que le
/// renvoie `/api/users/mention-suggestions`. Seuls les comptes avec un
/// pseudo sont gardés : la mention passe par lui.
struct MentionCandidate: Identifiable, Equatable {
    let id: String
    let name: String?
    let handle: String
    let avatarUrl: URL?

    var displayName: String {
        if let name, !name.isEmpty { return name }
        return "@\(handle)"
    }

    func matches(_ prefix: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .anchored]
        return handle.range(of: prefix, options: options) != nil
            || (name?.range(of: prefix, options: options) != nil)
    }

    static let demo = [
        MentionCandidate(id: "demo-user", name: "Camille", handle: "camille", avatarUrl: nil),
        MentionCandidate(id: "demo-user-2", name: "Léa", handle: "lea", avatarUrl: nil)
    ]
}

struct MessageSearchFilters: Equatable {
    var conversationId: String?
    var authorId: String?
    var kind: String?
    var hasAttachment: Bool?
    var hasLink: Bool?
    var hasMention: Bool?
    var isUnread: Bool?
    var from: Date?
    var to: Date?

    static let empty = MessageSearchFilters()
}

// MARK: Messages programmés

struct ScheduledMessagesResponse: Decodable {
    let scheduledMessages: [ScheduledMessage]
}

struct ScheduledMessageResponse: Decodable {
    let scheduledMessage: ScheduledMessage
}

struct ScheduledMessage: Decodable, Identifiable, Equatable {
    let id: String
    let conversationId: String?
    let senderId: String?
    let kind: String
    let content: String?
    let e2eeVersion: Int?
    let e2eeIvB64: String?
    let e2eeCiphertextB64: String?
    let e2eeAadB64: String?
    let metadata: String?
    let replyToId: String?
    let sendAt: Date?
    let status: String?
    let createdAt: Date?
    /// Programmé chiffré (E2EE-AUTO §7.8 F), servi sous la forme du contrat ;
    /// rattaché par `MessagesService.scheduledMessages`.
    var v3: E2EEAutoScheduledMessage?

    var isEncrypted: Bool { v3 != nil || e2eeVersion != nil || e2eeCiphertextB64 != nil }

    enum CodingKeys: String, CodingKey {
        case id, scheduledId, conversationId, senderId, kind, content
        case e2eeVersion, e2eeIvB64, e2eeCiphertextB64, e2eeAadB64
        case metadata, replyToId, sendAt, status, createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? (try? c.decode(String.self, forKey: .scheduledId)) ?? UUID().uuidString
        conversationId = c.decodeFlexibleString(forKey: .conversationId)
        senderId = c.decodeFlexibleString(forKey: .senderId)
        kind = c.decodeFlexibleString(forKey: .kind) ?? "TEXT"
        content = c.decodeFlexibleString(forKey: .content)
        e2eeVersion = try c.decodeIfPresent(Int.self, forKey: .e2eeVersion)
        e2eeIvB64 = c.decodeFlexibleString(forKey: .e2eeIvB64)
        e2eeCiphertextB64 = c.decodeFlexibleString(forKey: .e2eeCiphertextB64)
        e2eeAadB64 = c.decodeFlexibleString(forKey: .e2eeAadB64)
        metadata = c.decodeFlexibleString(forKey: .metadata)
        replyToId = c.decodeFlexibleString(forKey: .replyToId)
        sendAt = try c.decodeIfPresent(Date.self, forKey: .sendAt)
        status = c.decodeFlexibleString(forKey: .status)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
    }
}

// MARK: Messages épinglés

struct PinnedMessagesResponse: Decodable {
    let pinnedMessages: [PinnedMessage]
}

struct PinnedMessage: Decodable, Identifiable, Equatable {
    let messageId: String
    let pinnedAt: Date?
    let pinnedBy: MessageUser?
    let message: MessageItem?

    var id: String { messageId }

    enum CodingKeys: String, CodingKey { case messageId, pinnedAt, pinnedBy, message }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let nested = try c.decodeIfPresent(MessageItem.self, forKey: .message)
        message = nested
        messageId = c.decodeFlexibleString(forKey: .messageId) ?? nested?.id ?? UUID().uuidString
        pinnedAt = try c.decodeIfPresent(Date.self, forKey: .pinnedAt)
        pinnedBy = try c.decodeIfPresent(MessageUser.self, forKey: .pinnedBy)
    }
}

// MARK: Rappels

struct MessageRemindersResponse: Decodable {
    let reminders: [MessageReminder]
}

struct MessageReminderResponse: Decodable {
    let reminder: MessageReminder
}

struct MessageReminder: Decodable, Identifiable, Equatable {
    let id: String
    let conversationId: String?
    let messageId: String?
    let reason: String?
    let remindAt: Date?
    let status: String?
    let message: MessageItem?

    enum CodingKeys: String, CodingKey {
        case id, conversationId, messageId, reason, remindAt, status, message
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        conversationId = c.decodeFlexibleString(forKey: .conversationId)
        messageId = c.decodeFlexibleString(forKey: .messageId)
        reason = c.decodeFlexibleString(forKey: .reason)
        remindAt = try c.decodeIfPresent(Date.self, forKey: .remindAt)
        status = c.decodeFlexibleString(forKey: .status)
        message = try c.decodeIfPresent(MessageItem.self, forKey: .message)
    }

    /// Rappel gardé sur cet appareil (conversation chiffrée).
    init(_ entry: MessageReminderNotifications.Entry) {
        id = entry.reminderId
        conversationId = entry.conversationId
        messageId = entry.messageId
        reason = nil
        remindAt = entry.fireDate
        status = nil
        message = nil
    }
}

// MARK: Threads

struct ThreadPage: Decodable {
    let parent: MessageItem?
    let replies: [MessageItem]
    let hasMore: Bool?
    let nextCursor: String?

    enum CodingKeys: String, CodingKey { case parent, replies, page }
    enum PageKeys: String, CodingKey { case hasMore, nextCursor }

    init(parent: MessageItem?, replies: [MessageItem], hasMore: Bool?, nextCursor: String?) {
        self.parent = parent
        self.replies = replies
        self.hasMore = hasMore
        self.nextCursor = nextCursor
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        parent = try c.decodeIfPresent(MessageItem.self, forKey: .parent)
        replies = c.decodeLossyArray([MessageItem].self, forKey: .replies)
        if let page = try? c.nestedContainer(keyedBy: PageKeys.self, forKey: .page) {
            hasMore = try page.decodeIfPresent(Bool.self, forKey: .hasMore)
            nextCursor = page.decodeFlexibleString(forKey: .nextCursor)
        } else {
            hasMore = nil
            nextCursor = nil
        }
    }
}

// MARK: Sondages

struct PollVoteResponse: Decodable {
    let poll: MessagePoll
    let messageId: String?
}

struct PollCreateResponse: Decodable {
    let poll: MessagePoll
    let message: MessageItem?
}

/// Vue serveur d'un sondage (réponses de /polls, /vote, /close). Compteurs et
/// `votesByMe` déjà agrégés côté backend.
struct MessagePoll: Decodable, Equatable {
    let pollId: String
    let question: String
    let options: [PollOption]
    let multiSelect: Bool
    let createdById: String?
    let closedAt: Date?
    let endsAt: Date?
    let totalVotes: Int
    let votesByMe: [String]

    var isClosed: Bool { closedAt != nil }

    enum CodingKeys: String, CodingKey {
        case pollId, question, options, multiSelect, createdById, closedAt, endsAt, totalVotes, votesByMe
    }

    init(
        pollId: String,
        question: String,
        options: [PollOption],
        multiSelect: Bool,
        createdById: String?,
        closedAt: Date?,
        endsAt: Date?,
        totalVotes: Int,
        votesByMe: [String]
    ) {
        self.pollId = pollId
        self.question = question
        self.options = options
        self.multiSelect = multiSelect
        self.createdById = createdById
        self.closedAt = closedAt
        self.endsAt = endsAt
        self.totalVotes = totalVotes
        self.votesByMe = votesByMe
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pollId = c.decodeFlexibleString(forKey: .pollId) ?? UUID().uuidString
        question = c.decodeFlexibleString(forKey: .question) ?? ""
        options = c.decodeLossyArray([PollOption].self, forKey: .options)
        multiSelect = (try? c.decode(Bool.self, forKey: .multiSelect)) ?? false
        createdById = c.decodeFlexibleString(forKey: .createdById)
        closedAt = try c.decodeIfPresent(Date.self, forKey: .closedAt)
        endsAt = try c.decodeIfPresent(Date.self, forKey: .endsAt)
        totalVotes = (try? c.decode(Int.self, forKey: .totalVotes)) ?? 0
        votesByMe = c.decodeLossyArray([String].self, forKey: .votesByMe)
    }
}

struct PollOption: Decodable, Identifiable, Equatable {
    let id: String
    let text: String
    let count: Int

    enum CodingKeys: String, CodingKey { case id, text, count }

    init(id: String, text: String, count: Int) {
        self.id = id
        self.text = text
        self.count = count
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeFlexibleString(forKey: .id) ?? ""
        text = c.decodeFlexibleString(forKey: .text) ?? ""
        count = (try? c.decode(Int.self, forKey: .count)) ?? 0
    }
}

// MARK: Transcription (notes vocales)

struct TranscriptionResponse: Decodable {
    let transcription: VoiceTranscription?
}

struct VoiceTranscription: Decodable, Equatable {
    let status: String?
    let language: String?
    let text: String?
    let provider: String?
    let confidence: Double?

    enum CodingKeys: String, CodingKey { case status, language, text, provider, confidence }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = c.decodeFlexibleString(forKey: .status)
        language = c.decodeFlexibleString(forKey: .language)
        text = c.decodeFlexibleString(forKey: .text)
        provider = c.decodeFlexibleString(forKey: .provider)
        confidence = try c.decodeIfPresent(Double.self, forKey: .confidence)
    }
}

/// Sondage tel qu'il est lu depuis `message.metadata.poll`. Gère les DEUX
/// schémas de stockage des votes rencontrés côté backend :
/// 1. au niveau du sondage `votes: { userId: [optionId] }` (format autoritaire
///    de `_poll.ts`) ;
/// 2. par option `options[].votes: [userId]` (forme historique/web).
/// Sert au rendu initial d'une bulle de sondage avant tout vote (les réponses
/// de /vote et /close renvoient ensuite un `MessagePoll` agrégé).
struct PollMetadata: Equatable {
    let pollId: String
    let question: String
    let options: [PollMetadataOption]
    let multiSelect: Bool
    let createdById: String?
    let closedAt: Date?
    let endsAt: Date?

    struct PollMetadataOption: Equatable {
        let id: String
        let text: String
        let voterIds: [String]
    }

    /// Convertit en `MessagePoll` agrégé pour un rendu homogène avec les réponses
    /// d'API. `currentUserId` permet de calculer `votesByMe`.
    func toPoll(currentUserId: String?) -> MessagePoll {
        let voterSet = Set(options.flatMap { $0.voterIds })
        let summaryOptions = options.map { PollOption(id: $0.id, text: $0.text, count: $0.voterIds.count) }
        let votesByMe = currentUserId.map { uid in
            options.filter { $0.voterIds.contains(uid) }.map { $0.id }
        } ?? []
        return MessagePoll(
            pollId: pollId,
            question: question,
            options: summaryOptions,
            multiSelect: multiSelect,
            createdById: createdById,
            closedAt: closedAt,
            endsAt: endsAt,
            totalVotes: voterSet.count,
            votesByMe: votesByMe
        )
    }

    /// Décode un sondage depuis la chaîne JSON `message.metadata`. Renvoie nil si
    /// la clé `poll` est absente ou invalide.
    static func parse(fromMetadataJSON json: String?) -> PollMetadata? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let poll = root["poll"] as? [String: Any],
            let pollId = poll["pollId"] as? String, !pollId.isEmpty
        else { return nil }

        let question = (poll["question"] as? String) ?? ""
        let multiSelect = (poll["multiSelect"] as? Bool) ?? false
        let createdById = poll["createdById"] as? String
        let closedAtRaw = poll["closedAt"] as? String
        let endsAtRaw = poll["endsAt"] as? String

        // Votes possibles au niveau du sondage : { userId: [optionId] }.
        let pollLevelVotes = poll["votes"] as? [String: [String]] ?? [:]
        // Inverse en { optionId: [userId] } pour fusion avec le schéma par option.
        var votersByOption: [String: [String]] = [:]
        for (userId, optionIds) in pollLevelVotes {
            for optionId in optionIds {
                votersByOption[optionId, default: []].append(userId)
            }
        }

        let rawOptions = poll["options"] as? [[String: Any]] ?? []
        let options: [PollMetadataOption] = rawOptions.compactMap { opt in
            guard let id = opt["id"] as? String, !id.isEmpty else { return nil }
            let text = (opt["text"] as? String) ?? ""
            // Schéma par option : options[].votes = [userId].
            let perOptionVoters = opt["votes"] as? [String] ?? []
            let merged = Array(Set(perOptionVoters + (votersByOption[id] ?? [])))
            return PollMetadataOption(id: id, text: text, voterIds: merged)
        }
        guard options.count >= 2 else { return nil }

        return PollMetadata(
            pollId: pollId,
            question: question,
            options: options,
            multiSelect: multiSelect,
            createdById: createdById,
            closedAt: PollMetadata.parseDate(closedAtRaw),
            endsAt: PollMetadata.parseDate(endsAtRaw)
        )
    }

    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return SQDateParsing.parseInternetDate(raw)
    }
}

extension SQDateParsing {
    nonisolated(unsafe) private static let internetWithFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    nonisolated(unsafe) private static let internetNoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Date ISO 8601 qui porte son fuseau, avec puis sans fraction de seconde ; rien d'autre
    /// (ni date sans fuseau, ni jour seul, que `parse` accepte en plus). Formatters créés une fois.
    static func parseInternetDate(_ value: String) -> Date? {
        internetWithFraction.date(from: value) ?? internetNoFraction.date(from: value)
    }
}

/// Texte chiffré d'un sondage E2EE (`poll_v1`) : question + textes d'options,
/// déchiffré côté client puis fusionné dans le `MessagePoll` (dont le metadata
/// en clair ne porte que les identifiants d'options).
enum PollEncryptedContent {
    /// Renvoie (question, [optionId: text]) depuis le JSON déchiffré, ou nil.
    static func parse(_ decryptedText: String?) -> (question: String, texts: [String: String])? {
        guard
            let decryptedText,
            let data = decryptedText.data(using: .utf8),
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            (root["type"] as? String) == "poll_v1"
        else { return nil }
        let question = (root["question"] as? String) ?? ""
        var texts: [String: String] = [:]
        if let options = root["options"] as? [[String: Any]] {
            for option in options {
                if let id = option["id"] as? String, let text = option["text"] as? String {
                    texts[id] = text
                }
            }
        }
        return (question, texts)
    }
}

extension MessagePoll {
    /// Fusionne la question et les textes d'options déchiffrés (cas E2EE) dans un
    /// sondage dont le serveur ne renvoie que les identifiants d'options.
    func mergingDecryptedTexts(_ decryptedText: String?) -> MessagePoll {
        guard let parsed = PollEncryptedContent.parse(decryptedText) else { return self }
        let mergedOptions = options.map { option -> PollOption in
            let text = parsed.texts[option.id] ?? option.text
            return PollOption(id: option.id, text: text, count: option.count)
        }
        return MessagePoll(
            pollId: pollId,
            question: question.isEmpty ? parsed.question : question,
            options: mergedOptions,
            multiSelect: multiSelect,
            createdById: createdById,
            closedAt: closedAt,
            endsAt: endsAt,
            totalVotes: totalVotes,
            votesByMe: votesByMe
        )
    }
}

// MARK: - Dossiers de conversations

/// Dossier de conversations, propre au compte. Le serveur ne porte pas le dossier
/// sur la conversation : la liste des dossiers donne, pour chacun, les
/// conversations qu'il contient (`links`).
struct ConversationFolder: Decodable, Identifiable, Equatable, Sendable {
    /// Même borne que le serveur (`name` : 80 caractères au plus).
    static let maxNameLength = 80

    let id: String
    var name: String
    var conversationIds: [String]

    private enum CodingKeys: String, CodingKey { case id, name, links }
    private struct Link: Decodable { let conversationId: String? }

    init(id: String, name: String, conversationIds: [String] = []) {
        self.id = id
        self.name = name
        self.conversationIds = conversationIds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.decodeFlexibleString(forKey: .name) ?? ""
        let links = c.decodeLossyArray([Link].self, forKey: .links)
        conversationIds = links.compactMap(\.conversationId)
    }
}

struct ConversationFoldersResponse: Decodable {
    let categories: [ConversationFolder]

    private enum CodingKeys: String, CodingKey { case categories }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        categories = c.decodeLossyArray([ConversationFolder].self, forKey: .categories)
    }
}

struct ConversationFolderResponse: Decodable {
    let category: ConversationFolder
}

// MARK: - Mode focus

/// Session « focus » du compte : les conversations à garder en avant, jusqu'à
/// une heure de fin éventuelle. Le serveur la conserve telle quelle.
struct MessageFocusSession: Decodable, Equatable, Sendable {
    let id: String?
    let name: String?
    let conversationIds: [String]
    let startedAt: Date?
    let endsAt: Date?
    let active: Bool

    private enum CodingKeys: String, CodingKey { case id, name, conversationIds, startedAt, endsAt, active }

    init(id: String? = nil, name: String? = nil, conversationIds: [String], startedAt: Date? = nil, endsAt: Date? = nil, active: Bool = true) {
        self.id = id
        self.name = name
        self.conversationIds = conversationIds
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.active = active
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeFlexibleString(forKey: .id)
        name = c.decodeFlexibleString(forKey: .name)
        conversationIds = (try? c.decodeIfPresent([String].self, forKey: .conversationIds)) ?? []
        startedAt = (try? c.decodeIfPresent(Date.self, forKey: .startedAt)) ?? nil
        endsAt = (try? c.decodeIfPresent(Date.self, forKey: .endsAt)) ?? nil
        active = ((try? c.decodeIfPresent(Bool.self, forKey: .active)) ?? nil) ?? true
    }

    /// Le serveur garde une session échue marquée active : l'heure de fin se lit ici.
    func isRunning(at now: Date = Date()) -> Bool {
        guard active else { return false }
        guard let endsAt else { return true }
        return endsAt > now
    }
}

struct MessageFocusResponse: Decodable {
    let focusSession: MessageFocusSession?

    private enum CodingKeys: String, CodingKey { case focusSession }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        focusSession = (try? c.decodeIfPresent(MessageFocusSession.self, forKey: .focusSession)) ?? nil
    }
}

// MARK: - Conversation protégée

/// Réglage « protégée » d'une conversation, personnel au compte. `PUT` remplace
/// l'ensemble des champs : on renvoie toujours les quatre.
struct ConversationSecretPolicy: Codable, Equatable, Sendable {
    var requireBiometric = false
    var blockScreenshots = false
    var autoDeleteSeconds: Int? = nil
    var ephemeralDefault = false

    /// Aucun réglage actif : équivaut à l'absence de réglage.
    var isInactive: Bool {
        !requireBiometric && !blockScreenshots && (autoDeleteSeconds ?? 0) <= 0 && !ephemeralDefault
    }

    /// Durée de vie des messages envoyés, en secondes ; 0 = sans limite.
    var outgoingTTLSeconds: Int { max(0, autoDeleteSeconds ?? 0) }

    /// Durée de vie par défaut d'un message de cette conversation quand les
    /// messages éphémères sont actifs : celle du réglage, sinon 24 h.
    static let defaultEphemeralSeconds = 86_400

    /// Durée de vie d'un message envoyé hors de la conversation (Siri,
    /// réponse de notification) : celle de la conversation si elle est
    /// éphémère par défaut, 0 sinon.
    var backgroundSendTTLSeconds: Int {
        guard ephemeralDefault else { return 0 }
        return outgoingTTLSeconds > 0 ? outgoingTTLSeconds : Self.defaultEphemeralSeconds
    }

    /// Verrou ou capture bloquée : la conversation n'apparaît ni dans Siri, ni
    /// dans l'aperçu de ses notifications, ni dans le sélecteur d'apps.
    var isProtectedFromOutsideApp: Bool { requireBiometric || blockScreenshots }

    init(requireBiometric: Bool = false, blockScreenshots: Bool = false, autoDeleteSeconds: Int? = nil, ephemeralDefault: Bool = false) {
        self.requireBiometric = requireBiometric
        self.blockScreenshots = blockScreenshots
        self.autoDeleteSeconds = autoDeleteSeconds
        self.ephemeralDefault = ephemeralDefault
    }

    private enum CodingKeys: String, CodingKey { case requireBiometric, blockScreenshots, autoDeleteSeconds, ephemeralDefault }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requireBiometric = ((try? c.decodeIfPresent(Bool.self, forKey: .requireBiometric)) ?? nil) ?? false
        blockScreenshots = ((try? c.decodeIfPresent(Bool.self, forKey: .blockScreenshots)) ?? nil) ?? false
        autoDeleteSeconds = (try? c.decodeIfPresent(Int.self, forKey: .autoDeleteSeconds)) ?? nil
        ephemeralDefault = ((try? c.decodeIfPresent(Bool.self, forKey: .ephemeralDefault)) ?? nil) ?? false
    }
}

struct ConversationSecretPolicyResponse: Decodable {
    let policy: ConversationSecretPolicy?

    private enum CodingKeys: String, CodingKey { case policy }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        policy = (try? c.decodeIfPresent(ConversationSecretPolicy.self, forKey: .policy)) ?? nil
    }
}

// MARK: - Appels dans le fil

/// Un appel terminé, tel que le serveur le place dans le fil d'une conversation
/// (`GET /api/calls/history?conversationId=` et événement `call_event`). Aucun
/// message n'est stocké : l'app l'insère par date parmi les messages.
struct CallThreadEvent: Decodable, Identifiable, Equatable, Sendable {
    enum Mode: String, Sendable { case audio, video }
    enum Outcome: String, Sendable { case completed, missed, declined, cancelled }

    let callId: String
    let mode: Mode
    let outcome: Outcome
    let startedAt: Date
    let durationSec: Int?
    let callerId: String?

    var id: String { callId }

    private enum CodingKeys: String, CodingKey { case callId, mode, outcome, startedAt, durationSec, callerId }

    init(callId: String, mode: Mode, outcome: Outcome, startedAt: Date, durationSec: Int? = nil, callerId: String? = nil) {
        self.callId = callId
        self.mode = mode
        self.outcome = outcome
        self.startedAt = startedAt
        self.durationSec = durationSec
        self.callerId = callerId
    }

    /// Une entrée sans identifiant, issue connue ou date est ignorée par la
    /// lecture tolérante de la liste ; un mode inconnu se lit comme un appel vocal.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let callId = c.decodeFlexibleString(forKey: .callId),
              let outcome = c.decodeFlexibleString(forKey: .outcome).flatMap(Outcome.init(rawValue:)),
              let startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "call event"))
        }
        self.callId = callId
        self.outcome = outcome
        self.startedAt = startedAt
        mode = c.decodeFlexibleString(forKey: .mode).flatMap(Mode.init(rawValue:)) ?? .audio
        durationSec = (try? c.decodeIfPresent(Int.self, forKey: .durationSec)) ?? nil
        callerId = c.decodeFlexibleString(forKey: .callerId)
    }

    /// L'appel a été passé par ce compte.
    func isOutgoing(currentUserId: String?) -> Bool {
        guard let currentUserId, let callerId else { return false }
        return callerId == currentUserId
    }

    /// Manqué du point de vue de celui qui lit : un appel sonné sans réponse, ou
    /// raccroché par l'appelant avant qu'on décroche, se lit « manqué » chez l'appelé.
    func isMissedForReader(currentUserId: String?) -> Bool {
        guard !isOutgoing(currentUserId: currentUserId) else { return false }
        return outcome == .missed || outcome == .cancelled
    }

    /// Une durée courte et lisible, écrite par le système dans la langue de l'app : « 42 s », « 4 min », « 1 h et 5 min ».
    static func durationLabel(_ seconds: Int, locale: Locale = APIError.appLocale) -> String {
        let value = max(seconds, 1)
        // Minutes entières : « 1 min » jusqu'à 119 s, comme avant l'arrondi du système.
        let shown = value >= 60 ? value / 60 * 60 : value
        let units: Set<Duration.UnitsFormatStyle.Unit> = value >= 3_600 ? [.hours, .minutes] : (value >= 60 ? [.minutes] : [.seconds])
        return Duration.seconds(shown).formatted(
            .units(allowed: units, width: .abbreviated, maximumUnitCount: 2, zeroValueUnits: .hide).locale(locale)
        )
    }

    /// Phrase de la rangée du fil, selon l'issue de l'appel et qui l'a passé.
    func summary(currentUserId: String?) -> String {
        let outgoing = isOutgoing(currentUserId: currentUserId)
        let video = mode == .video
        switch outcome {
        case .completed:
            guard let durationSec, durationSec > 0 else {
                return video ? String(localized: "Appel vidéo") : String(localized: "Appel vocal")
            }
            let label = Self.durationLabel(durationSec)
            return video ? String(localized: "Appel vidéo · \(label)") : String(localized: "Appel vocal · \(label)")
        case .missed:
            if outgoing { return video ? String(localized: "Appel vidéo sans réponse") : String(localized: "Appel vocal sans réponse") }
            return video ? String(localized: "Appel vidéo manqué") : String(localized: "Appel vocal manqué")
        case .cancelled:
            if outgoing { return video ? String(localized: "Appel vidéo annulé") : String(localized: "Appel vocal annulé") }
            return video ? String(localized: "Appel vidéo manqué") : String(localized: "Appel vocal manqué")
        case .declined:
            return video ? String(localized: "Appel vidéo refusé") : String(localized: "Appel vocal refusé")
        }
    }

    var systemImage: String { mode == .video ? "video.fill" : "phone.fill" }
}

struct CallThreadHistoryPage: Decodable {
    let events: [CallThreadEvent]
    /// Date de départ de la page suivante, plus ancienne ; `nil` à la fin de l'historique.
    let nextBefore: String?

    private enum CodingKeys: String, CodingKey { case events, nextBefore }

    init(events: [CallThreadEvent], nextBefore: String?) {
        self.events = events
        self.nextBefore = nextBefore
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        events = c.decodeLossyArray([CallThreadEvent].self, forKey: .events)
        nextBefore = c.decodeFlexibleString(forKey: .nextBefore)
    }
}

/// Corps de l'événement `call_event` du flux d'une conversation.
struct CallThreadStreamPayload: Decodable {
    let conversationId: String?
    let call: CallThreadEvent?

    private enum CodingKeys: String, CodingKey { case conversationId, call }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conversationId = c.decodeFlexibleString(forKey: .conversationId)
        call = (try? c.decodeIfPresent(CallThreadEvent.self, forKey: .call)) ?? nil
    }
}

/// Où insérer les appels parmi les messages : devant le premier message plus
/// récent qu'eux, ou à la suite du dernier.
enum CallThreadPlacement {
    struct Result: Equatable {
        var before: [String: [CallThreadEvent]] = [:]
        var trailing: [CallThreadEvent] = []
        static let empty = Result()
    }

    /// `events` en ordre quelconque ; `messages` du plus ancien au plus récent.
    /// Un message sans date ne sert pas de repère.
    static func make(messages: [MessageItem], events: [CallThreadEvent]) -> Result {
        guard !events.isEmpty else { return .empty }
        let ordered = events.sorted { $0.startedAt != $1.startedAt ? $0.startedAt < $1.startedAt : $0.callId < $1.callId }
        var result = Result()
        var next = 0
        for message in messages {
            guard let date = message.createdAt else { continue }
            while next < ordered.count, ordered[next].startedAt <= date {
                result.before[message.id, default: []].append(ordered[next])
                next += 1
            }
            if next == ordered.count { break }
        }
        result.trailing = Array(ordered[next...])
        return result
    }

    /// Ajoute ou remplace par `callId` ; le résultat reste du plus récent au plus ancien.
    static func merge(_ existing: [CallThreadEvent], with incoming: [CallThreadEvent]) -> [CallThreadEvent] {
        var byId = Dictionary(existing.map { ($0.callId, $0) }, uniquingKeysWith: { _, new in new })
        for event in incoming { byId[event.callId] = event }
        return byId.values.sorted { $0.startedAt != $1.startedAt ? $0.startedAt > $1.startedAt : $0.callId > $1.callId }
    }
}

extension Date {
    /// « 1er déc. » en français : le format système écrit « 1 déc. ». Sans effet un autre jour ou hors du français.
    func sqFirstOfMonth(_ text: String, calendar: Calendar = .current, locale: Locale = .current) -> String {
        SignalFormatters.firstOfMonth(text, day: calendar.component(.day, from: self), locale: locale)
    }
}
