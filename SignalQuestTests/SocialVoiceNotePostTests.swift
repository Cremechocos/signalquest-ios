import XCTest
import os
@testable import SignalQuest

/// Enregistrer une note vocale dans le composeur (191) : la note part par la file d'envoi des
/// publications, comme la photo, et le rejeu ne doit jamais la perdre (même famille qu'IOS-106).
final class SocialVoiceNotePostTests: XCTestCase {

    private static func requestBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            result.append(buffer, count: count)
        }
        return result
    }

    private func makeService(root: URL) throws -> SocialFeedService {
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("synthetic-social-token")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let api = APIClient(config: .test, credentials: credentials, session: URLSession(configuration: configuration))
        return SocialFeedService(api: api, postOutbox: SocialPostOutboxStore(baseDirectory: root))
    }

    @MainActor
    func testAQueuedVoiceNoteIsUploadedOnceAndJoinedToTheReplayedPost() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("social-voice-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockURLProtocol.requestHandler = nil
            LocalAccountScope.deactivate()
            try? FileManager.default.removeItem(at: root)
        }
        LocalAccountScope.activate(userId: "social-voice-\(UUID().uuidString)")
        let service = try makeService(root: root)
        let online = OSAllocatedUnfairLock(initialState: false)
        let audioUploads = OSAllocatedUnfairLock<[String]>(initialState: [])
        let postBodies = OSAllocatedUnfairLock<[[[String: String]]]>(initialState: [])
        // `@Sendable` : sans lui, la fermeture hérite du MainActor du test et Swift 6 l'arrête
        // quand CFNetwork l'appelle depuis son propre fil.
        MockURLProtocol.requestHandler = { @Sendable request in
            let url = try XCTUnwrap(request.url)
            if url.path == "/api/social/uploads/audio" {
                audioUploads.withLock { $0.append(String(decoding: Self.requestBody(request), as: UTF8.self)) }
                let body = #"{"upload":{"kind":"audio","url":"https://media.example.test/social/v1.m4a","contentType":"audio/mp4","byteSize":2048,"durationMs":4300}}"#
                return (HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            // La création du post échoue tant que le réseau manque : l'envoi reste en file.
            guard online.withLock({ $0 }) else { throw URLError(.notConnectedToInternet) }
            let json = (try? JSONSerialization.jsonObject(with: Self.requestBody(request)) as? [String: Any]) ?? [:]
            let attachments = (json["attachments"] as? [[String: Any]] ?? []).map { attachment -> [String: String] in
                let metadata = attachment["metadata"] as? [String: Any] ?? [:]
                return ["kind": attachment["kind"] as? String ?? "",
                        "url": attachment["url"] as? String ?? "",
                        "durationMs": (metadata["durationMs"] as? NSNumber)?.stringValue ?? "",
                        "contentType": metadata["contentType"] as? String ?? ""]
            }
            postBodies.withLock { $0.append(attachments) }
            return (HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"post":null,"requestId":"post-request"}"#.utf8))
        }

        let note = SocialVoiceNoteDraft(data: Data(repeating: 7, count: 2_048), durationMs: 4_300)
        do {
            _ = try await service.publishPost(text: "Note vocale", visibility: "public", imageData: nil, imageMimeType: "image/jpeg",
                                              targetType: nil, targetId: nil, extraMetadata: nil,
                                              voiceNote: note, poll: nil, locationPrecision: nil)
            XCTFail("hors ligne, la création doit échouer et l'envoi rester en file")
        } catch {
            XCTAssertTrue(ComposerViewModel.staysQueued(error), "\(error)")
        }
        XCTAssertEqual(audioUploads.withLock { $0.count }, 1, "la note est envoyée avant la création")
        XCTAssertTrue(audioUploads.withLock { $0.first ?? "" }.contains(#"name="durationMs""#))
        XCTAssertTrue(audioUploads.withLock { $0.first ?? "" }.contains("audio/mp4"))

        online.withLock { $0 = true }
        await service.retryPendingPosts()

        XCTAssertEqual(audioUploads.withLock { $0.count }, 1, "le rejeu ne renvoie pas le fichier déjà reçu")
        let sent = postBodies.withLock { $0 }
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first, [["kind": "audio", "url": "https://media.example.test/social/v1.m4a",
                                     "durationMs": "4300", "contentType": "audio/mp4"]],
                       "la requête rejouée porte la note, avec sa durée et son type")
        let session = try XCTUnwrap(LocalAccountScope.sessionSnapshot())
        let left = try await SocialPostOutboxStore(baseDirectory: root).pending(session: session)
        XCTAssertTrue(left.isEmpty, "accusé : la file est vide")
    }

    func testATooLargeVoiceNoteIsRefusedBeforeAnyRequest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("social-voice-big-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockURLProtocol.requestHandler = nil
            LocalAccountScope.deactivate()
            try? FileManager.default.removeItem(at: root)
        }
        LocalAccountScope.activate(userId: "social-voice-big-\(UUID().uuidString)")
        let service = try makeService(root: root)
        let requests = OSAllocatedUnfairLock(initialState: 0)
        MockURLProtocol.requestHandler = { request in
            requests.withLock { $0 += 1 }
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
        }
        let note = SocialVoiceNoteDraft(data: Data(count: SocialPostOutboxStore.maximumAudioBytes + 1), durationMs: 60_000)
        do {
            _ = try await service.publishPost(text: "Note vocale", visibility: "public", imageData: nil, imageMimeType: "image/jpeg",
                                              targetType: nil, targetId: nil, extraMetadata: nil,
                                              voiceNote: note, poll: nil, locationPrecision: nil)
            XCTFail("au-delà de 5 Mo, refus local")
        } catch {
            XCTAssertEqual(error as? SocialPostOutboxError, .audioTooLarge)
            XCTAssertEqual(error.localizedDescription, SQAddress.appIsFrench ? "Note vocale trop volumineuse. Limite : 5 Mo." : "Voice note too large. Limit: 5 MB.")
        }
        XCTAssertEqual(requests.withLock { $0 }, 0)
    }

    func testUploadingThePhotoKeepsTheVoiceNoteOfTheQueuedRecord() throws {
        let request = CreatePostRequest(text: "t", visibility: "public", targetType: nil, targetId: nil, placeLabel: nil,
                                        latitude: nil, longitude: nil, metadata: nil, attachments: nil, attachRadio: false, poll: nil)
        let record = SocialPostOutboxRecord(ownerScopeId: "o", sessionId: "s", clientRequestId: "post:1", request: request,
                                            imageMimeType: "image/jpeg", imageSha256: "img", uploadedAttachment: nil,
                                            createdAt: Date(timeIntervalSince1970: 0), audioSha256: "aud", audioDurationMs: 4_300)
        let photo = CreatePostAttachment(kind: "image", url: URL(string: "https://media.example.test/p.jpg"), thumbnailUrl: nil,
                                         altText: nil, metadata: nil)
        let withPhoto = record.with(uploadedAttachment: photo)
        XCTAssertEqual(withPhoto.audioSha256, "aud", "reconstruire champ par champ perdait l'audio (IOS-106)")
        XCTAssertEqual(withPhoto.audioDurationMs, 4_300)
        XCTAssertEqual(withPhoto.uploadedAttachment, photo)
        let voice = try SocialAudioUploadResponse(upload: .init(url: URL(string: "https://media.example.test/v.m4a"), contentType: nil, durationMs: nil))
            .attachment(fallbackDurationMs: 4_300)
        let both = withPhoto.with(uploadedAudio: voice)
        XCTAssertEqual(both.uploadedAttachment, photo)
        XCTAssertEqual(both.uploadedAudio?.kind, "audio")
        XCTAssertEqual(both.uploadedAudio?.metadata?["durationMs"], .number(4_300), "durée du composeur si le serveur n'en renvoie pas")
        XCTAssertEqual(both.uploadedAudio?.metadata?["contentType"], .string("audio/mp4"))

        // Un envoi mis en file avant la 191 n'a pas de champs audio : il se relit tel quel.
        let legacy = try JSONEncoder.signalQuest.encode(record.with(uploadedAttachment: photo))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        json.removeValue(forKey: "audioSha256")
        json.removeValue(forKey: "audioDurationMs")
        let decoded = try JSONDecoder.signalQuest.decode(SocialPostOutboxRecord.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.audioSha256)
        XCTAssertNil(decoded.uploadedAudio)

        XCTAssertThrowsError(try SocialAudioUploadResponse(upload: .init(url: nil, contentType: nil, durationMs: 1)).attachment(fallbackDurationMs: 1))
    }

    @MainActor
    func testTheComposerSendsTheRecordedFileWithItsDurationInMilliseconds() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1, 2, 3]).write(to: url)
        let draft = try ComposerViewModel.voiceNoteDraft((url: url, duration: 4.3456))
        XCTAssertEqual(draft.data, Data([1, 2, 3]))
        XCTAssertEqual(draft.durationMs, 4_346)
        XCTAssertEqual(VoiceNoteRecorder(limit: 60).limit, 60, "60 s pour une note du fil, comme Android")
        XCTAssertEqual(VoiceNoteRecorder().limit, 120, "la messagerie garde ses 120 s")
    }
}
