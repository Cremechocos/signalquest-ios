import XCTest
@testable import SignalQuest

/// Limites de remontée de l'historique et de taille des pièces jointes d'une conversation.
final class ConversationHistoryLimitsTests: XCTestCase {
    /// La recherche couvre tout ce que le magasin v2 garde : remonter jusqu'à un résultat ancien
    /// doit pouvoir lire autant de pages que le plafond en contient.
    func testSearchClimbCoversEveryMessageTheV2StoreKeeps() {
        let pages = EncryptedConversationSurfaces.searchPageLimit(usesV2: true)
        XCTAssertGreaterThanOrEqual(pages * E2EEV2ThreadWindow.pageSize, E2EEV2MessageStoreV2.maxMessages)
        XCTAssertGreaterThan(pages, EncryptedConversationSurfaces.searchPageLimit(usesV2: false))
    }

    func testFileLimitFollowsTheTargetConversation() {
        let plain = EncryptedConversationSurfaces.maxFileBytes(usesV2: false)
        let encrypted = EncryptedConversationSurfaces.maxFileBytes(usesV2: true)
        XCTAssertEqual(plain, MessageAttachmentOutboxStore.maximumSourceBytes)
        XCTAssertEqual(encrypted, Int(E2EEAutoContentR17.maxFileBytes))
        XCTAssertTrue(EncryptedConversationSurfaces.fitsFile(plain + 1, usesV2: true))
        XCTAssertFalse(EncryptedConversationSurfaces.fitsFile(plain + 1, usesV2: false))
    }

    /// Les pièces en attente tiennent toutes en mémoire : leur poids se cumule.
    func testStagedFilesShareOneLimit() {
        let limit = EncryptedConversationSurfaces.maxFileBytes(usesV2: true)
        XCTAssertTrue(EncryptedConversationSurfaces.fitsWithStaged(limit, stagedBytes: 0))
        XCTAssertFalse(EncryptedConversationSurfaces.fitsWithStaged(limit, stagedBytes: 1))
        XCTAssertFalse(EncryptedConversationSurfaces.fitsWithStaged(1, stagedBytes: limit))
    }

    /// Une vidéo lourde n'est proposée qu'aux conversations qui la prendront.
    func testHeavySharesOnlyGoToV2Conversations() {
        func manifest(_ kind: ShareInbox.Kind, _ byteCount: Int) -> ShareInbox.Manifest {
            ShareInbox.Manifest(id: "s", createdAt: Date(timeIntervalSince1970: 0), text: nil, url: nil,
                                items: [ShareInbox.Item(kind: kind, fileName: "f", uti: "public.data", byteCount: byteCount)])
        }
        let plain = EncryptedConversationSurfaces.maxFileBytes(usesV2: false)
        XCTAssertTrue(ShareDestinationPolicy.conversationAccepts(manifest(.video, plain), toEncrypted: false, route: .plain))
        XCTAssertFalse(ShareDestinationPolicy.conversationAccepts(manifest(.video, plain + 1), toEncrypted: false, route: .plain))
        XCTAssertTrue(ShareDestinationPolicy.conversationAccepts(manifest(.file, plain + 1), toEncrypted: true, route: .v2))
        // Une image est réduite à l'envoi : sa taille d'origine ne compte pas.
        XCTAssertTrue(ShareDestinationPolicy.conversationAccepts(manifest(.image, plain + 1), toEncrypted: false, route: .plain))
    }

    /// Le dépôt de l'extension accepte ce que la plus large des conversations accepte.
    func testShareInboxLimitIsTheWidestConversationLimit() {
        XCTAssertEqual(ShareInbox.maxFileBytes, EncryptedConversationSurfaces.maxFileBytes(usesV2: true))
    }
}
