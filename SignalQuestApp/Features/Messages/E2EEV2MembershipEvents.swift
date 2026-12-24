import SwiftUI

/// Message système vérifié d'une conversation v2 (§2.5, §2.7, D.4) : ce que dit
/// la chaîne d'appartenance gardée par l'appareil, déjà vérifiée, jamais ce
/// qu'annonce le serveur. La genèse se résume à qui a activé le chiffrement et,
/// dans un groupe, à ses admins : un nouvel arrivant voit la conversation que
/// fixent les signatures, et qui l'y a fait entrer (premier contact, §3.5).
struct E2EEV2MembershipEvent: Equatable, Identifiable {
    enum Kind: Equatable {
        case enabled(by: String)
        case admins([String])
        case added(String, by: String)
        case removed(String, by: String)
        case left(String)
        case madeAdmin(String, by: String)
        case adminRoleRemoved(String, by: String)
        case browsersExcluded(by: String)
        case browsersAllowed(by: String)
    }

    /// Changement signé qui l'annonce : l'ordre des événements est celui de la chaîne.
    let changeNumber: Int
    let kind: Kind
    /// Heure signée par l'auteur du changement (D.4), pour placer l'événement
    /// dans le fil.
    let atMs: Int64
    let text: String
    /// Noms à mettre en graisse plus forte dans la phrase.
    var highlights: [String] = []
    /// L'auteur est le lecteur : le premier mot de la phrase (« Tu », « You ») est en graisse plus forte.
    var emphasizesLeadingWord = false
    /// Distingue la reprise d'une ligne placée avant l'arrivée du lecteur.
    var idSuffix = ""

    var id: String { "membership-\(changeNumber)\(idSuffix)" }
}

enum E2EEV2MembershipEvents {
    /// La chaîne gardée, vérifiée quand l'appareil l'a acceptée, relue en changements.
    static func changes(from chain: [E2EEV2SignedString]) throws -> [E2EEV2MembershipChange] {
        var previous: String?
        return try chain.map { item in
            let change = try E2EEV2MembershipChange.parse(item.canonical, previousCanonical: previous)
            previous = item.canonical
            return change
        }
    }

    /// `members` : nom de chaque utilisateur, comme pour le fil. Un changement
    /// sans effet (rôle déjà tenu, réglage déjà en place) n'annonce rien.
    static func present(
        _ changes: [E2EEV2MembershipChange],
        genesisLength: Int,
        isGroup: Bool,
        ownUserId: String,
        members: [String: MessageUser],
        bundle: Bundle = .main
    ) -> [E2EEV2MembershipEvent] {
        let names = Names(ownUserId: ownUserId, members: members, bundle: bundle)
        let genesisAdmins = changes
            .filter { $0.changeNumber <= genesisLength && $0.action == "ROLE_ADMIN" }
            .map(\.targetUserId)
        var events: [E2EEV2MembershipEvent] = []
        var admins = Set(genesisAdmins)
        var excludesWeb = false
        for change in changes {
            let actor = change.actorUserId, target = change.targetUserId
            var kind: E2EEV2MembershipEvent.Kind?
            if change.changeNumber <= genesisLength {
                switch change.action {
                case "ADD" where change.changeNumber == 1: kind = .enabled(by: actor)
                case "ROLE_ADMIN" where target == genesisAdmins.first: kind = .admins(genesisAdmins)
                case "EXCLUDE_WEB_ON": excludesWeb = true; kind = .browsersExcluded(by: actor)
                default: break
                }
            } else {
                switch change.action {
                case "ADD": kind = .added(target, by: actor)
                case "REMOVE": admins.remove(target); kind = .removed(target, by: actor)
                case "LEAVE": admins.remove(actor); kind = .left(actor)
                case "ROLE_ADMIN" where !admins.contains(target):
                    admins.insert(target); kind = .madeAdmin(target, by: actor)
                case "ROLE_MEMBER" where admins.contains(target):
                    admins.remove(target); kind = .adminRoleRemoved(target, by: actor)
                case "EXCLUDE_WEB_ON" where !excludesWeb: excludesWeb = true; kind = .browsersExcluded(by: actor)
                case "EXCLUDE_WEB_OFF" where excludesWeb: excludesWeb = false; kind = .browsersAllowed(by: actor)
                default: break
                }
            }
            if let kind {
                let emphasis = names.emphasis(kind)
                events.append(E2EEV2MembershipEvent(
                    changeNumber: change.changeNumber, kind: kind, atMs: change.createdAtMs,
                    text: names.text(kind, isGroup: isGroup),
                    highlights: emphasis.names, emphasizesLeadingWord: emphasis.ownSubject
                ))
            }
        }
        return events
    }

    /// Les phrases se tournent sans accord de genre : « t’a fait entrer »,
    /// « t’a donné le rôle d’admin », jamais « t’a ajouté(e) ».
    private struct Names {
        let ownUserId: String
        let members: [String: MessageUser]
        let bundle: Bundle

        func isOwn(_ userId: String) -> Bool { userId == ownUserId }

        /// En tête de phrase.
        func subject(_ userId: String) -> String {
            name(userId) ?? String(localized: "Un membre", bundle: bundle)
        }

        func object(_ userId: String) -> String {
            name(userId) ?? String(localized: "un membre", bundle: bundle)
        }

        private func name(_ userId: String) -> String? {
            members[userId]?.knownName
        }

        /// Les noms écrits dans la phrase, et si le lecteur en est le sujet.
        func emphasis(_ kind: E2EEV2MembershipEvent.Kind) -> (names: [String], ownSubject: Bool) {
            let subjectId: String?
            let ids: [String]
            switch kind {
            case .enabled(let by), .browsersExcluded(let by), .browsersAllowed(let by): subjectId = by; ids = [by]
            case .admins(let userIds): subjectId = nil; ids = userIds
            case .added(let user, let by), .removed(let user, let by),
                 .madeAdmin(let user, let by), .adminRoleRemoved(let user, let by): subjectId = by; ids = [by, user]
            case .left(let user): subjectId = user; ids = [user]
            }
            let names = ids.filter { !isOwn($0) }.map { $0 == subjectId ? subject($0) : object($0) }
            return (names, subjectId.map(isOwn) ?? false)
        }

        func text(_ kind: E2EEV2MembershipEvent.Kind, isGroup: Bool) -> String {
            switch kind {
            case .enabled(let by):
                return isOwn(by)
                    ? String(localized: "Tu as créé la conversation.", bundle: bundle)
                    : String(localized: "\(subject(by)) a créé la conversation.", bundle: bundle)
            case .admins(let userIds):
                let list = userIds
                    .map { isOwn($0) ? String(localized: "toi", bundle: bundle) : object($0) }
                    .joined(separator: ", ")
                return String(localized: "Admins : \(list).", bundle: bundle)
            case .added(let user, let by):
                if isOwn(by) { return String(localized: "Tu as ajouté \(object(user)).", bundle: bundle) }
                if isOwn(user) { return String(localized: "\(subject(by)) t’a fait entrer dans le groupe.", bundle: bundle) }
                return String(localized: "\(subject(by)) a ajouté \(object(user)).", bundle: bundle)
            case .removed(let user, let by):
                if isOwn(by) { return String(localized: "Tu as retiré \(object(user)) du groupe.", bundle: bundle) }
                if isOwn(user) { return String(localized: "\(subject(by)) t’a fait sortir du groupe.", bundle: bundle) }
                return String(localized: "\(subject(by)) a retiré \(object(user)) du groupe.", bundle: bundle)
            case .left(let user):
                if isGroup {
                    return isOwn(user)
                        ? String(localized: "Tu as quitté le groupe.", bundle: bundle)
                        : String(localized: "\(subject(user)) a quitté le groupe.", bundle: bundle)
                }
                return isOwn(user)
                    ? String(localized: "Tu as quitté la conversation.", bundle: bundle)
                    : String(localized: "\(subject(user)) a quitté la conversation.", bundle: bundle)
            case .madeAdmin(let user, let by):
                if isOwn(by) { return String(localized: "Tu as nommé \(object(user)) admin.", bundle: bundle) }
                if isOwn(user) { return String(localized: "\(subject(by)) t’a donné le rôle d’admin.", bundle: bundle) }
                return String(localized: "\(subject(by)) a nommé \(object(user)) admin.", bundle: bundle)
            case .adminRoleRemoved(let user, let by) where user == by:
                return isOwn(by)
                    ? String(localized: "Tu as renoncé au rôle d’admin.", bundle: bundle)
                    : String(localized: "\(subject(by)) a renoncé au rôle d’admin.", bundle: bundle)
            case .adminRoleRemoved(let user, let by):
                if isOwn(by) { return String(localized: "Tu as retiré le rôle d’admin à \(object(user)).", bundle: bundle) }
                if isOwn(user) { return String(localized: "\(subject(by)) t’a retiré le rôle d’admin.", bundle: bundle) }
                return String(localized: "\(subject(by)) a retiré le rôle d’admin à \(object(user)).", bundle: bundle)
            case .browsersExcluded(let by):
                return isOwn(by)
                    ? String(localized: "Tu as exclu les navigateurs de cette conversation.", bundle: bundle)
                    : String(localized: "\(subject(by)) a exclu les navigateurs de cette conversation.", bundle: bundle)
            case .browsersAllowed(let by):
                return isOwn(by)
                    ? String(localized: "Tu as de nouveau autorisé les navigateurs dans cette conversation.", bundle: bundle)
                    : String(localized: "\(subject(by)) a de nouveau autorisé les navigateurs dans cette conversation.", bundle: bundle)
            }
        }
    }
}


// MARK: Lignes du fil

extension E2EEV2MembershipEvents {
    /// La chaîne gardée, relue une fois : prête à devenir des lignes du fil.
    struct Input: Equatable {
        let changes: [E2EEV2MembershipChange]
        let genesisLength: Int
    }

    /// Écart toléré entre l'heure signée de la création et l'heure du serveur du premier message.
    static let clockToleranceMs: Int64 = 60_000
    /// Au-delà, la conversation existait déjà avant sa création signée (migration) : la ligne est tue.
    static let creationWindowMs: Int64 = 10 * 60_000

    /// `nil` quand la chaîne est vide ou illisible : le fil n'affiche rien et continue.
    static func input(chain: [E2EEV2SignedString], genesisLength: Int) -> Input? {
        guard genesisLength >= 1, !chain.isEmpty, let changes = try? changes(from: chain) else { return nil }
        return Input(changes: changes, genesisLength: genesisLength)
    }

    /// Les lignes grises du fil v2, tirées de la chaîne gardée et vérifiée, jamais de ce
    /// qu'annonce le serveur. Règles communes avec Android : la création et les admins
    /// seulement en tête de fil ; qui arrive plus tard ne voit pas ce qui précède son
    /// arrivée, ni ce qui s'est passé pendant son absence ; pas de changement de rôle ;
    /// en tête-à-tête, seulement les navigateurs. `firstMessageMs` : le plus ancien message
    /// affiché ; `reachedStart` : plus rien de plus ancien à charger ni à retrouver.
    /// `conversationCreatedAtMs` peut taire la création, jamais la prouver.
    static func thread(
        _ input: Input,
        isGroup: Bool,
        ownUserId: String,
        members: [String: MessageUser],
        firstMessageMs: Int64?,
        reachedStart: Bool,
        conversationCreatedAtMs: Int64?,
        bundle: Bundle = .main
    ) -> [E2EEV2MembershipEvent] {
        let events = present(
            input.changes, genesisLength: input.genesisLength, isGroup: isGroup, ownUserId: ownUserId,
            members: members, bundle: bundle
        )
        // Le lecteur était-il membre juste avant chaque changement ?
        var inChain = Set<String>()
        var wasMember: [Int: Bool] = [:]
        for change in input.changes {
            wasMember[change.changeNumber] = inChain.contains(ownUserId)
            switch change.action {
            case "ADD": inChain.insert(change.targetUserId)
            case "REMOVE": inChain.remove(change.targetUserId)
            case "LEAVE": inChain.remove(change.actorUserId)
            default: break
            }
        }
        var lines: [E2EEV2MembershipEvent] = []
        var lastBrowsers: (event: E2EEV2MembershipEvent, visible: Bool)?
        for event in events {
            let inside = wasMember[event.changeNumber] ?? false
            var visible: Bool
            switch event.kind {
            case .enabled, .admins:
                let startsThread = firstMessageMs.map { $0 + clockToleranceMs >= event.atMs } ?? true
                let recent = conversationCreatedAtMs.map { event.atMs - $0 <= creationWindowMs } ?? true
                visible = isGroup && reachedStart && startsThread && recent
            case .added(let user, _):
                visible = isGroup && (inside || user == ownUserId)
            case .removed, .left:
                visible = isGroup && inside
            case .madeAdmin, .adminRoleRemoved:
                visible = false
            case .browsersExcluded, .browsersAllowed:
                visible = inside
            }
            // Une ligne plus ancienne que ce qui est affiché serait mal placée : elle revient avec les messages.
            if !reachedStart, let first = firstMessageMs, event.atMs < first { visible = false }
            // Arrivé quand les navigateurs étaient exclus : la ligne se place juste avant l'arrivée.
            if visible, case .added(let user, _) = event.kind, user == ownUserId,
               let last = lastBrowsers, !last.visible, case .browsersExcluded = last.event.kind {
                lines.append(E2EEV2MembershipEvent(
                    changeNumber: last.event.changeNumber, kind: last.event.kind, atMs: event.atMs,
                    text: last.event.text, highlights: last.event.highlights,
                    emphasizesLeadingWord: last.event.emphasizesLeadingWord, idSuffix: "-arrivee\(event.changeNumber)"
                ))
            }
            switch event.kind {
            case .browsersExcluded, .browsersAllowed: lastBrowsers = (event, visible)
            default: break
            }
            if visible { lines.append(event) }
        }
        return lines
    }

    /// Morceaux de la phrase, les noms en graisse plus forte.
    static func segments(of event: E2EEV2MembershipEvent) -> [(text: String, bold: Bool)] {
        let text = event.text
        var ranges: [Range<String.Index>] = []
        if event.emphasizesLeadingWord {
            let word = text.prefix { !$0.isWhitespace }
            if !word.isEmpty { ranges.append(text.startIndex..<word.endIndex) }
        }
        for name in event.highlights where !name.isEmpty {
            var from = text.startIndex
            while from < text.endIndex, let found = text.range(of: name, range: from..<text.endIndex) {
                ranges.append(found)
                from = found.upperBound
            }
        }
        // Triées, sans recouvrement.
        var merged: [Range<String.Index>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound < last.upperBound {
                if range.upperBound > last.upperBound { merged[merged.count - 1] = last.lowerBound..<range.upperBound }
            } else {
                merged.append(range)
            }
        }
        var parts: [(text: String, bold: Bool)] = []
        var cursor = text.startIndex
        for range in merged {
            if cursor < range.lowerBound { parts.append((String(text[cursor..<range.lowerBound]), false)) }
            parts.append((String(text[range]), true))
            cursor = range.upperBound
        }
        if cursor < text.endIndex { parts.append((String(text[cursor...]), false)) }
        return parts
    }
}

/// Lignes placées par heure signée : devant le premier message plus récent, ou à la suite.
struct E2EEV2MembershipEventPlacement: Equatable {
    var before: [String: [E2EEV2MembershipEvent]] = [:]
    var trailing: [E2EEV2MembershipEvent] = []

    static func make(messages: [MessageItem], events: [E2EEV2MembershipEvent]) -> E2EEV2MembershipEventPlacement {
        var placement = E2EEV2MembershipEventPlacement()
        for event in events {
            let date = Date(timeIntervalSince1970: TimeInterval(event.atMs) / 1_000)
            if let next = messages.first(where: { ($0.createdAt ?? .distantPast) > date }) {
                placement.before[next.id, default: []].append(event)
            } else {
                placement.trailing.append(event)
            }
        }
        return placement
    }
}

/// Une ligne grise centrée, sans pastille ni avatar. VoiceOver lit la phrase entière une fois.
struct E2EEV2MembershipLine: View {
    let event: E2EEV2MembershipEvent

    var body: some View {
        E2EEV2MembershipEvents.segments(of: event)
            .reduce(Text(verbatim: "")) { whole, part in
                whole + Text(verbatim: part.text).font(part.bold ? SQType.subhead(.semibold) : SQType.subhead(.regular))
            }
            .foregroundStyle(SQColor.labelSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, SQSpace.sm)
            .padding(.horizontal, SQSpace.md)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: event.text))
            .accessibilityIdentifier("conversation.membershipEvent")
    }
}

extension E2EEV2MessagingRuntime {
    /// La chaîne d'appartenance gardée de la conversation, relue pour le fil ; `nil` si elle manque
    /// ou ne se lit pas.
    func membershipInput(conversationId: String) -> E2EEV2MembershipEvents.Input? {
        guard readsEnabled, let parts = current() else { return nil }
        let namespace = parts.session.ownerNamespace
        guard let chain = try? parts.stateStore.membershipChain(conversationId: conversationId, ownerNamespace: namespace),
              let genesis = try? parts.stateStore.genesis(conversationId: conversationId, ownerNamespace: namespace)
        else { return nil }
        return E2EEV2MembershipEvents.input(chain: chain, genesisLength: genesis.membershipChangeNumber)
    }
}
