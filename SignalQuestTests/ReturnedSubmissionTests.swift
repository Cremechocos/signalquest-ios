import CryptoKit
import XCTest
import os
@testable import SignalQuest

/// Un envoi gardé hors ligne que le serveur refuse au retour du réseau (COM-1) :
/// le texte revient dans le brouillon et le membre en lit la raison.
final class ReturnedSubmissionTests: XCTestCase {

    private func isolatedDefaults() throws -> UserDefaults {
        let name = "ReturnedSubmissionTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return defaults
    }

    func testRestoreDraftFillsAnEmptyDraftWithTextAndAudience() throws {
        let defaults = try isolatedDefaults()
        let namespace = LocalAccountScope.storageNamespace(for: "user:alice")
        XCTAssertTrue(ComposerViewModel.restoreDraft(text: "Plus de 5G ici", visibility: "friends",
                                                     ownerScopeId: "user:alice", defaults: defaults))
        XCTAssertEqual(defaults.string(forKey: "ComposerSheet.draftText.\(namespace)"), "Plus de 5G ici")
        XCTAssertEqual(defaults.string(forKey: "ComposerSheet.draftVisibility.\(namespace)"), "friends")
    }

    func testRestoreDraftKeepsWhatTheMemberAlreadyStartedWriting() throws {
        let defaults = try isolatedDefaults()
        let namespace = LocalAccountScope.storageNamespace(for: "user:alice")
        defaults.set("Un autre début", forKey: "ComposerSheet.draftText.\(namespace)")
        XCTAssertTrue(ComposerViewModel.restoreDraft(text: "Texte rendu", visibility: "public",
                                                     ownerScopeId: "user:alice", defaults: defaults))
        XCTAssertEqual(defaults.string(forKey: "ComposerSheet.draftText.\(namespace)"), "Un autre début\n\nTexte rendu")
        // Rendu deux fois : pas de doublon.
        ComposerViewModel.restoreDraft(text: "Texte rendu", visibility: "public", ownerScopeId: "user:alice", defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: "ComposerSheet.draftText.\(namespace)"), "Un autre début\n\nTexte rendu")
    }

    func testRestoreDraftIgnoresBlankText() throws {
        let defaults = try isolatedDefaults()
        XCTAssertFalse(ComposerViewModel.restoreDraft(text: "  \n", visibility: "public",
                                                      ownerScopeId: "user:alice", defaults: defaults))
    }

    func testSentenceEndsWithAPeriodOnlyWhenNeeded() {
        XCTAssertEqual(SQReturnedSubmission.sentence("Action non autorisée"), "Action non autorisée.")
        XCTAssertEqual(SQReturnedSubmission.sentence("Trop long !"), "Trop long !")
    }

    /// Reprise refusée (403) : le texte revient dans le brouillon, la file se vide, le membre est prévenu.
    @MainActor
    func testPostRefusedOnReplayReturnsItsTextAndTellsTheMember() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("returned-post-\(UUID().uuidString)", isDirectory: true)
        let userId = "returned-post-\(UUID().uuidString)"
        defer {
            MockURLProtocol.requestHandler = nil
            LocalAccountScope.deactivate()
            try? FileManager.default.removeItem(at: root)
        }
        LocalAccountScope.activate(userId: userId)
        let ownerScopeId = "user:\(userId)"
        let draftKey = "ComposerSheet.draftText.\(LocalAccountScope.storageNamespace(for: ownerScopeId))"
        let visibilityKey = "ComposerSheet.draftVisibility.\(LocalAccountScope.storageNamespace(for: ownerScopeId))"
        defer {
            UserDefaults.standard.removeObject(forKey: draftKey)
            UserDefaults.standard.removeObject(forKey: visibilityKey)
        }
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("synthetic-social-token")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let api = APIClient(config: .test, credentials: credentials, session: URLSession(configuration: configuration))
        let service = SocialFeedService(api: api, postOutbox: SocialPostOutboxStore(baseDirectory: root))

        let online = OSAllocatedUnfairLock(initialState: false)
        MockURLProtocol.requestHandler = { @Sendable request in
            let url = try XCTUnwrap(request.url)
            guard online.withLock({ $0 }) else { throw URLError(.notConnectedToInternet) }
            return (HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"error":"Vérifie ton e-mail pour publier.","code":"SOME_REFUSAL"}"#.utf8))
        }
        do {
            _ = try await service.publishPost(text: "Mon texte gardé", visibility: "friends", imageData: nil,
                                              imageMimeType: "image/jpeg", targetType: nil, targetId: nil,
                                              extraMetadata: nil, poll: nil, locationPrecision: nil)
            XCTFail("hors ligne, la publication reste en file")
        } catch {
            XCTAssertTrue(ComposerViewModel.staysQueued(error), "\(error)")
        }
        UserDefaults.standard.removeObject(forKey: draftKey)

        online.withLock { $0 = true }
        let told = XCTNSNotificationExpectation(name: SQReturnedSubmission.didReturn)
        // Le texte du refus dépend de la langue de l'app : on vérifie qu'il y a bien une raison.
        told.handler = { note in SQReturnedSubmission.content(from: note)?.body.isEmpty == false }
        await service.retryPendingPosts()
        await fulfillment(of: [told], timeout: 2)

        XCTAssertEqual(UserDefaults.standard.string(forKey: draftKey), "Mon texte gardé")
        let session = try XCTUnwrap(LocalAccountScope.sessionSnapshot())
        let left = try await SocialPostOutboxStore(baseDirectory: root).pending(session: session)
        XCTAssertTrue(left.isEmpty)
    }

    /// Session expirée ou mot de passe changé, puis reconnexion au même compte : la publication gardée
    /// repart, avec sa photo et sous le même identifiant (SEC-5).
    func testAPendingPostSurvivesANewSessionOfTheSameAccount() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adopted-post-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = Data("photo".utf8)
        let sha = SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined()
        let request = CreatePostRequest(text: "Gardée", visibility: "friends", targetType: nil, targetId: nil, placeLabel: nil,
                                        latitude: nil, longitude: nil, metadata: nil, attachments: nil, attachRadio: false,
                                        poll: nil, clientRequestId: "post:adopte")
        let before = LocalAccountSession(ownerScopeId: "user:adopted-post", sessionId: "avant")
        let after = LocalAccountSession(ownerScopeId: "user:adopted-post", sessionId: "apres")
        let record = SocialPostOutboxRecord(ownerScopeId: before.ownerScopeId, sessionId: before.sessionId,
                                            clientRequestId: "post:adopte", request: request, imageMimeType: "image/jpeg",
                                            imageSha256: sha, uploadedAttachment: nil, createdAt: Date(timeIntervalSince1970: 1_000))
        let store = SocialPostOutboxStore(baseDirectory: root, currentSession: { _ in true }, publisher: { _, write in try write() })
        try await store.stage(record, imageData: image, session: before)

        let kept = try await store.pending(session: after)
        XCTAssertEqual(kept, [record.adopted(by: "apres")])
        let photo = try await store.imageData(try XCTUnwrap(kept.first), session: after)
        XCTAssertEqual(photo, image)
        // Un autre compte n'en voit rien.
        let other = try await store.pending(session: LocalAccountSession(ownerScopeId: "user:autre", sessionId: "apres"))
        XCTAssertTrue(other.isEmpty)
    }

    /// Première requête encore en cours côté serveur : la publication reste en file, elle a pu partir.
    @MainActor
    func testAPostStillInProgressOnTheServerStaysQueued() {
        let busy = APIError.http(status: 409, code: "IDEMPOTENCY_IN_PROGRESS", message: "x", requestId: nil, retryAfter: nil)
        XCTAssertTrue(ComposerViewModel.staysQueued(busy))
        let refused = APIError.http(status: 409, code: "CONFLICT", message: "x", requestId: nil, retryAfter: nil)
        XCTAssertFalse(ComposerViewModel.staysQueued(refused))
    }

    /// Un texte rendu pendant une publication n'est pas effacé quand celle-ci réussit.
    @MainActor
    func testTextReturnedDuringAPublicationSurvivesItsSuccess() async throws {
        let userId = "returned-busy-\(UUID().uuidString)"
        LocalAccountScope.activate(userId: userId)
        let namespace = LocalAccountScope.storageNamespace
        defer {
            LocalAccountScope.deactivate()
            UserDefaults.standard.removeObject(forKey: "ComposerSheet.draftText.\(namespace)")
            UserDefaults.standard.removeObject(forKey: "ComposerSheet.draftVisibility.\(namespace)")
        }
        let model = ComposerViewModel(service: SocialFeedService(api: APIClient(
            config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore()))))
        model.text = "En cours d'envoi"
        model.isBusy = true
        ComposerViewModel.restoreDraft(text: "Texte rendu", visibility: "friends", ownerScopeId: "user:\(userId)")
        for _ in 0..<200 where model.restoredWhileBusy.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(model.text, "En cours d'envoi")
        model.clearDraft()
        model.isBusy = false
        model.takeRestoredWhileBusy()
        XCTAssertEqual(model.text, "Texte rendu")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "ComposerSheet.draftText.\(namespace)"), "Texte rendu")
    }

    /// Composeur resté ouvert sur « Envoi en attente » : au refus, il rend la main avec la raison.
    @MainActor
    func testOpenComposerStopsWaitingAndGivesTheReason() async throws {
        let userId = "returned-queued-\(UUID().uuidString)"
        LocalAccountScope.activate(userId: userId)
        let namespace = LocalAccountScope.storageNamespace
        defer {
            LocalAccountScope.deactivate()
            UserDefaults.standard.removeObject(forKey: "ComposerSheet.draftText.\(namespace)")
            UserDefaults.standard.removeObject(forKey: "ComposerSheet.draftVisibility.\(namespace)")
        }
        let model = ComposerViewModel(service: SocialFeedService(api: APIClient(
            config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore()))))
        model.isQueued = true
        ComposerViewModel.restoreDraft(text: "Texte rendu", visibility: "friends", ownerScopeId: "user:\(userId)")
        ComposerViewModel.announceReturn(reason: "Refusé.", ownerScopeId: "user:\(userId)")
        for _ in 0..<200 where model.isQueued { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(model.isQueued)
        XCTAssertEqual(model.errorMessage, "Refusé.")
        XCTAssertEqual(model.text, "Texte rendu")
        XCTAssertTrue(model.canPublish, "un nouvel essai est possible")
    }

    // MARK: - Texte de repli (COM-1)

    func testFallbackBodyIsNotTheMembersText() {
        XCTAssertTrue(ComposerViewModel.isFallbackBody("Photo SignalQuest", poll: nil))
        XCTAssertTrue(ComposerViewModel.isFallbackBody("Note vocale", poll: nil))
        XCTAssertTrue(ComposerViewModel.isFallbackBody("Sondage", poll: nil))
        XCTAssertTrue(ComposerViewModel.isFallbackBody("Mon dernier speedtest SignalQuest", poll: nil))
        let poll = CreatePostPoll(question: "Quel opérateur ?", options: ["A", "B"], allowMultiple: false)
        XCTAssertTrue(ComposerViewModel.isFallbackBody("Quel opérateur ?", poll: poll))
        XCTAssertFalse(ComposerViewModel.isFallbackBody("Plus de 5G ici", poll: poll))
        XCTAssertFalse(ComposerViewModel.isFallbackBody("Ma photo SignalQuest du jour", poll: nil))
    }

    func testMergedDraftAppendsWithoutDuplicate() {
        XCTAssertEqual(ComposerViewModel.mergedDraft(existing: "", returned: "Rendu"), "Rendu")
        XCTAssertEqual(ComposerViewModel.mergedDraft(existing: "Début", returned: "Rendu"), "Début\n\nRendu")
        XCTAssertNil(ComposerViewModel.mergedDraft(existing: "Début\n\nRendu", returned: "Rendu"))
        XCTAssertEqual(ComposerViewModel.mergedDraft(existing: "Bonjour, plus de 5G ici", returned: "plus de 5G"),
                       "Bonjour, plus de 5G ici\n\nplus de 5G", "contenu dans une phrase n'est pas déjà rendu")
        XCTAssertNil(ComposerViewModel.mergedDraft(existing: "Début", returned: "  "))
    }

    /// Le composeur ouvert reçoit le texte rendu, sans doublon, au lieu de l'effacer à son prochain enregistrement.
    @MainActor
    func testOpenComposerReceivesReturnedText() async throws {
        let userId = "returned-open-\(UUID().uuidString)"
        LocalAccountScope.activate(userId: userId)
        defer { LocalAccountScope.deactivate() }
        let namespace = LocalAccountScope.storageNamespace
        defer {
            UserDefaults.standard.removeObject(forKey: "ComposerSheet.draftText.\(namespace)")
            UserDefaults.standard.removeObject(forKey: "ComposerSheet.draftVisibility.\(namespace)")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let api = APIClient(config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore()),
                            session: URLSession(configuration: configuration))
        let model = ComposerViewModel(service: SocialFeedService(api: api))
        model.text = "Mon début"

        let defaults = try isolatedDefaults()
        for _ in 0..<2 {
            ComposerViewModel.restoreDraft(text: "Texte rendu", visibility: "friends",
                                           ownerScopeId: "user:\(userId)", defaults: defaults)
            // La remise passe par la file principale : on attend le résultat, pas une durée.
            for _ in 0..<200 where !model.text.contains("Texte rendu") { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        XCTAssertEqual(model.text, "Mon début\n\nTexte rendu")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "ComposerSheet.draftText.\(namespace)"), "Mon début\n\nTexte rendu")
    }
}
