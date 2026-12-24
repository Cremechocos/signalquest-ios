import XCTest
@testable import SignalQuest

/// Spec E2EE §13 : surfaces fermées par défaut d'une conversation chiffrée.
final class EncryptedConversationSurfacesTests: XCTestCase {
    private let namespace = "user_surfaces_01J7ABCD23456789"

    func testOnlyAnEncryptedConversationWithAVerifiedGenesisIsV2() throws {
        let vault = InMemoryTokenStore()
        let states = E2EEV2ConversationStateStore(tokenStore: vault, allowsOwner: { _ in true })
        let encrypted = conversation("conversation_surfaces_01J7AB", encrypted: true)
        XCTAssertFalse(EncryptedConversationSurfaces.isV2(conversation("conversation_plain_0001J7AB", encrypted: false), ownerNamespace: namespace, stateStore: states))
        XCTAssertFalse(EncryptedConversationSurfaces.isV2(encrypted, ownerNamespace: namespace, stateStore: states), "Chiffrée v1, sans genèse")
        try states.record(.init(
            conversationId: encrypted.id, creatorUserId: "user_creator_01J7ABCD2345", creatorDeviceId: "device_creator_01J7ABCD",
            manifestDigest: "digest", membershipChangeNumber: 2, membershipDigest: "membership", recordedAtMs: 1
        ), ownerNamespace: namespace)
        XCTAssertTrue(EncryptedConversationSurfaces.isV2(encrypted, ownerNamespace: namespace, stateStore: states))
        // Un trousseau illisible vaut v2 : aucune surface ne se rouvre.
        let broken = E2EEV2ConversationStateStore(tokenStore: FailingTokenStore(), allowsOwner: { _ in true })
        XCTAssertTrue(EncryptedConversationSurfaces.isV2(encrypted, ownerNamespace: namespace, stateStore: broken))
        XCTAssertFalse(EncryptedConversationSurfaces.isV2(conversation("conversation_plain_0001J7AB", encrypted: false), ownerNamespace: namespace, stateStore: broken))
    }

    /// Choix du 24/12 : pas d'envoi programmé en v2 tant que l'appareil ne déclare pas ses compteurs
    /// (E2EE-AUTO §7.9) ; la liste reste tant qu'il y en a un à annuler.
    func testSchedulingInAV2ConversationWaitsForTheSwitch() {
        XCTAssertFalse(EncryptedConversationSurfaces.allowsScheduling(isV2: true), "Éteint par défaut")
        XCTAssertTrue(EncryptedConversationSurfaces.allowsScheduling(isV2: true, declaresCounters: true, autoActive: true))
        XCTAssertFalse(EncryptedConversationSurfaces.allowsScheduling(isV2: true, declaresCounters: true, autoActive: false))
        XCTAssertTrue(EncryptedConversationSurfaces.allowsScheduling(isV2: false))
        XCTAssertFalse(EncryptedConversationSurfaces.showsScheduledMessages(isV2: true, hasScheduled: false))
        XCTAssertTrue(EncryptedConversationSurfaces.showsScheduledMessages(isV2: true, hasScheduled: true))
        XCTAssertTrue(EncryptedConversationSurfaces.showsScheduledMessages(isV2: false, hasScheduled: false))
        XCTAssertTrue(EncryptedConversationSurfaces.allowsLiveShare(isE2EE: false, isV2: false), "En clair")
        XCTAssertTrue(EncryptedConversationSurfaces.allowsLiveShare(isE2EE: true, isV2: true), "v2 : routes signées")
        XCTAssertFalse(EncryptedConversationSurfaces.allowsLiveShare(isE2EE: true, isV2: false), "v1 chiffrée")
    }

    func testTheAppSwitcherNeverShowsDecryptedContent() {
        let encrypted = conversation("conversation_secret_01J7ABCD", encrypted: true)
        let plain = conversation("conversation_plain_0001J7AB", encrypted: false)
        XCTAssertTrue(EncryptedConversationSurfaces.hidesSnapshot(of: encrypted))
        XCTAssertFalse(EncryptedConversationSurfaces.hidesSnapshot(of: plain))
        XCTAssertFalse(EncryptedConversationSurfaces.listHidesSnapshot([encrypted, plain], decryptedPreviews: [:], drafts: [plain.id: "Brouillon en clair"]),
                       "Ni aperçu déchiffré ni brouillon chiffré : la liste reste visible")
        XCTAssertTrue(EncryptedConversationSurfaces.listHidesSnapshot([encrypted, plain], decryptedPreviews: [encrypted.id: "Rendez-vous à 8 h"], drafts: [:]))
        XCTAssertTrue(EncryptedConversationSurfaces.listHidesSnapshot([encrypted, plain], decryptedPreviews: [:], drafts: [encrypted.id: "Brouillon"]))
        XCTAssertFalse(EncryptedConversationSurfaces.listHidesSnapshot([plain], decryptedPreviews: [plain.id: "texte"], drafts: [:]))
    }

    /// AF-MSG-03 : « Supprimer pour moi » d'un message v2 tient après la relève
    /// suivante, par compte et par conversation, et part avec le compte.
    func testHiddenV2MessagesStayHiddenPerAccountAndConversation() {
        let defaults = UserDefaults(suiteName: "EncryptedConversationSurfacesTests.hidden")!
        defaults.removePersistentDomain(forName: "EncryptedConversationSurfacesTests.hidden")
        let alice = "user:user_alice_01J7ABCD23456789"
        let bob = "user:user_bob_0001J7ABCD23456789"
        E2EEV2HiddenMessagesStore.hide(messageRef: "ref_one", conversationId: "conv_a", ownerScopeId: alice, defaults: defaults)
        E2EEV2HiddenMessagesStore.hide(messageRef: "ref_two", conversationId: "conv_a", ownerScopeId: alice, defaults: defaults)
        E2EEV2HiddenMessagesStore.hide(messageRef: "ref_one", conversationId: "conv_a", ownerScopeId: alice, defaults: defaults)
        XCTAssertEqual(E2EEV2HiddenMessagesStore.hiddenRefs(conversationId: "conv_a", ownerScopeId: alice, defaults: defaults), ["ref_one", "ref_two"])
        XCTAssertTrue(E2EEV2HiddenMessagesStore.hiddenRefs(conversationId: "conv_b", ownerScopeId: alice, defaults: defaults).isEmpty)
        XCTAssertTrue(E2EEV2HiddenMessagesStore.hiddenRefs(conversationId: "conv_a", ownerScopeId: bob, defaults: defaults).isEmpty,
                      "Un autre compte du même appareil ne voit pas ces choix")
        // Un invité n'a pas de compte auquel rattacher le choix.
        E2EEV2HiddenMessagesStore.hide(messageRef: "ref_guest", conversationId: "conv_a", ownerScopeId: "guest", defaults: defaults)
        XCTAssertTrue(E2EEV2HiddenMessagesStore.hiddenRefs(conversationId: "conv_a", ownerScopeId: "guest", defaults: defaults).isEmpty)
        E2EEV2HiddenMessagesStore.purge(ownerScopeId: alice, defaults: defaults)
        XCTAssertTrue(E2EEV2HiddenMessagesStore.hiddenRefs(conversationId: "conv_a", ownerScopeId: alice, defaults: defaults).isEmpty)
        defaults.removePersistentDomain(forName: "EncryptedConversationSurfacesTests.hidden")
    }

    /// U01 : une cible chiffrée est toujours sûre ; seul « chiffré vers clair » est interdit.
    func testForwardNeverTurnsAnEncryptedMessageIntoPlainText() {
        typealias Surfaces = EncryptedConversationSurfaces
        XCTAssertFalse(Surfaces.allowsForward(fromEncrypted: true, toEncrypted: false))
        XCTAssertTrue(Surfaces.allowsForward(fromEncrypted: true, toEncrypted: true))
        XCTAssertTrue(Surfaces.allowsForward(fromEncrypted: false, toEncrypted: true))
        XCTAssertTrue(Surfaces.allowsForward(fromEncrypted: false, toEncrypted: false))
    }

    /// U01 : chaque cible reçoit le texte par son propre chemin d'envoi.
    func testForwardRouteFollowsTheTarget() {
        typealias Surfaces = EncryptedConversationSurfaces
        XCTAssertEqual(Surfaces.forwardRoute(toEncrypted: false, targetIsV2: false, v2Enabled: false), .plain)
        XCTAssertEqual(Surfaces.forwardRoute(toEncrypted: false, targetIsV2: true, v2Enabled: true), .plain)
        XCTAssertEqual(Surfaces.forwardRoute(toEncrypted: true, targetIsV2: false, v2Enabled: true), .legacyEncrypted)
        XCTAssertEqual(Surfaces.forwardRoute(toEncrypted: true, targetIsV2: true, v2Enabled: true), .v2)
        XCTAssertEqual(Surfaces.forwardRoute(toEncrypted: true, targetIsV2: true, v2Enabled: false), .unavailable,
                       "Une cible v2 fermée dans cette version ne reçoit jamais le texte en clair")
    }

    func testV2SendFailureMessageDependsOnWhetherTheTextIsKept() throws {
        typealias Surfaces = EncryptedConversationSurfaces
        XCTAssertNil(Surfaces.v2SendFailureMessage(.alreadyAccepted(messageRef: "ref")))
        let kept = try XCTUnwrap(Surfaces.v2SendFailureMessage(.capabilityMissing(["u"])))
        let notKept = try XCTUnwrap(Surfaces.v2SendFailureMessage(.capabilityMissing(["u"]), keptForRetry: false))
        XCTAssertNotEqual(kept, notKept, "Le transfert ne garde rien : il ne promet pas de bouton Renvoyer")
        XCTAssertNotNil(Surfaces.v2SendFailureMessage(.needsEpoch))
        XCTAssertNotNil(Surfaces.v2SendFailureMessage(.membersNotTrusted(["u"])))
    }

    /// IOS-077 : un échec à réessayer dû au chiffrement qui se prépare ne parle pas de connexion ;
    /// le vrai réseau garde « Connexion instable ».
    func testRetryableFailureNamesEncryptionPreparationNotTheConnection() {
        typealias Surfaces = EncryptedConversationSurfaces
        let enrolling = E2EEV2TransportFailure(kind: .retryable, message: "e2ee-device-enrolling")
        let directory = E2EEV2TransportFailure(kind: .retryable, message: "e2ee-v2-device-directory-unavailable")
        let network = E2EEV2TransportFailure(kind: .retryable, message: "e2ee-transport-unavailable")
        let preparing = String(localized: "Le chiffrement de cet appareil se prépare. Réessaie dans un instant.")
        let unstable = String(localized: "Connexion instable. Réessaie.")
        XCTAssertNotEqual(preparing, unstable)
        XCTAssertEqual(Surfaces.retryableFailureText(enrolling), preparing, "Inscription de l'appareil en cours")
        XCTAssertEqual(Surfaces.retryableFailureText(directory), preparing, "Annuaire des appareils pas encore vérifié")
        XCTAssertEqual(Surfaces.retryableFailureText(network), unstable, "Le réseau garde son texte")
        XCTAssertEqual(Surfaces.v2SendFailureMessage(.failure(enrolling)), preparing, "L'envoi dit la même chose")
        XCTAssertEqual(Surfaces.v2SendFailureMessage(.failure(network)), unstable)
    }

    /// Écrire à quelqu'un qui n'accepte pas les messages : la raison, jamais « Connexion instable »
    /// ni « n'a pas pu être créée » (24/12).
    func testARefusedContactIsToldWhy() {
        func text(_ failure: E2EEV2TransportFailure, names: [String: String] = ["u1": "Sofia Ramos", "u2": "Yanis Bereni"]) -> String {
            EncryptedConversationSurfaces.contactFailureText(failure, names: names, otherwise: "autre")
        }
        func refusal(_ reason: String, by user: String = "u2", shared: String? = nil) -> E2EEV2TransportFailure {
            .init(kind: .permanent, statusCode: 403, code: "MESSAGE_REQUESTS_FORBIDDEN", message: "refus", details: [
                "deniedUserIds": .array([.string(user)]), "deniedByUserId": .object([user: .string(reason)]),
                "reason": .string(shared ?? reason),
            ])
        }
        let name = "Yanis Bereni"
        XCTAssertEqual(text(refusal("friends_only", shared: "mixed")), String(localized: "\(name) n’accepte que les messages de ses amis."))
        XCTAssertEqual(text(refusal("no_one")), String(localized: "\(name) n’accepte pas de nouvelles conversations."))
        XCTAssertEqual(text(refusal("blocked")), String(localized: "\(name) n’est pas joignable."), "Un blocage ne se dit pas")
        let unnamed = String(localized: "Cette personne")
        XCTAssertEqual(text(refusal("no_one"), names: [:]), String(localized: "\(unnamed) n’accepte pas de nouvelles conversations."))

        let notServed = E2EEV2DeviceListReread.failure(["u1", "u2"], notServed: ["u2"])
        XCTAssertEqual(text(notServed), String(localized: "Tu ne peux pas écrire à \(name). Chacun choisit qui peut lui écrire."))
        XCTAssertEqual(text(E2EEV2DeviceListReread.failure(["u2"])), String(localized: "Connexion instable. Réessaie."), "Journal pas encore relu")
        XCTAssertEqual(text(.init(kind: .permanent, statusCode: 409, message: "x")), "autre")
    }

    /// IOS-103 (b) : le fil chiffré qui ne se lit pas, et le premier envoi gardé pour la reprise,
    /// disent que le chiffrement se prépare quand c'est le cas, jamais « Connexion instable » ni
    /// « Service indisponible » pour un journal des appareils pas encore vérifié.
    func testThreadAndQueuedSendNameEncryptionPreparation() {
        typealias Surfaces = EncryptedConversationSurfaces
        let directory = E2EEV2TransportFailure(kind: .retryable, message: "e2ee-v2-device-directory-unavailable")
        let enrolling = E2EEV2TransportFailure(kind: .retryable, message: "e2ee-device-enrolling")
        let network = E2EEV2TransportFailure(kind: .retryable, message: "e2ee-transport-unavailable")
        let preparingThread = String(localized: "Le chiffrement de cet appareil se prépare. La conversation chiffrée se mettra à jour dès que possible.")
        let unstableThread = String(localized: "Connexion instable. La conversation chiffrée se mettra à jour dès que possible.")
        XCTAssertNotEqual(preparingThread, unstableThread)
        XCTAssertEqual(Surfaces.threadRetryableText(directory), preparingThread, "journal des appareils pas encore vérifié")
        XCTAssertEqual(Surfaces.threadRetryableText(enrolling), preparingThread)
        XCTAssertEqual(Surfaces.threadRetryableText(network), unstableThread, "le réseau garde son texte")

        let preparingSend = String(localized: "Le chiffrement de cet appareil se prépare. L’envoi repartira tout seul dès qu’il sera prêt.")
        XCTAssertEqual(Surfaces.queuedSendNotice(directory, isOnline: true), preparingSend)
        XCTAssertEqual(Surfaces.queuedSendNotice(directory, isOnline: false), preparingSend)
        XCTAssertEqual(Surfaces.queuedSendNotice(network, isOnline: true),
                       String(localized: "Service indisponible. L’envoi repartira tout seul quand il répondra."))
        XCTAssertEqual(Surfaces.queuedSendNotice(network, isOnline: false),
                       String(localized: "Pas de connexion internet. L’envoi repartira tout seul au retour du réseau."))
    }

    /// IOS-001 : une photo de la galerie part chiffrée vers une conversation v2, écriture v2
    /// ouverte ; partout ailleurs, la feuille garde ses chemins (clair, ou ligne grisée).
    func testPhotoShareGoesEncryptedOnlyToAV2ConversationWithWritesOpen() throws {
        let states = E2EEV2ConversationStateStore(tokenStore: InMemoryTokenStore(), allowsOwner: { _ in true })
        let plain = conversation("conversation_plain_0001J7AB", encrypted: false)
        let encrypted = conversation("conversation_photo_01J7AB", encrypted: true)
        func applies(_ conversation: MessageConversation, writesEnabled: Bool) -> Bool {
            E2EEAutoPhotoShare.applies(to: conversation, writesEnabled: writesEnabled, ownerNamespace: namespace, stateStore: states)
        }
        XCTAssertFalse(applies(plain, writesEnabled: true))
        XCTAssertFalse(applies(encrypted, writesEnabled: true), "Chiffrée v1, sans genèse : ligne grisée")
        try states.record(.init(
            conversationId: encrypted.id, creatorUserId: "user_creator_01J7ABCD2345", creatorDeviceId: "device_creator_01J7ABCD",
            manifestDigest: "digest", membershipChangeNumber: 2, membershipDigest: "membership", recordedAtMs: 1
        ), ownerNamespace: namespace)
        XCTAssertTrue(applies(encrypted, writesEnabled: true))
        XCTAssertFalse(applies(encrypted, writesEnabled: false), "Écriture v2 fermée : rien ne part")
    }

    /// IOS-016 : un nouvel appareil sans sauvegarde d'historique ne lit pas les messages
    /// d'avant lui ; l'état vide le dit seulement si le serveur en annonce un.
    func testEmptyThreadSaysEarlierMessagesAreUnreadableOnlyWhenTheServerHasOne() {
        typealias Surfaces = EncryptedConversationSurfaces
        var withHistory = conversation("conversation_history_01J7AB", encrypted: true)
        withHistory.e2eeV2 = E2EEV2ConversationListState(
            lastMessage: .init(envelopeId: "env_01J7AB", senderUserId: "user_peer_01J7AB", serverTime: nil), unreadCount: 1
        )
        let empty = conversation("conversation_empty_01J7AB", encrypted: true)
        XCTAssertTrue(Surfaces.showsEarlierMessagesUnreadable(withHistory, readableCount: 0))
        XCTAssertFalse(Surfaces.showsEarlierMessagesUnreadable(withHistory, readableCount: 2), "Des messages se lisent : pas d'état vide")
        XCTAssertFalse(Surfaces.showsEarlierMessagesUnreadable(empty, readableCount: 0), "Vraiment vide : « Aucun message pour l'instant »")
    }

    /// IOS-011 : la feuille de partage d'une photo titrait « Alexandre, Camille Durand »
    /// et prenait l'avatar du premier participant, qui pouvait être le sien.
    func testShareSheetRowShowsThePeerNameAndAvatarNeverYourOwn() {
        func member(_ id: String, _ name: String, _ avatar: String) -> ConversationParticipant {
            ConversationParticipant(
                userId: id, role: "member", joinedAt: nil, lastReadAt: nil,
                user: MessageUser(id: id, name: name, email: "", avatarUrl: URL(string: avatar)), presence: nil
            )
        }
        let direct = MessageConversation(
            id: "conversation_direct_01J7AB", title: nil, isGroup: false, e2eeEnabled: true, groupPhotoUrl: nil,
            createdAt: nil, updatedAt: nil, lastMessageAt: nil, lastReadAt: nil, pinnedAt: nil,
            participants: [member("user_me_01J7AB", "Moi", "https://example.org/me.jpg"),
                           member("user_peer_01J7AB", "Camille", "https://example.org/peer.jpg")],
            lastMessage: nil
        )
        XCTAssertEqual(direct.displayTitle(excluding: "user_me_01J7AB"), "Camille")
        XCTAssertEqual(direct.displayAvatarURL(excluding: "user_me_01J7AB")?.lastPathComponent, "peer.jpg")
        XCTAssertEqual(direct.displayAvatarURL(excluding: nil)?.lastPathComponent, "me.jpg", "Sans compte connu : le premier, comme avant")
    }

    private func conversation(_ id: String, encrypted: Bool) -> MessageConversation {
        MessageConversation(
            id: id, title: "Fixture", isGroup: false, e2eeEnabled: encrypted, groupPhotoUrl: nil, createdAt: nil,
            updatedAt: nil, lastMessageAt: nil, lastReadAt: nil, pinnedAt: nil, participants: [], lastMessage: nil
        )
    }
}

/// Trousseau qui ne répond plus.
private struct FailingTokenStore: TokenStore {
    func string(for key: String) throws -> String? { throw KeychainError.unexpectedStatus(-25308) }
    func set(_ value: String, for key: String, accessibility: KeychainAccessibility) throws { throw KeychainError.unexpectedStatus(-25308) }
    func remove(_ key: String) throws { throw KeychainError.unexpectedStatus(-25308) }
    func removeAll() throws { throw KeychainError.unexpectedStatus(-25308) }
}
