import CryptoKit
import Foundation

/// Messages v2 reçus et ouverts, gardés sur l'appareil (§4, §11, §13) : un
/// fichier par compte et par conversation, scellé en AES-GCM avec une clé du
/// trousseau propre à l'appareil, exclu des sauvegardes et effacé avec le
/// compte. Sur le modèle de `MessageDraftStore`. Le serveur ne garde que des
/// enveloppes : sans ce magasin, un message déjà vu ne se relirait plus,
/// puisque le registre le tient pour un doublon. Synchrone, sous verrou : il
/// s'écrit dans la mise à jour du registre, avant elle.
final class E2EEV2MessageStoreV2: @unchecked Sendable {
    static let keyService = "fr.signalquest.ios.e2ee-v2-messages"
    /// Messages affichables gardés : au-delà, les plus anciens tombent (par séquence du serveur),
    /// avec les réactions, éditions et votes qui les précèdent. Les réactions et votes ne comptent pas.
    static let maxMessages = 5_000
    /// Plafond de toutes les entrées gardées, pour qu'un flot de réactions ne gonfle pas le fichier.
    static let maxEntries = 4 * maxMessages

    struct Stored: Codable, Equatable, Sendable {
        let messageRef: String
        let envelopeId: String
        let sequence: Int64
        let senderUserId: String
        let senderDeviceId: String
        let clientRequestId: String
        let epochNumber: Int
        let serverTimeMs: Int64
        let serverTagB64: String
        let keyId: String
        let frankTagB64: String
        /// `TEXT`, `EDIT`, `DELETE`, `REACTION` ou `HISTORY_IMPORT` ; seuls les
        /// `TEXT` et les imports s'affichent.
        let kind: String
        let targetRef: String?
        let replyToRef: String?
        let sentAtMs: Int64
        let expiresAtMs: Int64?
        /// Charge exacte et `fk`, pour le signalement (§11) ; effacées avec le message.
        var payloadB64: String?
        var fkB64: String?
        /// Texte affiché : celui du message, ou de sa dernière édition autorisée.
        /// Pour une édition, son nouveau texte.
        var text: String?
        var editedAtMs: Int64?
        var deleted: Bool
        /// Réaction (D.16) : son emoji et `ADD` ou `REMOVE`. Absents des fichiers plus anciens.
        var emoji: String? = nil
        var reactionAction: String? = nil
        /// Import d'un message v1 (E2EE-AUTO §8) : sa source vérifiée, ou
        /// « illisible ». Jamais de texte : l'import n'est pas un dernier message.
        var historyImport: E2EEAutoHistoryImport.Record? = nil
    }

    struct Reaction: Equatable, Sendable {
        let userId: String
        let emoji: String
    }

    struct Snapshot: Equatable, Sendable {
        /// Séquence du dernier message lu : le curseur de la liste (E.3).
        let cursor: Int64
        /// Messages affichables, dans l'ordre du serveur.
        let messages: [Stored]
        /// Identités en équivoque : jamais affichées, l'utilisateur est prévenu.
        let equivocalRefs: Set<String>
        /// Réactions actives par message affiché non supprimé, dans l'ordre de leur ajout.
        var reactions: [String: [Reaction]] = [:]
        /// Votes et clôtures (révision 17) par sondage affiché non supprimé, dans l'ordre du serveur.
        var pollEvents: [String: [Stored]] = [:]
        /// Séquence jusqu'à laquelle l'historique n'est plus gardé ici (plafond atteint) : le serveur
        /// garde ces messages, mais cet appareil ne les affiche plus. Nil : rien n'a été écarté.
        var trimmedThroughSequence: Int64? = nil
        /// Prochaine échéance d'un éphémère du fichier, affiché ou non. Nil : aucun.
        var nextExpiryMs: Int64? = nil
        /// Dernière séquence de chaque membre, éditions et suppressions comprises : pour le serveur, elles
        /// comptent comme un message non lu. Ni réaction, ni vote, ni import, comme chez lui.
        var lastSequences: [String: Int64] = [:]
    }

    static let importKind = "HISTORY_IMPORT"
    private static let silentKinds: Set<String> = [importKind, "REACTION", "POLL_VOTE", "POLL_CLOSE"]
    /// Natures affichées dans le fil (révision 17 comprise) ; les autres modifient un message.
    static let displayedKinds: Set<String> = ["TEXT", "MEDIA", "AUDIO", "POLL", "CARD"]

    /// Plafond d'emojis actifs par (utilisateur, cible) : un 21e `ADD` est ignoré (D.16).
    static let maxReactionsPerUser = 20

    private struct ConversationFile: Codable, Equatable {
        var version = 1
        var cursor: Int64 = 0
        var messages: [String: Stored] = [:]
        var equivocal: Set<String> = []
        /// Message où la relève s'est arrêtée, et combien de fois de suite.
        var rereadSequence: Int64?
        var rereadCount: Int?
        /// Plus récente séquence écartée par le plafond ; absent des fichiers plus anciens.
        var trimmedThroughSequence: Int64?
    }

    private let rootURL: URL
    private let fileManager: FileManager
    private let keyStore: TokenStore
    /// Dossier des pièces déchiffrées ; nil : celui de l'app.
    private let mediaCacheRoot: URL?
    private static let lock = NSLock()

    init(rootURL: URL? = nil, fileManager: FileManager = .default, keyStore: TokenStore = KeychainStore(service: keyService),
         mediaCacheRoot: URL? = nil) {
        self.fileManager = fileManager
        self.keyStore = keyStore
        self.mediaCacheRoot = mediaCacheRoot
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.rootURL = support
                .appendingPathComponent("SignalQuestPrivate", isDirectory: true)
                .appendingPathComponent("e2ee-v2-messages", isDirectory: true)
        }
    }

    /// Messages `TEXT` affichables ; un message supprimé reste, sans texte ni
    /// charge, pour sa mention « supprimé ».
    func snapshot(conversationId: String, ownerScopeId: String, nowMs: Int64) throws -> Snapshot {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return try snapshotLocked(conversationId: conversationId, ownerScopeId: ownerScopeId, nowMs: nowMs)
    }

    /// Aperçu de la liste, gardé en mémoire seulement (jamais sur le disque) : il évite de relire et
    /// de déchiffrer tout le fichier d'une conversation à chaque rafraîchissement de la liste. Il
    /// tombe à chaque écriture ou effacement du fichier, et dès qu'un éphémère du fichier expire :
    /// la relecture le retire alors du disque.
    func latestPreview(
        conversationId: String, ownerScopeId: String, nowMs: Int64,
        make: ([Stored]) -> (envelopeId: String, text: String)?
    ) throws -> (envelopeId: String, text: String)? {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let key = fileURL(conversationId: conversationId, ownerScopeId: ownerScopeId).path
        if let cached = Self.previews[key], cached.expiresAtMs.map({ $0 > nowMs }) ?? true { return cached.value }
        let snapshot = try snapshotLocked(conversationId: conversationId, ownerScopeId: ownerScopeId, nowMs: nowMs)
        let value = make(snapshot.messages)
        // Le snapshot a pu réécrire le fichier (éphémère expiré) : l'entrée se pose après.
        Self.previews[key] = CachedPreview(value: value, expiresAtMs: snapshot.nextExpiryMs)
        return value
    }

    private struct CachedPreview {
        let value: (envelopeId: String, text: String)?
        let expiresAtMs: Int64?
    }

    /// Sous `lock`. Clé : chemin du fichier scellé (compte et conversation compris).
    nonisolated(unsafe) private static var previews: [String: CachedPreview] = [:]

    private func snapshotLocked(conversationId: String, ownerScopeId: String, nowMs: Int64) throws -> Snapshot {
        let stored = try read(conversationId: conversationId, ownerScopeId: ownerScopeId)
        let file = Self.expiring(stored, nowMs: nowMs)
        // Un éphémère expiré quitte le disque dès qu'on le voit expiré, pas à la
        // page suivante (relecture Android du 04/10).
        if file != stored {
            try write(file, conversationId: conversationId, ownerScopeId: ownerScopeId)
            forgetMedia(from: stored, to: file, ownerScopeId: ownerScopeId)
        }
        let visible = file.messages.values
            .filter {
                (Self.displayedKinds.contains($0.kind) || $0.kind == Self.importKind) && !file.equivocal.contains($0.messageRef)
                    && ($0.expiresAtMs.map { $0 > nowMs } ?? true)
            }
            .sorted { $0.sequence < $1.sequence }
        return Snapshot(
            cursor: file.cursor, messages: visible, equivocalRefs: file.equivocal,
            reactions: Self.reactions(file, shown: Set(visible.filter { !$0.deleted }.map(\.messageRef))),
            pollEvents: Self.pollEvents(file, polls: Set(visible.filter { !$0.deleted && $0.kind == "POLL" }.map(\.messageRef))),
            trimmedThroughSequence: file.trimmedThroughSequence,
            nextExpiryMs: file.messages.values.compactMap(\.expiresAtMs).filter { $0 > nowMs }.min(),
            lastSequences: file.messages.values.reduce(into: [:]) { last, message in
                guard !Self.silentKinds.contains(message.kind) else { return }
                last[message.senderUserId] = max(last[message.senderUserId] ?? 0, message.sequence)
            }
        )
    }

    /// Un vote ou une clôture dont le sondage n'est pas encore là attend, sans rien afficher.
    private static func pollEvents(_ file: ConversationFile, polls: Set<String>) -> [String: [Stored]] {
        var events: [String: [Stored]] = [:]
        for event in file.messages.values.sorted(by: { $0.sequence < $1.sequence })
        where ["POLL_VOTE", "POLL_CLOSE"].contains(event.kind) && !file.equivocal.contains(event.messageRef) && !event.deleted {
            guard let target = event.targetRef, polls.contains(target) else { continue }
            events[target, default: []].append(event)
        }
        return events
    }

    /// D.16 : par (utilisateur, cible, emoji), le dernier événement dans
    /// l'ordre du serveur l'emporte ; jamais `sentAtMs`, propre à chaque
    /// horloge. Une réaction dont la cible n'est pas encore là attend, sans
    /// rien afficher ; celle d'une cible supprimée ou expirée disparaît avec elle.
    private static func reactions(_ file: ConversationFile, shown: Set<String>) -> [String: [Reaction]] {
        let events = file.messages.values
            .filter { $0.kind == "REACTION" && !file.equivocal.contains($0.messageRef) }
            .sorted { $0.sequence < $1.sequence }
        var active: [String: [String: [String]]] = [:]
        for event in events {
            guard let target = event.targetRef, shown.contains(target), let emoji = event.emoji else { continue }
            var emojis = active[target]?[event.senderUserId] ?? []
            switch event.reactionAction {
            case E2EEV2ContentPayloadV2.ReactionAction.add.rawValue?:
                guard !emojis.contains(emoji), emojis.count < maxReactionsPerUser else { continue }
                emojis.append(emoji)
            case E2EEV2ContentPayloadV2.ReactionAction.remove.rawValue?:
                emojis.removeAll { $0 == emoji }
            default:
                continue
            }
            active[target, default: [:]][event.senderUserId] = emojis
        }
        var result: [String: [Reaction]] = [:]
        for (target, byUser) in active {
            let reactions = byUser.keys.sorted().flatMap { user in byUser[user]!.map { Reaction(userId: user, emoji: $0) } }
            if !reactions.isEmpty { result[target] = reactions }
        }
        return result
    }

    /// Garde une page reçue, puis avance le curseur. Les éditions et
    /// suppressions ne valent que venant de l'auteur du message visé, par
    /// utilisateur (§5.3) ; arrivées avant leur cible, elles s'appliquent quand
    /// elle arrive. À appeler avant d'écrire le registre : un arrêt entre les
    /// deux ne fait que relire la page.
    func apply(
        _ received: [E2EEV2ReceivedMessageV2],
        equivocal: [String],
        cursor: Int64,
        conversationId: String,
        ownerScopeId: String,
        nowMs: Int64
    ) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let stored = try read(conversationId: conversationId, ownerScopeId: ownerScopeId)
        var file = stored
        var touched: Set<String> = []
        // Une édition qui devient équivoque ne compte plus : sa cible se rejoue.
        for ref in Set(equivocal).subtracting(file.equivocal) {
            if let target = file.messages[ref]?.targetRef { touched.insert(target) }
        }
        file.equivocal.formUnion(equivocal)
        for message in received where file.messages[message.messageRef] == nil {
            let target: String?, text: String?
            var reaction: (emoji: String, action: String)?
            switch message.payload.body {
            case .text(let value): (target, text) = (nil, value)
            case .edit(let ref, let value): (target, text) = (ref, value)
            case .delete(let ref): (target, text) = (ref, nil)
            case .reaction(let ref, let emoji, let action):
                (target, text) = (ref, nil)
                reaction = (emoji, action.rawValue)
            case .historyImport:
                (target, text) = (nil, nil)
            // Compteurs déclarés (§7.9) : tenus par le registre, jamais par le fil.
            case .counterNotice:
                continue
            // Révision 17 : la légende ou la question en texte ; un vote ou une clôture vise son sondage.
            case .r17(let body):
                (target, text) = (Self.r17Target(body), Self.r17Text(body))
            }
            // Un message servi comme import sans en être un reste un import, illisible.
            let isImport = message.historyImport != nil
            file.messages[message.messageRef] = Stored(
                messageRef: message.messageRef, envelopeId: message.envelopeId, sequence: message.sequence,
                senderUserId: message.senderUserId, senderDeviceId: message.senderDeviceId,
                clientRequestId: message.clientRequestId, epochNumber: message.epochNumber,
                serverTimeMs: message.serverTimeMs, serverTagB64: message.serverTagB64, keyId: message.keyId,
                frankTagB64: message.frankTagB64, kind: isImport ? Self.importKind : message.payload.body.kind,
                targetRef: isImport ? nil : target,
                replyToRef: message.payload.replyToRef, sentAtMs: message.payload.sentAtMs,
                expiresAtMs: message.expiresAtMs, payloadB64: message.payloadBytes.base64EncodedString(),
                fkB64: message.fk.base64EncodedString(), text: text, editedAtMs: nil, deleted: false,
                emoji: isImport ? nil : reaction?.emoji, reactionAction: isImport ? nil : reaction?.action,
                historyImport: message.historyImport
            )
            touched.insert(target ?? message.messageRef)
        }
        for ref in touched { Self.settle(ref, in: &file.messages, equivocal: file.equivocal) }
        file = Self.expiring(file, nowMs: nowMs)
        file.cursor = max(file.cursor, cursor)
        Self.trim(&file)
        try write(file, conversationId: conversationId, ownerScopeId: ownerScopeId)
        forgetMedia(from: stored, to: file, ownerScopeId: ownerScopeId)
    }

    /// Un message supprimé, expiré ou écarté perd aussi ses pièces déjà déchiffrées sur cet appareil,
    /// sauf celles qu'un autre message gardé ici cite encore (transfert : même pièce, même clé).
    /// Transférée dans une autre conversation, la pièce s'y retélécharge à l'ouverture : le serveur la
    /// garde tant qu'un message la cite.
    private func forgetMedia(from before: ConversationFile, to after: ConversationFile, ownerScopeId: String) {
        let gone = before.messages.values.filter { $0.payloadB64 != nil && after.messages[$0.messageRef]?.payloadB64 == nil }
        guard !gone.isEmpty else { return }
        let cited = Set(after.messages.values.filter { $0.payloadB64 != nil }.flatMap(Self.blobIds))
        let blobIds = gone.flatMap(Self.blobIds).filter { !cited.contains($0) }
        guard !blobIds.isEmpty else { return }
        E2EEAutoMediaCache.remove(blobIds: blobIds, ownerScopeId: ownerScopeId, rootURL: mediaCacheRoot)
    }

    private static func blobIds(_ stored: Stored) -> [String] {
        switch stored.kind {
        case "MEDIA", "AUDIO", "CARD": return r17Body(stored)?.blobIds ?? []
        case importKind: return historyImportBody(stored)?.attachments.map(\.blobId) ?? []
        default: return []
        }
    }

    /// Plafond sur les messages affichables (pas sur leurs réactions) : tout ce qui précède le plus
    /// ancien gardé tombe, et la séquence écartée reste notée pour que l'écran puisse le dire.
    private static func trim(_ file: inout ConversationFile) {
        var cutoff: Int64?
        let shown = file.messages.values
            .filter { displayedKinds.contains($0.kind) || $0.kind == importKind }
            .map(\.sequence).sorted(by: >)
        if shown.count > maxMessages { cutoff = shown[maxMessages] }
        if file.messages.count > maxEntries {
            let all = file.messages.values.map(\.sequence).sorted(by: >)
            cutoff = max(cutoff ?? 0, all[maxEntries])
        }
        guard let cutoff else { return }
        file.messages = file.messages.filter { $0.value.sequence > cutoff }
        file.trimmedThroughSequence = max(file.trimmedThroughSequence ?? 0, cutoff)
    }

    /// L'état à l'instant `nowMs` (§13, D.8) : un message éphémère expiré part
    /// avec ses éditions ; une édition expirée cesse de compter et sa cible se
    /// rejoue. `apply` l'écrit ; `snapshot` et `reportGroups` le calculent sans
    /// attendre la relève suivante, pour qu'affichage et signalement suivent
    /// l'heure.
    private static func expiring(_ file: ConversationFile, nowMs: Int64) -> ConversationFile {
        let expired = file.messages.values.filter { $0.expiresAtMs.map { $0 <= nowMs } ?? false }
        guard !expired.isEmpty else { return file }
        var file = file
        let expiredRefs = Set(expired.map(\.messageRef))
        let expiredTexts = Set(expired.filter { displayedKinds.contains($0.kind) }.map(\.messageRef))
        let replayed = Set(expired.compactMap(\.targetRef)).subtracting(expiredTexts)
        file.messages = file.messages.filter {
            !expiredRefs.contains($0.key) && !($0.value.targetRef.map(expiredTexts.contains) ?? false)
        }
        for ref in replayed { settle(ref, in: &file.messages, equivocal: file.equivocal) }
        return file
    }

    /// Rejoue sur un message ses éditions et sa suppression autorisées, dans
    /// l'ordre de leur envoi, en repartant de son texte d'origine : une édition
    /// expirée ou équivoque cesse de compter. Une suppression efface texte et
    /// charge, ceux du message comme ceux de ses éditions, même arrivées après
    /// elle. Une action d'un autre membre est ignorée et gardée sans contenu (§5.3).
    private static func settle(_ ref: String, in messages: inout [String: Stored], equivocal: Set<String>) {
        guard var target = messages[ref], displayedKinds.contains(target.kind) else { return }
        let related = messages.values.filter { $0.targetRef == ref }
        // Seules les éditions et suppressions sont réservées à l'auteur : une
        // réaction ou un vote d'un autre membre, au jalon B, gardera son contenu.
        erase(related.filter { $0.senderUserId != target.senderUserId && ["EDIT", "DELETE"].contains($0.kind) }, in: &messages)
        let actions = related
            .filter { $0.senderUserId == target.senderUserId && !equivocal.contains($0.messageRef) }
            .sorted { ($0.sentAtMs, $0.sequence) < ($1.sentAtMs, $1.sequence) }
        // Message supprimé : toutes ses éditions par son auteur partent, même
        // équivoques (§11) ; il ne reste rien de leur charge.
        let ownEdits = related.filter { $0.senderUserId == target.senderUserId && $0.kind == "EDIT" }
        guard !target.deleted else {
            erase(ownEdits, in: &messages)
            return
        }
        target.text = originalText(of: target)
        target.editedAtMs = nil
        for action in actions {
            if action.kind == "DELETE" {
                target.text = nil
                target.payloadB64 = nil
                target.fkB64 = nil
                target.deleted = true
                erase(ownEdits, in: &messages)
                break
            }
            // Une pièce jointe, un vocal, un sondage ou une carte ne se modifient pas (§7.7).
            if action.kind == "EDIT", target.kind == "TEXT" {
                target.text = action.text
                target.editedAtMs = action.sentAtMs
            }
        }
        messages[ref] = target
    }

    private static func originalText(of stored: Stored) -> String? {
        guard let data = stored.payloadB64.flatMap({ Data(base64Encoded: $0) }),
              let payload = try? E2EEV2ContentPayloadV2.parse(data) else { return stored.text }
        switch payload.body {
        case .text(let value): return value
        case .r17(let body): return r17Text(body)
        default: return stored.text
        }
    }

    private static func r17Text(_ body: E2EEAutoContentR17.Body) -> String? {
        switch body {
        case .media(let caption, _), .audio(let caption, _, _, _): return caption
        case .poll(let question, _, _, _): return question
        case .card, .pollVote, .pollClose: return nil
        }
    }

    private static func r17Target(_ body: E2EEAutoContentR17.Body) -> String? {
        switch body {
        case .pollVote(let ref, _), .pollClose(let ref): return ref
        case .media, .audio, .poll, .card: return nil
        }
    }

    /// Le contenu révision 17 d'un message gardé, relu de sa charge ; `nil` après sa suppression.
    /// Corps d'un import v1 gardé (§8) : ses pièces s'affichent comme celles d'un média.
    static func historyImportBody(_ stored: Stored) -> E2EEV2HistoryImportBody? {
        guard let data = stored.payloadB64.flatMap({ Data(base64Encoded: $0) }),
              let payload = try? E2EEV2ContentPayloadV2.parse(data), case .historyImport(let body) = payload.body else { return nil }
        return body
    }

    static func r17Body(_ stored: Stored) -> E2EEAutoContentR17.Body? {
        guard let data = stored.payloadB64.flatMap({ Data(base64Encoded: $0) }),
              let payload = try? E2EEV2ContentPayloadV2.parse(data), case .r17(let body) = payload.body else { return nil }
        return body
    }

    private static func erase(_ edits: [Stored], in messages: inout [String: Stored]) {
        for edit in edits {
            var erased = edit
            erased.text = nil
            erased.payloadB64 = nil
            erased.fkB64 = nil
            messages[edit.messageRef] = erased
        }
    }

    /// Avance le curseur de la liste (E.3), jamais en arrière. Séparé de
    /// `apply`, gardé avant le registre : la relève ne le pousse qu'après la
    /// page, jusqu'au premier message à relire.
    func advanceCursor(to cursor: Int64, conversationId: String, ownerScopeId: String) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var file = try read(conversationId: conversationId, ownerScopeId: ownerScopeId)
        guard cursor > file.cursor else { return }
        file.cursor = cursor
        try write(file, conversationId: conversationId, ownerScopeId: ownerScopeId)
    }

    /// Remet le curseur au début (clé d'époque confirmée après coup, §2.8) :
    /// la liste se relit ; les messages déjà gardés y sont des doublons.
    func rewindCursor(conversationId: String, ownerScopeId: String) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var file = try read(conversationId: conversationId, ownerScopeId: ownerScopeId)
        guard file.cursor > 0 || file.rereadSequence != nil else { return }
        file.cursor = 0
        file.rereadSequence = nil
        file.rereadCount = nil
        try write(file, conversationId: conversationId, ownerScopeId: ownerScopeId)
    }

    /// Compte les arrêts de la relève sur un même message : au-delà d'une
    /// borne, elle le dépasse, pour qu'aucun message ne bloque la conversation.
    func noteReread(sequence: Int64, conversationId: String, ownerScopeId: String) throws -> Int {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var file = try read(conversationId: conversationId, ownerScopeId: ownerScopeId)
        let count = file.rereadSequence == sequence ? (file.rereadCount ?? 0) + 1 : 1
        file.rereadSequence = sequence
        file.rereadCount = count
        try write(file, conversationId: conversationId, ownerScopeId: ownerScopeId)
        return count
    }

    /// Ce qu'un signalement peut porter d'un message (§11, v0.4.11).
    struct ReportGroup: Equatable, Sendable {
        /// La version affichée : sa dernière édition retenue, ou le message
        /// lui-même s'il n'a pas été modifié. Elle part toujours.
        let displayed: E2EEV2ReceivedMessageV2
        /// Le reste de son histoire, le plus utile d'abord : l'original, puis
        /// les éditions intermédiaires de la plus récente à la plus ancienne.
        let history: [E2EEV2ReceivedMessageV2]
    }

    /// Les messages choisis, gardés avec leur charge exacte et `fk`. Rien pour
    /// un message supprimé, expiré, en équivoque, dont une charge manque, ou
    /// dont le texte affiché ne correspond plus à une version gardée.
    func reportGroups(
        _ refs: [String], conversationId: String, ownerScopeId: String, nowMs: Int64
    ) throws -> [String: ReportGroup] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let file = Self.expiring(try read(conversationId: conversationId, ownerScopeId: ownerScopeId), nowMs: nowMs)
        func kept(_ stored: Stored) -> E2EEV2ReceivedMessageV2? {
            guard !file.equivocal.contains(stored.messageRef), stored.expiresAtMs.map({ $0 > nowMs }) ?? true,
                  let payloadBytes = stored.payloadB64.flatMap({ Data(base64Encoded: $0) }),
                  let fk = stored.fkB64.flatMap({ Data(base64Encoded: $0) }),
                  let payload = try? E2EEV2ContentPayloadV2.parse(payloadBytes) else { return nil }
            return E2EEV2ReceivedMessageV2(
                envelopeId: stored.envelopeId, sequence: stored.sequence, messageRef: stored.messageRef,
                senderUserId: stored.senderUserId, senderDeviceId: stored.senderDeviceId,
                clientRequestId: stored.clientRequestId, epochNumber: stored.epochNumber,
                frankTagB64: stored.frankTagB64, serverTagB64: stored.serverTagB64, serverTimeMs: stored.serverTimeMs,
                keyId: stored.keyId, payload: payload, payloadBytes: payloadBytes, fk: fk, expiresAtMs: stored.expiresAtMs
            )
        }
        var groups: [String: ReportGroup] = [:]
        for ref in refs {
            guard let stored = file.messages[ref], stored.kind == "TEXT", !stored.deleted,
                  let original = kept(stored) else { continue }
            let edits = file.messages.values
                .filter { $0.kind == "EDIT" && $0.targetRef == ref && $0.senderUserId == stored.senderUserId }
                .sorted { ($0.sentAtMs, $0.sequence) < ($1.sentAtMs, $1.sequence) }
                .compactMap(kept)
            let displayed = edits.last ?? original
            // Ce que l'utilisateur voit doit être la version qui part.
            guard Self.text(of: displayed) == stored.text else { continue }
            groups[ref] = ReportGroup(
                displayed: displayed, history: edits.isEmpty ? [] : [original] + edits.dropLast().reversed()
            )
        }
        return groups
    }

    private static func text(of message: E2EEV2ReceivedMessageV2) -> String? {
        switch message.payload.body {
        case .text(let value), .edit(_, let value): return value
        case .delete, .reaction, .historyImport, .r17, .counterNotice: return nil
        }
    }

    /// Un message gardé tel quel, édition ou suppression comprises (tests).
    func stored(_ ref: String, conversationId: String, ownerScopeId: String) throws -> Stored? {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return try read(conversationId: conversationId, ownerScopeId: ownerScopeId).messages[ref]
    }

    /// Efface le fichier scellé d'UNE conversation (« Effacer de cet iPhone ») et ses pièces déchiffrées.
    func remove(conversationId: String, ownerScopeId: String) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let url = fileURL(conversationId: conversationId, ownerScopeId: ownerScopeId)
        // Un fichier illisible s'efface quand même : ses pièces, elles, partent avec le cache.
        if let stored = try? read(conversationId: conversationId, ownerScopeId: ownerScopeId) {
            forgetMedia(from: stored, to: ConversationFile(), ownerScopeId: ownerScopeId)
        }
        Self.previews[url.path] = nil
        if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
    }

    func purge(ownerScopeId: String) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let directory = rootURL.appendingPathComponent(Self.digest(ownerScopeId), isDirectory: true)
        Self.previews = Self.previews.filter { !$0.key.hasPrefix(directory.path + "/") }
        if fileManager.fileExists(atPath: directory.path) { try fileManager.removeItem(at: directory) }
        try keyStore.remove(Self.digest(ownerScopeId))
    }

    // MARK: Fichiers scellés

    private func read(conversationId: String, ownerScopeId: String) throws -> ConversationFile {
        let url = fileURL(conversationId: conversationId, ownerScopeId: ownerScopeId)
        guard fileManager.fileExists(atPath: url.path) else { return ConversationFile() }
        let key = try sealingKey(ownerScopeId: ownerScopeId, create: false)
        guard let key, let box = try? AES.GCM.SealedBox(combined: Data(contentsOf: url)),
              let clear = try? AES.GCM.open(box, using: key, authenticating: Data(conversationId.utf8)),
              let file = try? JSONDecoder().decode(ConversationFile.self, from: clear), file.version == 1 else {
            throw E2EEV2ConversationStateStore.Failure.invalidRecord
        }
        return file
    }

    private func write(_ file: ConversationFile, conversationId: String, ownerScopeId: String) throws {
        let url = fileURL(conversationId: conversationId, ownerScopeId: ownerScopeId)
        Self.previews[url.path] = nil
        let directory = url.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var root = rootURL
            try? root.setResourceValues(values)
        }
        guard let key = try sealingKey(ownerScopeId: ownerScopeId, create: true) else {
            throw E2EEV2ConversationStateStore.Failure.invalidRecord
        }
        let sealed = try AES.GCM.seal(JSONEncoder().encode(file), using: key, authenticating: Data(conversationId.utf8))
        guard let combined = sealed.combined else { throw E2EEV2ConversationStateStore.Failure.invalidRecord }
        try combined.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Une clé par compte, propre à l'appareil, lisible seulement déverrouillé.
    private func sealingKey(ownerScopeId: String, create: Bool) throws -> SymmetricKey? {
        let name = Self.digest(ownerScopeId)
        if let stored = try keyStore.string(for: name), let data = Data(base64Encoded: stored), data.count == 32 {
            return SymmetricKey(data: data)
        }
        guard create else { return nil }
        let key = SymmetricKey(size: .bits256)
        try keyStore.set(key.withUnsafeBytes { Data($0) }.base64EncodedString(), for: name, accessibility: .whenUnlocked)
        return key
    }

    private func fileURL(conversationId: String, ownerScopeId: String) -> URL {
        rootURL.appendingPathComponent(Self.digest(ownerScopeId), isDirectory: true)
            .appendingPathComponent(Self.digest(conversationId) + ".sealed")
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
