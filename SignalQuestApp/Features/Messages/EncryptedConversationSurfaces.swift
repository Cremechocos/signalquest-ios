import Foundation

/// Surfaces fermées par défaut d'une conversation chiffrée (spec E2EE §13),
/// décidées en un seul endroit et testées.
/// « Lu » seulement une fois vu : un message arrivé sous l'écran attend le retour en bas du fil.
struct BottomReadGate: Equatable {
    private(set) var isWaiting = false

    /// Un message vient d'arriver : le dire lu maintenant, ou au retour en bas.
    mutating func allowsReading(isNearBottom: Bool) -> Bool {
        isWaiting = !isNearBottom
        return isNearBottom
    }

    /// Le bas du fil est revenu à l'écran : vrai s'il restait un message à dire lu.
    mutating func reachedBottom() -> Bool {
        defer { isWaiting = false }
        return isWaiting
    }
}

enum EncryptedConversationSurfaces {
    /// Conversation v2 : état collant, dérivé du manifeste signé de l'époque 1
    /// (§12). Seule une conversation chiffrée peut l'être ; pour elle, un état
    /// illisible vaut v2.
    static func isV2(
        _ conversation: MessageConversation,
        ownerNamespace: String = LocalAccountScope.storageNamespace,
        stateStore: E2EEV2ConversationStateStore = E2EEV2ConversationStateStore()
    ) -> Bool {
        guard conversation.e2eeEnabled == true else { return false }
        return !E2EEV2VerifiedEpochKeys.allowsLegacyEpochPath(
            conversationId: conversation.id, ownerNamespace: ownerNamespace, stateStore: stateStore
        )
    }

    /// Message du fil v2 : l'appareil l'a déjà déchiffré et son texte est dans
    /// `content` (`E2EEV2ThreadPresenter`) ; seul le v1 passe par un texte déchiffré à part.
    static func isReadableV2(_ message: MessageItem, usesV2: Bool) -> Bool {
        usesV2 && message.e2eeVersion == 2 && message.e2eeCiphertextB64 == nil
    }

    /// Texte d'une bulle : vide si supprimé, le texte v2 tel quel, le texte v1
    /// déchiffré, sinon le cadenas.
    static func displayedText(for message: MessageItem, usesV2: Bool, decrypted: [String: String]) -> String {
        if message.deletedAt != nil { return "" }
        if message.isEncrypted && !isReadableV2(message, usesV2: usesV2) {
            return decrypted[message.id] ?? String(localized: "🔒 Message chiffré")
        }
        return message.content ?? ""
    }

    /// Taille maximale d'une vidéo ou d'un fichier joint : 100 Mio en conversation chiffrée v2
    /// (blobs), la limite d'envoi du serveur en clair et en v1 (10 Mio moins la marge multipart).
    static func maxFileBytes(usesV2: Bool) -> Int {
        usesV2 ? Int(E2EEAutoContentR17.maxFileBytes) : MessageAttachmentOutboxStore.maximumSourceBytes
    }

    static func fitsFile(_ byteCount: Int, usesV2: Bool) -> Bool {
        byteCount > 0 && byteCount <= maxFileBytes(usesV2: usesV2)
    }

    /// Toutes les pièces en attente restent en mémoire jusqu'à l'envoi : 100 Mio en tout.
    static func fitsWithStaged(_ byteCount: Int, stagedBytes: Int) -> Bool {
        stagedBytes + byteCount <= maxFileBytes(usesV2: true)
    }

    /// Pages d'historique qu'on remonte au plus pour atteindre un résultat de recherche : en v2,
    /// tout ce que le magasin local garde (plafond ÷ taille de page, plus une page de marge) ;
    /// en clair, dix pages du serveur.
    static func searchPageLimit(usesV2: Bool) -> Int {
        usesV2 ? E2EEV2MessageStoreV2.maxMessages / E2EEV2ThreadWindow.pageSize + 1 : 10
    }

    /// Ce que montre une citation (barre « Répondre à… » et bulle de réponse) : le texte, sinon
    /// le genre du message. Une photo, un vocal, un sondage ou une position n'ont pas de texte.
    static func quotePreview(for message: MessageItem, text: String, hasPoll: Bool, hasLocation: Bool, hasCard: Bool) -> String {
        if message.deletedAt != nil { return String(localized: "Message supprimé") }
        if !text.isEmpty { return text }
        if hasPoll { return String(localized: "Sondage") }
        if hasLocation { return String(localized: "Position") }
        if hasCard { return String(localized: "Pièce jointe") }
        func isKind(_ attachment: MessageAttachment, _ kind: String, _ prefix: String) -> Bool {
            attachment.kind.uppercased() == kind || (attachment.contentType?.lowercased().hasPrefix(prefix) ?? false)
        }
        if message.attachments.contains(where: { isKind($0, "IMAGE", "image/") }) { return String(localized: "Photo") }
        if message.attachments.contains(where: { isKind($0, "VIDEO", "video/") }) { return String(localized: "Vidéo") }
        if message.hasVoiceNote { return String(localized: "Note vocale") }
        if !message.attachments.isEmpty { return String(localized: "Pièce jointe") }
        return String(localized: "Message")
    }

    /// Fils, enregistrés et épingles passent par le serveur ; un rappel, lui, tient aussi sur
    /// l'appareil seul : proposé partout, sauf sur une bulle encore locale (choix du 22/12).
    static func allowsReminder(messageId: String) -> Bool { !messageId.hasPrefix("local-") }

    /// Fenêtre où le serveur accepte « Modifier » et « Supprimer pour tous » d'un message en
    /// clair ou chiffré v1 (10 minutes, route PATCH des messages). Une conversation v2 n'en a
    /// pas : ces écritures y sont signées, sans âge maximal.
    static let authorMutationWindow: TimeInterval = 10 * 60

    static func allowsAuthorMutation(createdAt: Date?, isV2: Bool, now: Date = Date()) -> Bool {
        guard !isV2, let createdAt else { return true }
        return now.timeIntervalSince(createdAt) <= authorMutationWindow
    }

    /// « Modifier » ne change que le texte : sur une carte, une position, un sondage ou une
    /// note vocale, la bulle resterait la même et n'afficherait que « modifié ».
    static func allowsTextEdit(hasPoll: Bool, hasLocation: Bool, hasCard: Bool, hasVoiceNote: Bool) -> Bool {
        !(hasPoll || hasLocation || hasCard || hasVoiceNote)
    }

    /// Bandeau « déverrouille pour lire » : v1 seulement, et jamais avant de
    /// savoir si la conversation est v2.
    static func showsLegacyUnlockBanner(isEncrypted: Bool, v2Resolved: Bool, isV2: Bool, legacyUnlocked: Bool) -> Bool {
        isEncrypted && v2Resolved && !isV2 && !legacyUnlocked
    }

    /// IOS-016 (choix d'Alexandre du 24/11 : « Texte explicite ») : le serveur
    /// annonce un dernier message chiffré, mais cet appareil n'en lit aucun
    /// (connecté après eux, sans sauvegarde d'historique). L'état vide le dit au
    /// lieu de « Aucun message pour l'instant ».
    static func showsEarlierMessagesUnreadable(_ conversation: MessageConversation, readableCount: Int) -> Bool {
        readableCount == 0 && conversation.e2eeV2?.lastMessage != nil
    }

    /// Fils, rappels, enregistrés et épingles passent par les routes v1 : ni une
    /// bulle encore locale ni un identifiant v2 (`messageRef`) n'y sont connus.
    static func allowsServerActions(messageId: String, isV2: Bool) -> Bool {
        !messageId.hasPrefix("local-") && !isV2
    }

    /// Programmer un envoi : dans une conversation v2, seulement une fois la déclaration des compteurs
    /// allumée (E2EE-AUTO §7.9, choix d'Alexandre du 24/12). Le programmé prend son numéro d'ordre en
    /// étant signé ; annulé ou modifié, ce numéro manque aux autres membres, qui liraient « des
    /// messages n'ont pas été reçus » si cet appareil ne le déclarait pas.
    static func allowsScheduling(
        isV2: Bool, declaresCounters: Bool = E2EEV2ServerGate.counterNoticeActive, autoActive: Bool = E2EEV2ServerGate.autoActive
    ) -> Bool {
        !isV2 || (declaresCounters && autoActive)
    }

    /// « Messages programmés » : en v2, si l'envoi s'y programme, ou s'il en reste un à lire ou annuler.
    static func showsScheduledMessages(
        isV2: Bool, hasScheduled: Bool, declaresCounters: Bool = E2EEV2ServerGate.counterNoticeActive
    ) -> Bool {
        hasScheduled || allowsScheduling(isV2: isV2, declaresCounters: declaresCounters)
    }

    /// Partage en direct (E2EE-AUTO §7.6) : en clair, ou dans une conversation v2
    /// par ses routes signées. Une conversation v1 chiffrée n'en a aucune.
    static func allowsLiveShare(isE2EE: Bool, isV2: Bool) -> Bool {
        !isE2EE || isV2
    }

    /// Transférer un message (U01) : une cible chiffrée est toujours sûre puisque l'envoi y
    /// chiffre ; seul « chiffré vers clair » est interdit, il ferait sortir un texte lisible
    /// d'une conversation chiffrée.
    static func allowsForward(fromEncrypted: Bool, toEncrypted: Bool) -> Bool {
        !fromEncrypted || toEncrypted
    }

    /// Par où le texte transféré part, selon la cible. Jamais par le presse-papiers.
    enum ForwardRoute: Equatable {
        /// Conversation non chiffrée : l'envoi de texte ordinaire, puis la genèse auto si le serveur le refuse.
        case plain
        /// Chiffrée v1 : refusée dès l'appareil, elle passe en auto et le texte part en v2 (E2EE-AUTO §7.2).
        case legacyEncrypted
        /// Chiffrée v2 : la messagerie v2.
        case v2
        /// Chiffrée v2 mais fermée dans cette version : rien n'y part.
        case unavailable
    }

    static func forwardRoute(toEncrypted: Bool, targetIsV2: Bool, v2Enabled: Bool) -> ForwardRoute {
        guard toEncrypted else { return .plain }
        guard targetIsV2 else { return .legacyEncrypted }
        return v2Enabled ? .v2 : .unavailable
    }

    /// Échecs « à réessayer » qui ne viennent pas du réseau : le chiffrement de cet
    /// appareil se prépare (inscription pas encore acceptée, annuaire des appareils
    /// pas encore vérifié). « Connexion instable » y était faux (IOS-077).
    static let preparingEncryptionMessages: Set<String> = [
        "e2ee-device-enrolling",
        "e2ee-v2-device-directory-unavailable",
    ]

    /// Texte d'un échec `.retryable` : la préparation du chiffrement ou le réseau.
    static func retryableFailureText(_ failure: E2EEV2TransportFailure) -> String {
        preparingEncryptionMessages.contains(failure.message)
            ? String(localized: "Le chiffrement de cet appareil se prépare. Réessaie dans un instant.")
            : String(localized: "Connexion instable. Réessaie.")
    }

    /// Conversation ou ajout refusés parce qu'une personne n'accepte pas les messages : la raison du
    /// serveur (`MESSAGE_REQUESTS_FORBIDDEN`), ou un compte qu'il ne sert pas à qui ne peut pas lui
    /// écrire. « Connexion instable » faisait réessayer sans fin (24/12). `names` : les personnes choisies.
    static func contactFailureText(
        _ failure: E2EEV2TransportFailure, names: [String: String] = [:], otherwise: String
    ) -> String {
        func strings(_ value: JSONValue?) -> [String] {
            guard case .array(let values)? = value else { return [] }
            return values.compactMap { if case .string(let id) = $0 { id } else { nil } }
        }
        let denied = strings(failure.details?["deniedUserIds"]).first
        let name = denied.flatMap { names[$0] }
        if failure.message == E2EEV2DeviceListReread.notServed {
            return String(localized: "Tu ne peux pas écrire à \(name ?? String(localized: "cette personne")). Chacun choisit qui peut lui écrire.")
        }
        guard failure.code == "MESSAGE_REQUESTS_FORBIDDEN" else {
            return failure.kind == .retryable ? retryableFailureText(failure) : otherwise
        }
        let who = name ?? String(localized: "Cette personne")
        var reason = failure.details?["reason"]
        if let denied, case .object(let reasons)? = failure.details?["deniedByUserId"] { reason = reasons[denied] ?? reason }
        switch reason {
        case .string("friends_only"): return String(localized: "\(who) n’accepte que les messages de ses amis.")
        case .string("no_one"): return String(localized: "\(who) n’accepte pas de nouvelles conversations.")
        default: return String(localized: "\(who) n’est pas joignable.")
        }
    }

    /// Fil chiffré qui ne se lit pas pour l'instant (IOS-103 b) : même partage que
    /// `retryableFailureText`. Un journal des appareils pas encore vérifié n'est pas une coupure.
    static func threadRetryableText(_ failure: E2EEV2TransportFailure) -> String {
        preparingEncryptionMessages.contains(failure.message)
            ? String(localized: "Le chiffrement de cet appareil se prépare. La conversation chiffrée se mettra à jour dès que possible.")
            : String(localized: "Connexion instable. La conversation chiffrée se mettra à jour dès que possible.")
    }

    /// Premier essai d'un texte gardé pour la reprise (IOS-103 b) : le motif réel, pas « Service
    /// indisponible » quand c'est le chiffrement de l'appareil qui se prépare.
    static func queuedSendNotice(_ failure: E2EEV2TransportFailure, isOnline: Bool) -> String {
        if preparingEncryptionMessages.contains(failure.message) {
            return String(localized: "Le chiffrement de cet appareil se prépare. L’envoi repartira tout seul dès qu’il sera prêt.")
        }
        return isOnline
            ? String(localized: "Service indisponible. L’envoi repartira tout seul quand il répondra.")
            : String(localized: "Pas de connexion internet. L’envoi repartira tout seul au retour du réseau.")
    }

    /// Ce que dit l'app quand un envoi v2 ne part pas ; `nil` quand le serveur l'a accepté.
    /// Les messages restent gardés sur l'appareil (file durable) : le texte le dit sans promettre une heure.
    /// `keptForRetry` : le texte reste gardé avec un bouton Renvoyer (le fil) ; sinon rien n'est gardé (le transfert).
    static func v2SendFailureMessage(_ result: E2EEV2MessageSendResultV2, keptForRetry: Bool = true) -> String? {
        switch result {
        case .sent, .alreadyAccepted:
            return nil
        case .capabilityMissing:
            return keptForRetry
                ? String(localized: "Un membre doit mettre à jour SignalQuest pour recevoir ce message. Il reste gardé ici : touche Renvoyer quand ce sera fait.")
                : String(localized: "Un membre doit mettre à jour SignalQuest pour recevoir ce message. Réessaie quand ce sera fait.")
        case .membersNotTrusted:
            return String(localized: "Un membre a un nouveau numéro de sécurité. Vérifie-le avant d’envoyer.")
        case .needsEpoch, .needsRotation, .compromisedEpoch:
            return String(localized: "La conversation chiffrée se met à jour. Réessaie dans un instant.")
        case .failure(let failure) where MessageRequestLimitError.isPending(failure):
            // DM-REQ-1 : le premier message est parti, la suite attend l'acceptation.
            return String(localized: "Ta demande de message n’a pas encore été acceptée.")
        case .failure(let failure) where MessageRequestLimitError.isLimit(failure):
            return MessageRequestLimitError(failure: failure).errorDescription
        case .failure(let failure):
            if let block = failure.block { return block.message }
            return failure.kind == .retryable
                ? retryableFailureText(failure)
                : String(localized: "Ce message chiffré n’a pas pu être envoyé.")
        }
    }

    /// Cause sous une bulle laissée « Non envoyé » faute de mise à jour (QA-066) : celle d'un
    /// membre, ou de cette app (426).
    static func v2AwaitingUpdateReason(_ result: E2EEV2MessageSendResultV2) -> String {
        if case .failure(let failure) = result, failure.statusCode == 426 {
            return String(localized: "Mise à jour requise")
        }
        return v2SendFailureMessage(result) ?? String(localized: "Mise à jour requise")
    }

    /// Programmé chiffré (E2EE-AUTO §7.8 F) : les textes de l'envoi, sans file de reprise,
    /// plus les refus propres aux programmés.
    static func scheduleFailureMessage(_ result: E2EEV2ScheduleResultV2) -> String? {
        switch result {
        case .scheduled:
            return nil
        case .failure(let failure) where failure.code == "SCHEDULED_SEND_AT_INVALID":
            return String(localized: "Choisis une heure entre 1 minute et 30 jours à partir de maintenant.")
        case .failure(let failure) where failure.code == "SCHEDULED_NOT_EDITABLE" || failure.code == "SCHEDULED_NOT_FOUND":
            return String(localized: "Ce message programmé ne peut plus être modifié.")
        case .failure(let failure) where failure.code == "SCHEDULED_LIMIT_REACHED":
            return APIError.userFacingMessage(status: 409, code: failure.code, serverMessage: "")
        case .failure(let failure) where failure.kind != .retryable && !MessageRequestLimitError.isPending(failure)
            && !MessageRequestLimitError.isLimit(failure):
            return String(localized: "Ce message chiffré n’a pas pu être programmé.")
        case .failure(let failure):
            return v2SendFailureMessage(.failure(failure), keptForRetry: false)
        case .needsEpoch:
            return v2SendFailureMessage(.needsEpoch, keptForRetry: false)
        case .needsRotation:
            return v2SendFailureMessage(.needsRotation, keptForRetry: false)
        case .compromisedEpoch:
            return v2SendFailureMessage(.compromisedEpoch, keptForRetry: false)
        case .membersNotTrusted(let members):
            return v2SendFailureMessage(.membersNotTrusted(members), keptForRetry: false)
        }
    }

    /// L'aperçu du sélecteur d'apps est masqué tant qu'un écran montre le
    /// contenu déchiffré d'une conversation chiffrée.
    static func hidesSnapshot(of conversation: MessageConversation) -> Bool {
        conversation.e2eeEnabled == true
    }

    /// La liste des conversations aussi, dès qu'elle montre un aperçu déchiffré
    /// ou un brouillon d'une conversation chiffrée.
    static func listHidesSnapshot(
        _ conversations: [MessageConversation],
        decryptedPreviews: [String: String],
        drafts: [String: String]
    ) -> Bool {
        conversations.contains { conversation in
            conversation.e2eeEnabled == true
                && (decryptedPreviews[conversation.id]?.isEmpty == false || drafts[conversation.id]?.isEmpty == false)
        }
    }
}

/// Où un partage reçu (extension « Partager vers SignalQuest ») peut aller,
/// décidé en un seul endroit et testé.
enum ShareDestinationPolicy {
    /// Pourquoi le fil ne prend pas ce partage.
    enum FeedBlocker: Equatable {
        /// Une publication ne porte ni vidéo ni fichier.
        case videoOrFile
        /// Une publication ne porte qu'une photo.
        case severalImages
    }

    /// `nil` : le fil accepte. Le composer du fil publie du texte et UNE photo.
    static func feedBlocker(for manifest: ShareInbox.Manifest) -> FeedBlocker? {
        if manifest.attachment != nil { return .videoOrFile }
        if manifest.imageCount > 1 { return .severalImages }
        return nil
    }

    /// Une conversation reçoit le partage si l'envoi y est possible. En v2, les
    /// pièces partent chiffrées par le composer (blobs, `sendStaged`). Une
    /// conversation chiffrée encore v1 ne prend que le texte : une photo ou un
    /// fichier y partirait par la route des pièces jointes, jamais chiffrée.
    static func conversationAccepts(
        _ manifest: ShareInbox.Manifest,
        toEncrypted: Bool,
        route: EncryptedConversationSurfaces.ForwardRoute
    ) -> Bool {
        guard route != .unavailable else { return false }
        guard fits(manifest, route: route) else { return false }
        return !toEncrypted || manifest.items.isEmpty || route == .v2
    }

    /// Une vidéo ou un fichier de plus de 10 Mo ne part que vers une conversation chiffrée v2.
    static func fits(_ manifest: ShareInbox.Manifest, route: EncryptedConversationSurfaces.ForwardRoute) -> Bool {
        guard let attachment = manifest.attachment else { return true }
        return EncryptedConversationSurfaces.fitsFile(attachment.byteCount, usesV2: route == .v2)
    }
}

/// Messages v2 supprimés « pour moi », sur cet appareil et par compte.
///
/// En v2, « pour moi » ne passe pas par le serveur (§5) : sans mémoire locale,
/// la relève suivante rendait le message. Seuls les identifiants opaques
/// (`messageRef`) sont gardés, jamais le texte.
enum E2EEV2HiddenMessagesStore {
    static let maxRefsPerConversation = 1_000
    private static let prefix = "SignalQuest.E2EEV2HiddenMessages.v1"

    private static func key(_ ownerScopeId: String) -> String {
        "\(prefix).\(LocalAccountScope.storageNamespace(for: ownerScopeId))"
    }

    private static func all(ownerScopeId: String, defaults: UserDefaults) -> [String: [String]] {
        guard ownerScopeId.hasPrefix("user:"),
              let data = defaults.data(forKey: key(ownerScopeId)),
              let map = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [:] }
        return map
    }

    static func hiddenRefs(
        conversationId: String,
        ownerScopeId: String = LocalAccountScope.currentOwnerScopeId,
        defaults: UserDefaults = .standard
    ) -> Set<String> {
        Set(all(ownerScopeId: ownerScopeId, defaults: defaults)[conversationId] ?? [])
    }

    static func hide(
        messageRef: String,
        conversationId: String,
        ownerScopeId: String = LocalAccountScope.currentOwnerScopeId,
        defaults: UserDefaults = .standard
    ) {
        guard ownerScopeId.hasPrefix("user:"), !messageRef.isEmpty else { return }
        var map = all(ownerScopeId: ownerScopeId, defaults: defaults)
        var refs = (map[conversationId] ?? []).filter { $0 != messageRef }
        refs.insert(messageRef, at: 0)
        map[conversationId] = Array(refs.prefix(maxRefsPerConversation))
        if let data = try? JSONEncoder().encode(map) {
            defaults.set(data, forKey: key(ownerScopeId))
        }
    }

    /// À la déconnexion : la préférence appartient au compte qui s'en va.
    static func purge(ownerScopeId: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(ownerScopeId))
    }
}
