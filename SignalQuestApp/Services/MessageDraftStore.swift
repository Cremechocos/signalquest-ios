import CryptoKit
import Foundation

/// Brouillons de messagerie, un par conversation : ce qu'on avait commencé à
/// écrire revient quand on rouvre la conversation (plan 3, vague 1).
///
/// Sur le modèle de `CustomSiteOutboxStore` : un fichier par compte, scellé en
/// AES-GCM avec une clé du trousseau propre à l'appareil, et exclu des
/// sauvegardes. Un brouillon de conversation chiffrée ne passe donc jamais en
/// clair par UserDefaults ni par une sauvegarde (spec du chiffrement, §13).
/// Rien ne part au serveur.
actor MessageDraftStore {
    static let shared = MessageDraftStore()
    static let didChange = Notification.Name("SignalQuest.MessageDraftsDidChange")
    /// Au-delà, les plus anciens tombent : un brouillon oublié ne s'accumule pas.
    static let maxDrafts = 200

    struct Draft: Codable, Equatable, Sendable {
        let text: String
        let updatedAtMs: Int64
    }

    /// Texte d'une conversation chiffrée v2 pas encore accepté par le serveur (B02). Il est
    /// gardé ici, scellé comme un brouillon, pour être rejoué sous le MÊME identifiant :
    /// l'enveloppe déjà signée repart alors à l'octet, jamais deux signatures pour un message.
    /// Effacé dès l'accusé du serveur, ou par « Supprimer ».
    struct PendingV2Send: Codable, Equatable, Sendable {
        let clientRequestId: String
        let conversationId: String
        let isGroup: Bool
        let participantIds: [String]
        let text: String
        let replyToRef: String?
        let ttlSeconds: Int
        let createdAtMs: Int64
        /// Refus définitif du serveur (DM-REQ-1 : demande pas encore acceptée) : le texte reste affiché
        /// « Non envoyé » avec cette raison, mais la reprise en arrière-plan ne le rejoue plus.
        var failureReason: String? = nil
    }

    /// Sondage écrit mais pas encore accepté par le serveur : sans lui, l'app fermée pendant une
    /// coupure perdait la question et les choix (E2EE-AUTO §7.9, point 3).
    struct PollDraft: Codable, Equatable, Sendable {
        let question: String
        let options: [String]
        let multiSelect: Bool
        let endsAt: Date?
    }

    private struct DraftFile: Codable {
        var version = 1
        var drafts: [String: Draft] = [:]
        /// Absent des fichiers plus anciens.
        var v2Outbox: [PendingV2Send]? = nil
        /// Un par conversation ; absent des fichiers plus anciens.
        var polls: [String: PollDraft]? = nil
    }
    /// Au-delà, les plus anciens tombent : une file jamais vidée ne grossit pas.
    static let maxPendingV2Sends = 50

    private static let folderName = "MessageDraftsV1"
    private static let keyService = "fr.signalquest.ios.message-drafts"

    private let rootURL: URL
    private let fileManager: FileManager
    private let keyStore: TokenStore

    init(
        rootURL: URL? = nil,
        fileManager: FileManager = .default,
        keyStore: TokenStore = KeychainStore(service: MessageDraftStore.keyService)
    ) {
        self.fileManager = fileManager
        self.keyStore = keyStore
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.rootURL = support
                .appendingPathComponent("SignalQuest", isDirectory: true)
                .appendingPathComponent(Self.folderName, isDirectory: true)
        }
    }

    func text(conversationId: String, ownerScopeId: String) -> String? {
        (try? read(ownerScopeId: ownerScopeId))?.drafts[conversationId]?.text
    }

    /// Brouillons du compte, par conversation, pour la liste des conversations.
    func all(ownerScopeId: String) -> [String: String] {
        ((try? read(ownerScopeId: ownerScopeId))?.drafts ?? [:]).mapValues(\.text)
    }

    /// Un texte vide, ou fait d'espaces, efface le brouillon. Un fichier
    /// illisible (clé perdue, contenu altéré) est remplacé plutôt que bloquant.
    func save(_ text: String, conversationId: String, ownerScopeId: String, now: Date = Date()) throws {
        guard !conversationId.isEmpty else { return }
        var file = (try? read(ownerScopeId: ownerScopeId)) ?? DraftFile()
        let previous = file.drafts[conversationId]
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard previous != nil else { return }
            file.drafts[conversationId] = nil
        } else {
            guard previous?.text != text else { return }
            file.drafts[conversationId] = Draft(text: text, updatedAtMs: Int64(now.timeIntervalSince1970 * 1_000))
            if file.drafts.count > Self.maxDrafts {
                let kept = file.drafts.sorted { $0.value.updatedAtMs > $1.value.updatedAtMs }.prefix(Self.maxDrafts)
                file.drafts = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
            }
        }
        try write(file, ownerScopeId: ownerScopeId)
        Self.announce()
    }

    /// Texte refusé par le serveur après coup (QA-066) : il revient en tête du brouillon de sa
    /// conversation, sans effacer ce qui y était déjà écrit.
    func prependToDraft(_ text: String, conversationId: String, ownerScopeId: String, now: Date = Date()) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let existing = self.text(conversationId: conversationId, ownerScopeId: ownerScopeId) ?? ""
        try save(Self.merged(text, before: existing), conversationId: conversationId, ownerScopeId: ownerScopeId, now: now)
    }

    /// Le texte rendu, puis ce qui était déjà dans le champ, une ligne plus bas.
    nonisolated static func merged(_ text: String, before existing: String) -> String {
        existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : "\(text)\n\(existing)"
    }

    func pollDraft(conversationId: String, ownerScopeId: String) -> PollDraft? {
        (try? read(ownerScopeId: ownerScopeId))?.polls?[conversationId]
    }

    /// Garde le sondage le temps de son envoi ; `nil` l'efface.
    func savePollDraft(_ poll: PollDraft?, conversationId: String, ownerScopeId: String) throws {
        var file = (try? read(ownerScopeId: ownerScopeId)) ?? DraftFile()
        guard file.polls?[conversationId] != poll else { return }
        var polls = file.polls ?? [:]
        polls[conversationId] = poll
        file.polls = polls.isEmpty ? nil : polls
        try write(file, ownerScopeId: ownerScopeId)
    }

    /// Garde un texte v2 à rejouer ; le même identifiant remplace l'entrée existante.
    func stageV2Send(_ send: PendingV2Send, ownerScopeId: String) throws {
        var file = (try? read(ownerScopeId: ownerScopeId)) ?? DraftFile()
        var outbox = (file.v2Outbox ?? []).filter { $0.clientRequestId != send.clientRequestId }
        outbox.append(send)
        if outbox.count > Self.maxPendingV2Sends {
            outbox = Array(outbox.sorted { $0.createdAtMs < $1.createdAtMs }.suffix(Self.maxPendingV2Sends))
        }
        file.v2Outbox = outbox
        try write(file, ownerScopeId: ownerScopeId)
    }

    /// Textes v2 restés à envoyer, du plus ancien au plus récent ; ceux d'une seule
    /// conversation si `conversationId` est donné.
    func pendingV2Sends(ownerScopeId: String, conversationId: String? = nil) -> [PendingV2Send] {
        let outbox = (try? read(ownerScopeId: ownerScopeId))?.v2Outbox ?? []
        return outbox
            .filter { conversationId == nil || $0.conversationId == conversationId }
            .sorted { $0.createdAtMs < $1.createdAtMs }
    }

    /// Refus définitif (DM-REQ-1) : l'entrée reste, sans être rejouée par la reprise en arrière-plan.
    func markV2SendFailed(clientRequestId: String, reason: String, ownerScopeId: String) {
        guard var file = try? read(ownerScopeId: ownerScopeId),
              var outbox = file.v2Outbox,
              let index = outbox.firstIndex(where: { $0.clientRequestId == clientRequestId }) else { return }
        outbox[index].failureReason = reason
        file.v2Outbox = outbox
        try? write(file, ownerScopeId: ownerScopeId)
    }

    /// Accepté par le serveur, ou abandonné par l'utilisateur.
    func removeV2Send(clientRequestId: String, ownerScopeId: String) {
        guard var file = try? read(ownerScopeId: ownerScopeId),
              let outbox = file.v2Outbox, outbox.contains(where: { $0.clientRequestId == clientRequestId }) else { return }
        file.v2Outbox = outbox.filter { $0.clientRequestId != clientRequestId }
        try? write(file, ownerScopeId: ownerScopeId)
    }

    /// À la déconnexion : le fichier et sa clé partent avec le compte.
    func purge(ownerScopeId: String) {
        let directory = ownerDirectory(ownerScopeId)
        if fileManager.fileExists(atPath: directory.path) {
            try? fileManager.removeItem(at: directory)
        }
        try? keyStore.remove(keyName(ownerScopeId))
        Self.announce()
    }

    private static func announce() {
        Task { @MainActor in NotificationCenter.default.post(name: didChange, object: nil) }
    }

    private func read(ownerScopeId: String) throws -> DraftFile {
        let fileURL = encryptedFileURL(ownerScopeId: ownerScopeId)
        guard fileManager.fileExists(atPath: fileURL.path) else { return DraftFile() }
        let combined = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
        let box = try AES.GCM.SealedBox(combined: combined)
        let cleartext = try AES.GCM.open(box, using: try key(ownerScopeId: ownerScopeId))
        let file = try JSONDecoder().decode(DraftFile.self, from: cleartext)
        guard file.version == 1 else { throw CocoaError(.fileReadUnknown) }
        return file
    }

    private func write(_ file: DraftFile, ownerScopeId: String) throws {
        let fileURL = encryptedFileURL(ownerScopeId: ownerScopeId)
        if file.drafts.isEmpty && (file.v2Outbox ?? []).isEmpty && (file.polls ?? [:]).isEmpty {
            if fileManager.fileExists(atPath: fileURL.path) {
                try fileManager.removeItem(at: fileURL)
            }
            return
        }
        try prepareDirectory(fileURL.deletingLastPathComponent())
        let cleartext = try JSONEncoder().encode(file)
        let box = try AES.GCM.seal(cleartext, using: try key(ownerScopeId: ownerScopeId))
        guard let combined = box.combined else { throw CocoaError(.fileWriteUnknown) }
        try combined.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Hors des sauvegardes : la clé, propre à l'appareil, n'y serait pas.
    private func prepareDirectory(_ url: URL) throws {
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var root = rootURL
        try? root.setResourceValues(values)
    }

    private func key(ownerScopeId: String) throws -> SymmetricKey {
        let name = keyName(ownerScopeId)
        if let encoded = try keyStore.string(for: name),
           let bytes = Data(base64Encoded: encoded),
           bytes.count == 32 {
            return SymmetricKey(data: bytes)
        }
        let key = SymmetricKey(size: .bits256)
        let bytes = key.withUnsafeBytes { Data($0) }
        try keyStore.set(bytes.base64EncodedString(), for: name, accessibility: .afterFirstUnlock)
        return key
    }

    private func keyName(_ ownerScopeId: String) -> String {
        "key:\(LocalAccountScope.storageNamespace(for: ownerScopeId))"
    }

    private func ownerDirectory(_ ownerScopeId: String) -> URL {
        rootURL.appendingPathComponent(LocalAccountScope.storageNamespace(for: ownerScopeId), isDirectory: true)
    }

    private func encryptedFileURL(ownerScopeId: String) -> URL {
        ownerDirectory(ownerScopeId).appendingPathComponent("drafts.json.enc", isDirectory: false)
    }
}

/// Sauvegarde du brouillon d'une conversation ouverte. Tenue hors de l'état
/// SwiftUI : la frappe ne redessine pas la conversation (PERF-MSG-01).
@MainActor
final class MessageDraftAutosaver {
    let conversationId: String
    let ownerScopeId: String
    /// Brouillon courant, hors édition d'un message.
    private(set) var text = ""
    private let store: MessageDraftStore
    private var pending: Task<Void, Never>?

    init(
        conversationId: String,
        ownerScopeId: String = LocalAccountScope.currentOwnerScopeId,
        store: MessageDraftStore = .shared
    ) {
        self.conversationId = conversationId
        self.ownerScopeId = ownerScopeId
        self.store = store
    }

    /// Brouillon à remettre dans le champ, sauf si l'on a déjà commencé à écrire.
    func load() async -> String? {
        let stored = await store.text(conversationId: conversationId, ownerScopeId: ownerScopeId) ?? ""
        guard text.isEmpty, !stored.isEmpty else { return nil }
        text = stored
        return stored
    }

    /// Frappe : enregistré après une courte pause.
    func textChanged(_ value: String) {
        guard value != text else { return }
        text = value
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    /// Message envoyé : le brouillon part tout de suite, pour ne pas revenir
    /// après un arrêt brutal de l'app.
    func discard() {
        text = ""
        pending?.cancel()
        pending = Task { [weak self] in await self?.flush() }
    }

    /// Sortie de la conversation ou passage en arrière-plan : sans attendre.
    func flush() async {
        // Un compte qui a changé entre-temps n'hérite pas du brouillon.
        guard LocalAccountScope.currentOwnerScopeId == ownerScopeId else { return }
        try? await store.save(text, conversationId: conversationId, ownerScopeId: ownerScopeId)
    }
}
