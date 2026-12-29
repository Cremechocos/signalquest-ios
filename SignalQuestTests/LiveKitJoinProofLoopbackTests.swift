#if canImport(LiveKit) && DEBUG
import AVFAudio
import CoreVideo
import CryptoKit
import LiveKit
import SwiftUI
import XCTest
@testable import SignalQuest

/// Banc local du jalon A (plan 3, lot 8) : des appareils iOS rejoignent un vrai
/// serveur LiveKit en mode développement, sur la boucle locale, et échangent
/// leurs preuves de jonction sur le canal de données chiffré (spec §10.4).
///
/// Lancé seulement avec `TEST_RUNNER_SQ_LIVEKIT_LOOPBACK_URL=ws://127.0.0.1:7880`
/// et `livekit-server --dev` (clé `devkey`, secret `secret`). Pas de micro ni de
/// caméra au simulateur : les médias se limitent à une piste vidéo d'images
/// synthétiques.
final class LiveKitJoinProofLoopbackTests: XCTestCase {
    private struct Device {
        let userId: String
        let deviceId: String
        let key: P256.Signing.PrivateKey

        /// Identité LiveKit d'un appareil dans un appel chiffré (§10.4).
        var identity: String { E2EEV2CallJoinProof.livekitIdentity(userId: userId, deviceId: deviceId) }
    }

    private final class RawDataRecorder: NSObject, RoomDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var stored = 0
        private var type: EncryptionType?
        private var sender: String?

        var count: Int { lock.lock(); defer { lock.unlock() }; return stored }
        var lastType: EncryptionType? { lock.lock(); defer { lock.unlock() }; return type }
        var lastSender: String? { lock.lock(); defer { lock.unlock() }; return sender }

        func room(_ room: Room, participant: RemoteParticipant?, didReceiveData data: Data, forTopic topic: String, encryptionType: EncryptionType) {
            lock.lock(); defer { lock.unlock() }
            stored += 1
            type = encryptionType
            sender = participant?.identity?.stringValue
        }
    }

    @MainActor
    private final class Recorder {
        var losses: [E2EEV2CallTrustLoss] = []
        var data: [(sender: String?, payload: Data, topic: String)] = []
    }

    @MainActor
    func testTwoDevicesProveEachOtherThenExchangeData() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]

        let (aliceClient, _) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, brunoLog) = try await join(url, call, as: bruno, trusting: directory)

        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        try await aliceClient.publishData(Data("bonjour".utf8), topic: "sq.test.hello")
        try await waitUntil("donnée d'un participant prouvé") {
            brunoLog.data.contains { $0.topic == "sq.test.hello" && $0.sender == alice.identity }
        }
        XCTAssertFalse(brunoLog.data.contains { $0.topic == E2EEV2CallJoinProof.topic }, "Une preuve n'atteint jamais l'app")
        XCTAssertEqual(aliceClient.state, .connected)
        XCTAssertEqual(brunoClient.state, .connected)
    }

    /// Le vrai moteur audio, comme avec CallKit : indisponible jusqu'à l'activation de la session, qui arrive avant
    /// la publication du micro, pendant, ou jamais. Le micro se chiffre et reste publié dans les deux premiers cas ;
    /// sans activation, l'appel échoue au bout de 10 secondes (premiers appels réels, 28/12). Demande le micro du simulateur.
    @MainActor
    func testTheMicrophoneIsEncryptedOnceCallKitActivatesTheAudio() async throws {
        let url = try loopbackURL()
        guard AVAudioSession.sharedInstance().recordPermission == .granted else { throw XCTSkip("Micro du simulateur non autorisé") }
        for activation in [0, 0.3, 2, nil] as [TimeInterval?] {
            let call = try makeCall()
            let alice = device("alice")
            let session = try E2EEV2LiveKitSession.make(epochKey: call.epochKey, descriptor: call.descriptor, join: nil)
            let client = LiveKitClient()
            addTeardownBlock { await client.disconnect() }
            client.prepareCallKitAudioSession()
            if let activation {
                func activate() throws {
                    try AVAudioSession.sharedInstance().setActive(true)
                    client.audioSessionDidActivate(.sharedInstance())
                }
                if activation == 0 { try activate() } else {
                    Task { @MainActor in
                        try await Task.sleep(for: .seconds(activation))
                        try activate()
                    }
                }
            }
            let start = Date()
            await client.connect(
                url: url, token: try token(identity: alice.identity, room: call.roomName), room: call.roomName,
                video: false, managesAudioSession: false, e2eeSession: session
            )
            let elapsed = Date().timeIntervalSince(start)
            let label = activation.map { "activation à \($0) s" } ?? "jamais activé"
            print("QA micro \(label) : état=\(client.state) en \(elapsed) s, coupé=\(client.isMicMuted), erreur=\(client.mediaErrorMessage ?? "aucune")")
            if activation != nil {
                XCTAssertEqual(client.state, .connected, label)
                XCTAssertLessThan(elapsed, 8, label)
                XCTAssertNil(client.mediaErrorMessage, label)
                try await waitUntil("micro ouvert (\(label))", timeout: 3) { !client.isMicMuted }
            } else {
                XCTAssertNotEqual(client.state, .connected)
                XCTAssertGreaterThan(elapsed, 9)
            }
            await client.disconnect()
            client.audioSessionDidDeactivate(.sharedInstance())
        }
    }

    /// Un micro coupé le reste au retour dans l'app et dans l'appel repris : seul le bouton le rouvre. Un micro ouvert,
    /// lui, revient ouvert.
    @MainActor
    func testAMutedMicrophoneStaysMutedUntilTheMemberOpensIt() async throws {
        let url = try loopbackURL()
        guard AVAudioSession.sharedInstance().recordPermission == .granted else { throw XCTSkip("Micro du simulateur non autorisé") }
        enum Meanwhile: CaseIterable { case nothing, memberUnmutes, neverMuted }
        for meanwhile in Meanwhile.allCases {
            let call = try makeCall()
            let alice = device("alice"), bruno = device("bruno")
            let (client, log) = try await join(url, call, as: alice, trusting: [alice, bruno], withRealMicrophone: true)
            let (brunoClient, _) = try await join(url, call, as: bruno, trusting: [alice, bruno])
            try await waitUntil("micro ouvert (\(meanwhile))") { !client.isMicMuted && client.isE2EEVerified }
            if meanwhile != .neverMuted {
                client.setMuted(true)
                try await waitUntil("micro coupé (\(meanwhile))") { client.isMicMuted }
            }
            client.retryMicrophoneIfNeeded()
            try await Task.sleep(for: .seconds(1))
            print("QA retour dans l'app (\(meanwhile)) : coupé=\(client.isMicMuted)")
            XCTAssertEqual(client.isMicMuted, meanwhile != .neverMuted, "Retour dans l'app (\(meanwhile))")
            client.onRejoinNeeded = {}
            await client.leaveForRejoin()
            if meanwhile == .memberUnmutes { client.setMuted(false) }
            let result = await client.rejoin(url: url, token: try token(identity: alice.identity, room: call.roomName), room: call.roomName)
            XCTAssertEqual(result, .joined, "\(meanwhile)")
            try await Task.sleep(for: .seconds(2))
            print("QA appel repris (\(meanwhile)) : coupé=\(client.isMicMuted)")
            XCTAssertEqual(client.isMicMuted, meanwhile == .nothing, "Appel repris (\(meanwhile))")
            XCTAssertEqual(client.state, .connected, "\(meanwhile)")
            XCTAssertEqual(log.losses, [], "\(meanwhile)")
            await client.disconnect()
            await brunoClient.disconnect()
            client.audioSessionDidDeactivate(.sharedInstance())
        }
    }

    @MainActor
    func testUnknownDeviceEndsTheCallAtOnce() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), mallory = device("mallory")

        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: [alice])
        let (malloryClient, malloryLog) = try await join(url, call, as: mallory, trusting: [alice, mallory])

        try await waitUntil("appel coupé par une preuve d'un appareil inconnu", timeout: 8) {
            aliceLog.losses == [.joinProof]
        }
        XCTAssertTrue(malloryLog.losses.isEmpty, "La preuve de Mallory est bien partie : \(malloryLog.losses)")
        XCTAssertTrue(malloryClient.isE2EEVerified, "Mallory, lui, a reçu et accepté la preuve d'Alice")
        XCTAssertEqual(aliceClient.state, .ended)
        XCTAssertFalse(aliceClient.isE2EEVerified)
    }

    @MainActor
    func testParticipantWithoutProofEndsTheCallAfterThirtySeconds() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice")

        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: [alice])
        // Même clé de trame, mais aucune preuve envoyée.
        _ = try await join(url, call, as: nil, identity: "lk_silent", trusting: [])

        try await Task.sleep(for: .seconds(27))
        XCTAssertTrue(aliceLog.losses.isEmpty, "Le délai de 30 secondes n'est pas écoulé")
        XCTAssertFalse(aliceClient.isE2EEVerified, "Pas de cadenas sans preuve")
        XCTAssertNotNil(aliceClient.remoteJoinedAt)
        XCTAssertNil(aliceClient.talkingSince, "Personne n'est prouvé : la durée ne compte pas")
        try await waitUntil("appel coupé faute de preuve", timeout: 7) { aliceLog.losses == [.joinProof] }
        XCTAssertEqual(aliceClient.state, .ended)
    }

    @MainActor
    func testUnencryptedDataEndsTheCall() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice")

        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: [alice])
        let plain = LiveKitClient()
        addTeardownBlock { await plain.disconnect() }
        await plain.connect(
            url: url, token: try token(identity: "lk_plain", room: call.roomName), room: call.roomName,
            video: false, managesAudioSession: false, e2eeSession: nil, mediaSetupMode: .localQADataOnly
        )
        try await waitUntil("client en clair connecté") { plain.state == .connected }
        // Un paquet envoyé avant que le serveur annonce son émetteur peut se perdre.
        for _ in 0..<16 where aliceLog.losses.isEmpty {
            try await plain.publishData(Data("en clair".utf8), topic: "sq.test.plain")
            try await Task.sleep(for: .milliseconds(500))
        }

        try await waitUntil("paquet en clair refusé", timeout: 8) { aliceLog.losses == [.verification] }
        XCTAssertFalse(aliceLog.data.contains { $0.topic == "sq.test.plain" }, "Rien de ce paquet n'atteint l'app")
        XCTAssertEqual(aliceClient.state, .ended)
    }

    /// Une piste vidéo publiée en clair par un appareil connu de l'appel y met
    /// fin dès son arrivée, avant le délai de la preuve de jonction : rien n'en
    /// est rendu (spec §10.4).
    @MainActor
    func testUnencryptedVideoTrackEndsTheCall() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: [alice, bruno])

        // Bruno, connu d'Alice, rejoint sans chiffrement et publie une piste vidéo.
        let plain = Room()
        addTeardownBlock { await plain.disconnect() }
        try await plain.connect(url: url.absoluteString, token: try token(identity: bruno.identity, room: call.roomName))
        let track = await LocalVideoTrack.createBufferTrack(name: "sq-test-clair", source: .camera)
        let capturer = try XCTUnwrap(track.capturer as? BufferCapturer)
        let frame = try pixelBuffer()
        // Le SDK attend les dimensions de la première image avant de publier.
        let feeder = Task { @MainActor in
            while !Task.isCancelled {
                capturer.capture(frame)
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        defer { feeder.cancel() }
        _ = try await plain.localParticipant.publish(videoTrack: track)

        try await waitUntil("piste en clair refusée", timeout: 9) { !aliceLog.losses.isEmpty }
        XCTAssertEqual(aliceLog.losses.first, .verification, "Coupé par la piste en clair, pas par le délai de preuve")
        XCTAssertEqual(aliceClient.state, .ended)
        XCTAssertFalse(aliceClient.isE2EEVerified)
    }

    /// Seul un participant prouvé est reçu : ses pistes chiffrées sont abonnées
    /// après sa preuve ; celles d'un participant sans preuve ne le sont jamais.
    @MainActor
    func testOnlyProvenParticipantsAreReceived() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, _) = try await join(url, call, as: bruno, trusting: directory)
        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        aliceClient.participantName = { $0 == bruno.userId ? "Bruno" : nil }
        try await brunoClient.debugPublishSyntheticVideo(frame: try pixelBuffer())
        try await waitUntil("vidéo du participant prouvé reçue", timeout: 15) {
            aliceClient.debugRemoteSubscriptions()[bruno.identity] == true
        }
        try await waitUntil("vidéo déchiffrée avec la clé de l'appel", timeout: 10) {
            aliceClient.remoteVideos.contains { $0.participantID == bruno.identity }
        }
        XCTAssertEqual(brunoClient.debugLocalTrackEvents, [.publishedMuted, .cryptorOK, .unmuted],
                       "Publiée muette, réactivée seulement une fois son chiffreur à « OK »")
        XCTAssertEqual(aliceClient.remoteVideos.first { $0.participantID == bruno.identity }?.displayName, "Bruno",
                       "Nom de l'utilisateur prouvé, jamais celui du jeton")

        // Même clé de trame, mais aucune preuve : sa vidéo n'est jamais abonnée.
        let (silent, _) = try await join(url, call, as: nil, identity: "lk_silent_video", trusting: [])
        try await silent.debugPublishSyntheticVideo(frame: try pixelBuffer())
        try await waitUntil("publication du participant sans preuve vue", timeout: 8) {
            aliceClient.debugRemotePublishers().contains("lk_silent_video")
        }
        // Pendant tout le délai laissé pour prouver, rien de lui n'est reçu ni montré.
        for _ in 0..<25 {
            XCTAssertNotEqual(aliceClient.debugRemoteSubscriptions()["lk_silent_video"], true, "Jamais abonnée sans preuve")
            XCTAssertFalse(aliceClient.remoteVideos.contains { $0.participantID == "lk_silent_video" })
            XCTAssertFalse(aliceClient.showsVerifiedLock)
            try await Task.sleep(for: .seconds(1))
        }
        try await waitUntil("appel coupé faute de preuve", timeout: 12) { aliceLog.losses == [.joinProof] }
    }

    /// Une reconnexion complète réarme le marqueur SIF dans le SDK : un appel
    /// chiffré prend fin. Une reconnexion rapide le laisse continuer.
    @MainActor
    func testFullReconnectEndsAnEncryptedCallButAQuickOneDoesNot() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, brunoLog) = try await join(url, call, as: bruno, trusting: directory)
        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }

        try await brunoClient.debugSimulate(.quickReconnect)
        try await Task.sleep(for: .seconds(3))
        XCTAssertTrue(brunoLog.losses.isEmpty, "Reconnexion rapide : l'appel continue (\(brunoLog.losses))")
        XCTAssertEqual(brunoClient.state, .connected)

        try await aliceClient.debugSimulate(.fullReconnect)
        try await waitUntil("appel coupé par la reconnexion complète", timeout: 8) { aliceLog.losses == [.reconnected] }
        XCTAssertEqual(aliceClient.state, .ended)
    }

    // MARK: Reprise après une coupure (§10.6, CALL-REJOIN-1)

    /// La salle d'Alice doit repartir de zéro : elle la quitte et rejoint le même appel. Chacun reprouve l'autre et la
    /// vidéo de Bruno revient, sans fin d'appel.
    @MainActor
    func testAnEncryptedCallComesBackAfterAFullReconnect() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, brunoLog) = try await join(url, call, as: bruno, trusting: directory)
        var results: [LiveKitClient.RejoinResult] = []
        let fresh = try token(identity: alice.identity, room: call.roomName)
        aliceClient.onRejoinNeeded = {
            Task { @MainActor in
                await aliceClient.leaveForRejoin()
                results.append(await aliceClient.rejoin(url: url, token: fresh, room: call.roomName))
            }
        }
        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        let joinedAt = try XCTUnwrap(aliceClient.talkingSince)
        try await brunoClient.debugPublishSyntheticVideo(frame: try pixelBuffer())
        try await waitUntil("vidéo chiffrée montrée", timeout: 15) {
            aliceClient.remoteVideos.contains { $0.participantID == bruno.identity }
        }

        // À comparer à l'heure où le serveur voit entrer la nouvelle session : la clé est remplacée avant.
        LiveKitClient.qaDataTrace = { line in
            if line == "clé remplacée" { print("[QA clé] \(Int64(Date().timeIntervalSince1970 * 1_000)) \(line)") }
        }
        defer { LiveKitClient.qaDataTrace = nil }
        print("[QA clé] \(Int64(Date().timeIntervalSince1970 * 1_000)) reconnexion complète demandée")
        try await aliceClient.debugSimulate(.fullReconnect)
        try await waitUntil("salle quittée", timeout: 5) { aliceClient.isRejoining || !results.isEmpty }
        XCTAssertFalse(aliceClient.isE2EEVerified, "Cadenas retiré pendant la coupure")
        XCTAssertEqual(aliceClient.state, .connected, "L'appel reste en cours")
        try await waitUntil("reprise vérifiée des deux côtés", timeout: 15) {
            results == [.joined] && aliceClient.isE2EEVerified && brunoClient.isE2EEVerified && !aliceClient.isReconnecting
        }
        try await waitUntil("vidéo de nouveau montrée", timeout: 15) {
            aliceClient.remoteVideos.contains { $0.participantID == bruno.identity }
        }
        XCTAssertEqual(aliceLog.losses + brunoLog.losses, [], "Aucune fin d'appel")
        XCTAssertEqual(aliceClient.talkingSince, joinedAt, "La durée de l'appel continue")
        XCTAssertEqual(aliceClient.rejoinBudget.rejoined, 1)
        XCTAssertNil(aliceClient.rejoinBudget.lostAt, "Reprise finie : la coupure suivante a son propre chronomètre")

        try await Task.sleep(for: .seconds(11))
        XCTAssertEqual(aliceLog.losses + brunoLog.losses, [], "Le délai de preuve ne coupe personne")
        XCTAssertTrue(aliceClient.isE2EEVerified && brunoClient.isE2EEVerified)
    }

    /// Alice revient avant que le serveur ait vu sa coupure : Bruno ne reçoit ni départ ni arrivée, seul le `sid`
    /// change. Elle est à prouver de nouveau, et sa nouvelle preuve suffit.
    @MainActor
    func testAFastReturnUnderTheSameIdentityIsProvenAgain() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let (first, _) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, brunoLog) = try await join(url, call, as: bruno, trusting: directory)
        try await waitUntil("preuves échangées") { first.isE2EEVerified && brunoClient.isE2EEVerified }
        var wasUnproven = false
        let watch = brunoClient.$isE2EEVerified.sink { if !$0 { wasUnproven = true } }
        defer { watch.cancel() }

        let (second, secondLog) = try await join(url, call, as: alice, trusting: directory)
        try await waitUntil("Alice reprouvée") { wasUnproven && second.isE2EEVerified && brunoClient.isE2EEVerified }
        try await Task.sleep(for: .seconds(11))
        XCTAssertEqual(brunoLog.losses + secondLog.losses, [], "Aucune fin d'appel")
        XCTAssertTrue(second.isE2EEVerified && brunoClient.isE2EEVerified)
    }

    /// Quitter la salle avec des envois encore en route : l'autre les lit ou ne les reçoit pas, et l'appel continue.
    @MainActor
    func testMessagesStillOnTheirWayDoNotEndTheCall() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, brunoLog) = try await join(url, call, as: bruno, trusting: directory)
        for round in 1...3 {
            try await waitUntil("preuves échangées (\(round))") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
            for _ in 0..<40 {
                Task { @MainActor in try? await aliceClient.publishData(Data("en route".utf8), topic: "sq.test.hello") }
            }
            await Task.yield()
            await aliceClient.leaveForRejoin()
            let back = await aliceClient.rejoin(url: url, token: try token(identity: alice.identity, room: call.roomName), room: call.roomName)
            XCTAssertEqual(back, .joined, "Retour n° \(round)")
            XCTAssertEqual(aliceLog.losses + brunoLog.losses, [], "Aucune fin d'appel (\(round))")
            XCTAssertEqual(brunoClient.e2eeDataDecryptionFailureCount, 0, "Tout ce qui arrive est lisible (\(round))")
        }
        try await waitUntil("reprise vérifiée des deux côtés") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
    }

    /// Le réseau coupe pendant que nos preuves partent : ces envois ratés ne finissent pas l'appel, il se reprend.
    @MainActor
    func testACutWhileProofsAreOnTheirWayIsRejoined() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: [alice, bruno])
        let (brunoClient, brunoLog) = try await join(url, call, as: bruno, trusting: [alice, bruno])
        var results: [LiveKitClient.RejoinResult] = []
        let fresh = try token(identity: alice.identity, room: call.roomName)
        aliceClient.onRejoinNeeded = {
            Task { @MainActor in
                await aliceClient.leaveForRejoin()
                results.append(await aliceClient.rejoin(url: url, token: fresh, room: call.roomName))
            }
        }
        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        // Chaque retour du réseau rediffuse notre preuve : il y en a toujours une en route quand la liaison tombe.
        let proofs = Task { @MainActor in
            while !Task.isCancelled, !aliceClient.isRejoining {
                aliceClient.networkChanged(isAvailable: false)
                aliceClient.networkChanged(isAvailable: true)
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        defer { proofs.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        try await aliceClient.debugSimulate(.fullReconnect)
        try await waitUntil("reprise vérifiée des deux côtés", timeout: 20) {
            results == [.joined] && aliceClient.isE2EEVerified && brunoClient.isE2EEVerified
        }
        XCTAssertEqual(aliceLog.losses + brunoLog.losses, [], "Aucune fin d'appel")
        XCTAssertEqual(aliceClient.state, .connected)
    }

    /// Un départ qui traîne : micro et lecture coupés aussitôt, clé de l'ancienne salle remplacée au bout de 2 secondes.
    @MainActor
    func testASlowDepartureIsSilentAtOnceAndDropsItsKey() async throws {
        let url = try loopbackURL()
        guard AVAudioSession.sharedInstance().recordPermission == .granted else { throw XCTSkip("Micro du simulateur non autorisé") }
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: [alice, bruno], withRealMicrophone: true)
        let (brunoClient, brunoLog) = try await join(url, call, as: bruno, trusting: [alice, bruno])
        try await brunoClient.debugPublishSyntheticVideo(frame: try pixelBuffer())
        try await waitUntil("micro ouvert et vidéo montrée", timeout: 15) {
            !aliceClient.isMicMuted && aliceClient.isE2EEVerified && !aliceClient.remoteVideos.isEmpty
        }
        let microphone = try XCTUnwrap(aliceClient.debugLocalTracks.first { $0.source == .microphone })
        let received = try XCTUnwrap(aliceClient.remoteVideos.first?.track as? Track)
        XCTAssertFalse(microphone.isMuted)
        XCTAssertEqual(received.trackState, .started)

        final class Moments: @unchecked Sendable { var replaced: [ContinuousClock.Instant] = [] }
        let moments = Moments()
        LiveKitClient.qaDataTrace = { if $0 == "clé remplacée" { moments.replaced.append(.now) } }
        defer { LiveKitClient.qaDataTrace = nil }
        aliceClient.debugLeaveHold = .seconds(5)
        let start = ContinuousClock.now
        let leaving = Task { @MainActor in await aliceClient.leaveForRejoin() }
        try await waitUntil("micro et lecture coupés", timeout: 1) { microphone.isMuted && received.trackState == .stopped }
        XCTAssertTrue(moments.replaced.isEmpty, "Les envois en route gardent la clé que l'autre connaît")
        await leaving.value
        let first = try XCTUnwrap(moments.replaced.first)
        XCTAssertLessThan(start.duration(to: first), .seconds(4), "Clé remplacée sans attendre le départ")
        aliceClient.debugLeaveHold = nil
        let back = await aliceClient.rejoin(url: url, token: try token(identity: alice.identity, room: call.roomName), room: call.roomName)
        XCTAssertEqual(back, .joined)
        try await waitUntil("reprise vérifiée, micro rouvert", timeout: 15) {
            aliceClient.isE2EEVerified && brunoClient.isE2EEVerified && !aliceClient.isMicMuted
        }
        XCTAssertEqual(aliceLog.losses + brunoLog.losses, [], "Aucune fin d'appel")
    }

    /// Une ancienne salle qui ne s'arrête jamais : l'appel prend fin à 30 secondes, au lieu de rester sur « Reconnexion… ».
    @MainActor
    func testADepartureThatNeverEndsStillEndsTheCallInTime() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let session = try JSONDecoder().decode(
            CallSession.self, from: Data(#"{"callId":"\#(call.descriptor.callId)","status":"ACTIVE"}"#.utf8)
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let network = URLSession(configuration: configuration)
        defer { network.invalidateAndCancel() }
        let manager = CallManager(
            callsService: CallReliabilityTests.ReachableCalls(session: session),
            api: APIClient(config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore()), session: network)
        )
        let (client, _) = try await join(url, call, as: alice, trusting: [alice, bruno], with: manager.liveKit)
        manager.debugAdopt(.init(
            id: UUID(), callId: call.descriptor.callId, conversationId: call.descriptor.conversationId, handle: "Bruno",
            hasVideo: false, isOutgoing: true, requiresE2EE: true,
            e2eeDescriptor: .init(
                signed: .init(canonical: "essai", signatureB64: ""), callerDeviceId: alice.deviceId, descriptor: call.descriptor
            )
        ))
        client.debugLeaveHold = .seconds(120)
        let start = ContinuousClock.now
        try await client.debugSimulate(.fullReconnect)
        try await waitUntil("salle à quitter", timeout: 5) { client.isRejoining }
        try await waitUntil("appel terminé", timeout: 35) { manager.endNotice != nil }
        XCTAssertGreaterThan(start.duration(to: .now), .seconds(27))
        XCTAssertEqual(manager.endNotice?.title, String(localized: "Connexion perdue"))
        try await waitUntil("plus aucun appel", timeout: 5) { manager.activeCall == nil }
    }

    /// Un essai manqué ne finit pas l'appel et ne compte pas dans les dix : le suivant repart avec la même clé.
    @MainActor
    func testAFailedAttemptIsFollowedByAnother() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, brunoLog) = try await join(url, call, as: bruno, trusting: directory)
        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }

        await aliceClient.leaveForRejoin()
        let refused = await aliceClient.rejoin(url: url, token: "jeton.refusé", room: call.roomName)
        XCTAssertEqual(refused, .failed)
        XCTAssertEqual(aliceClient.state, .connected)
        XCTAssertTrue(aliceClient.isReconnecting)
        XCTAssertEqual(aliceClient.rejoinBudget.rejoined, 0)
        let accepted = await aliceClient.rejoin(url: url, token: try token(identity: alice.identity, room: call.roomName), room: call.roomName)
        XCTAssertEqual(accepted, .joined)
        try await waitUntil("reprise vérifiée des deux côtés") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        XCTAssertEqual(aliceLog.losses + brunoLog.losses, [])

        // Raccroché pendant la coupure : plus aucun essai n'aboutit. Bruno, lui, sait qui attendre.
        var left: [String] = []
        brunoClient.onParticipantLeft = { left.append($0) }
        await aliceClient.leaveForRejoin()
        try await waitUntil("départ annoncé") { left == [alice.userId] }
        XCTAssertFalse(brunoClient.isInRoom(userId: alice.userId))
        XCTAssertEqual(brunoClient.state, .connected, "Un départ ne termine plus l'appel")
        await aliceClient.disconnect()
        let late = await aliceClient.rejoin(url: url, token: try token(identity: alice.identity, room: call.roomName), room: call.roomName)
        XCTAssertEqual(late, .untrusted)
        XCTAssertEqual(aliceClient.state, .ended)
    }

    /// L'autre raccroche : le serveur ferme la salle où nous attendions encore. Le SDK retire notre micro après avoir
    /// effacé notre identité ; c'est la fin de l'appel, pas une vérification échouée.
    @MainActor
    func testTheServerClosingTheRoomIsNotATrustLoss() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, _) = try await join(url, call, as: bruno, trusting: directory)
        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        try await aliceClient.debugPublishSyntheticVideo(frame: try pixelBuffer())
        try await waitUntil("vidéo chiffrée montrée", timeout: 15) {
            brunoClient.remoteVideos.contains { $0.participantID == alice.identity }
        }
        var ends: [Bool] = []
        aliceClient.onRemoteDisconnect = { ends.append($0) }
        await brunoClient.disconnect()
        try await Task.sleep(for: .seconds(1))

        var components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        components.scheme = "http"
        components.path = "/twirp/livekit.RoomService/DeleteRoom"
        var request = URLRequest(url: try XCTUnwrap(components.url))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(try token(identity: "serveur", room: call.roomName, grants: ["roomCreate": true]))", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["room": call.roomName])
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)

        try await waitUntil("appel terminé", timeout: 8) { aliceClient.state == .ended }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(aliceLog.losses, [], "Une salle fermée n'est pas une vérification échouée")
        XCTAssertEqual(ends, [false], "Fin ordinaire, sans perte de réseau")
    }

    /// Seul dans la salle, micro coupé : aucune piste, presque aucun paquet. La liaison est saine et doit le rester.
    @MainActor
    func testAQuietButHealthyCallIsNotTakenForACut() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, _) = try await join(url, call, as: bruno, trusting: directory)
        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        aliceClient.onRejoinNeeded = {}
        var cuts = 0
        let watch = aliceClient.$isReconnecting.sink { if $0 { cuts += 1 } }
        defer { watch.cancel() }
        await brunoClient.disconnect()
        try await Task.sleep(for: .seconds(20))
        XCTAssertEqual(cuts, 0, "Un silence n'est pas une coupure")
        XCTAssertNil(aliceClient.rejoinBudget.lostAt)
        XCTAssertEqual(aliceClient.state, .connected)
        XCTAssertEqual(aliceLog.losses, [])
    }

    /// Tunnel : plus rien n'arrive, et aucune erreur ne le dit. L'app doit s'en rendre compte seule, vite, puis
    /// retrouver l'appel. Le serveur local est figé (`…_LOOPBACK_PID`) : son et signalisation se taisent ensemble.
    @MainActor
    func testASilentCutIsNoticedWithinSeconds() async throws {
        let url = try loopbackURL()
        let environment = ProcessInfo.processInfo.environment
        guard let server = (environment["SQ_LIVEKIT_LOOPBACK_PID"] ?? environment["TEST_RUNNER_SQ_LIVEKIT_LOOPBACK_PID"]).flatMap(Int32.init) else {
            throw XCTSkip("Serveur LiveKit local à figer non fourni (SQ_LIVEKIT_LOOPBACK_PID)")
        }
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, brunoLog) = try await join(url, call, as: bruno, trusting: directory)
        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        try await brunoClient.debugPublishSyntheticVideo(frame: try pixelBuffer())
        try await waitUntil("vidéo chiffrée montrée", timeout: 15) {
            aliceClient.remoteVideos.contains { $0.participantID == bruno.identity }
        }

        // Au réveil du serveur, le SDK refait parfois une connexion complète : chacun rejoint alors, comme dans l'app.
        for (person, client) in [(alice, aliceClient), (bruno, brunoClient)] {
            let fresh = try token(identity: person.identity, room: call.roomName)
            client.onRejoinNeeded = {
                Task { @MainActor in
                    await client.leaveForRejoin()
                    _ = await client.rejoin(url: url, token: fresh, room: call.roomName)
                }
            }
        }
        XCTAssertEqual(kill(server, SIGSTOP), 0)
        defer { kill(server, SIGCONT) }
        let start = ContinuousClock.now
        try await waitUntil("silence remarqué", timeout: 20) { aliceClient.isReconnecting }
        let noticed = start.duration(to: .now)
        print("[QA silence] remarqué après \(noticed)")
        XCTAssertLessThan(noticed, .seconds(8))
        XCTAssertFalse(aliceClient.isE2EEVerified, "Cadenas retiré tant que rien n'arrive")
        XCTAssertNotNil(aliceClient.rejoinBudget.lostAt, "Le chronomètre part à ce moment")

        kill(server, SIGCONT)
        let back = ContinuousClock.now
        try await waitUntil("appel retrouvé", timeout: 20) { !aliceClient.isReconnecting && aliceClient.isE2EEVerified }
        print("[QA silence] retrouvé après \(back.duration(to: .now))")
        XCTAssertEqual(aliceLog.losses + brunoLog.losses, [])
    }

    /// Une reconnexion rapide garde les chiffreurs du SDK : l'appel reste
    /// vérifié et la vidéo du participant prouvé reste montrée.
    @MainActor
    func testQuickReconnectKeepsTheEncryptedCallVerified() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, brunoLog) = try await join(url, call, as: bruno, trusting: directory)
        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        try await brunoClient.debugPublishSyntheticVideo(frame: try pixelBuffer())
        try await waitUntil("vidéo chiffrée montrée", timeout: 15) {
            aliceClient.isE2EEVerified && aliceClient.remoteVideos.contains { $0.participantID == bruno.identity }
        }

        // iOS annonce une coupure d'un instant : rien ne change à l'écran.
        aliceClient.networkChanged(isAvailable: false)
        XCTAssertNotNil(aliceClient.rejoinBudget.lostAt, "Le chronomètre part au premier signe")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(aliceClient.showsVerifiedLock)
        aliceClient.networkChanged(isAvailable: true)
        XCTAssertNil(aliceClient.rejoinBudget.lostAt)
        // Une vraie perte se dit, et tout revient avec le réseau.
        aliceClient.networkChanged(isAvailable: false)
        try await waitUntil("perte annoncée", timeout: 3) { aliceClient.isReconnecting }
        XCTAssertFalse(aliceClient.showsVerifiedLock)
        aliceClient.networkChanged(isAvailable: true)
        XCTAssertTrue(aliceClient.showsVerifiedLock)

        try await aliceClient.debugSimulate(.quickReconnect)
        try await Task.sleep(for: .seconds(3))
        try await waitUntil("appel de nouveau vérifié", timeout: 8) {
            !aliceClient.isReconnecting && aliceClient.isE2EEVerified
                && aliceClient.remoteVideos.contains { $0.participantID == bruno.identity }
        }
        XCTAssertEqual(aliceLog.losses + brunoLog.losses, [], "Aucune coupure")
        XCTAssertEqual(aliceClient.state, .connected)
    }

    /// 29/12, gel du premier appel vidéo sur un vrai iPhone : l'écran d'appel reste au repos pendant que les images
    /// arrivent, puis pendant que l'autre part.
    @MainActor
    func testTheCallScreenStaysCalmDuringAVideoCall() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let session = try JSONDecoder().decode(
            CallSession.self, from: Data(#"{"callId":"\#(call.descriptor.callId)","status":"ACTIVE"}"#.utf8)
        )
        let manager = CallManager(
            callsService: CallReliabilityTests.ReachableCalls(session: session),
            api: APIClient(config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore()), session: .shared)
        )
        manager.debugAdopt(.init(
            id: UUID(), callId: call.descriptor.callId, conversationId: call.descriptor.conversationId, handle: "Bruno",
            hasVideo: true, isOutgoing: true, requiresE2EE: true
        ))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: CallScreen(callManager: manager))
        window.windowLevel = .normal + 1
        window.isHidden = false
        defer { window.isHidden = true }
        let (aliceClient, _) = try await join(url, call, as: alice, trusting: directory, with: manager.liveKit)
        let (brunoClient, _) = try await join(url, call, as: bruno, trusting: directory)
        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        try await brunoClient.debugPublishSyntheticVideo(frame: try pixelBuffer())
        try await aliceClient.debugPublishSyntheticVideo(frame: try pixelBuffer())
        try await waitUntil("images dans les deux sens") {
            aliceClient.remoteVideos.contains { $0.participantID == bruno.identity }
                && brunoClient.remoteVideos.contains { $0.participantID == alice.identity }
        }
        try await Task.sleep(for: .seconds(1))
        var publications = 0
        let watch = aliceClient.objectWillChange.sink { publications += 1 }
        defer { watch.cancel() }
        try await Task.sleep(for: .seconds(5))
        XCTAssertLessThan(publications, 25, "L'écran se redessine sans arrêt")
        print("QA vidéo : \(publications) publications en 5 s")
        XCTAssertEqual(aliceClient.state, .connected)
        XCTAssertTrue(aliceClient.isE2EEVerified)
        let image = XCTAttachment(image: UIGraphicsImageRenderer(size: window.bounds.size).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        })
        image.name = "appel-video"
        image.lifetime = .keepAlways
        add(image)
        await brunoClient.disconnect()
        try await waitUntil("image retirée") { aliceClient.remoteVideos.isEmpty }
        await aliceClient.disconnect()
    }

    /// Une personne en vidéo raccroche : le serveur envoie quelques images de remplissage sur ses
    /// pistes, qui ne se déchiffrent pas. C'est un départ, pas un échec de vérification.
    @MainActor
    func testHangingUpAVideoCallIsNotATrustLoss() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, _) = try await join(url, call, as: bruno, trusting: directory)
        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        try await brunoClient.debugPublishSyntheticVideo(frame: try pixelBuffer())
        try await waitUntil("vidéo chiffrée montrée", timeout: 15) {
            aliceClient.remoteVideos.contains { $0.participantID == bruno.identity }
        }
        await brunoClient.disconnect()
        try await Task.sleep(for: .seconds(7))
        XCTAssertEqual(aliceLog.losses, [], "Un départ n'est pas une vérification échouée")
    }

    /// Une image d'une personne toujours là ne se déchiffre pas : ce n'est pas un départ. Elle disparaît
    /// tout de suite, et l'appel prend fin passé le délai. (Changer une vraie clé ne le montrerait pas :
    /// l'app d'en face raccroche la première, sur le canal de données.)
    @MainActor
    func testUndecryptableVideoFromSomeoneStillThereEndsTheCall() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, _) = try await join(url, call, as: bruno, trusting: directory)
        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        try await brunoClient.debugPublishSyntheticVideo(frame: try pixelBuffer())
        try await waitUntil("vidéo chiffrée montrée", timeout: 15) {
            aliceClient.remoteVideos.contains { $0.participantID == bruno.identity }
        }
        aliceClient.debugFailDecryption(of: bruno.identity)
        XCTAssertTrue(aliceClient.remoteVideos.isEmpty, "L'image n'est plus montrée")
        XCTAssertEqual(aliceLog.losses, [], "Pas encore jugé : il est peut-être en train de partir")
        try await waitUntil("appel coupé", timeout: 9) { !aliceLog.losses.isEmpty }
        XCTAssertEqual(aliceLog.losses, [.verification])
        XCTAssertEqual(aliceClient.state, .ended)
    }

    /// Le réseau d'en face tombe pendant une attente : plus aucun paquet, l'appel continue au-delà du délai.
    /// Les paquets reviennent et rien ne se déchiffre : il prend fin sur le temps qui restait (v0.4.42).
    @MainActor
    func testAnOutageDuringTheWaitDoesNotEndTheCall() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, _) = try await join(url, call, as: bruno, trusting: directory)
        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        try await brunoClient.debugPublishSyntheticVideo(frame: try pixelBuffer())
        try await waitUntil("vidéo chiffrée montrée", timeout: 15) {
            aliceClient.remoteVideos.contains { $0.participantID == bruno.identity }
        }
        brunoClient.debugVideoPaused = true
        try await Task.sleep(for: .seconds(1))
        aliceClient.debugFailDecryption(of: bruno.identity)
        try await Task.sleep(for: .seconds(14))
        XCTAssertEqual(aliceLog.losses, [], "Rien n'arrive : rien à juger")
        XCTAssertEqual(aliceClient.state, .connected)
        XCTAssertTrue(aliceClient.remoteVideos.isEmpty, "Et rien n'est montré")
        brunoClient.debugVideoPaused = false
        try await waitUntil("appel coupé", timeout: 10) { !aliceLog.losses.isEmpty }
        XCTAssertEqual(aliceLog.losses, [.verification])
    }

    /// Couper sa caméra ou son micro, puis les remettre, n'est ni un départ ni un échec : le serveur
    /// peut envoyer des images ou des silences de remplissage à ce moment-là.
    @MainActor
    func testMutingCameraThenMicrophoneKeepsTheCall() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno")
        let directory = [alice, bruno]
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, brunoLog) = try await join(url, call, as: bruno, trusting: directory)
        try await waitUntil("preuves échangées") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        try await brunoClient.debugPublishSyntheticVideo(frame: try pixelBuffer())
        try await waitUntil("vidéo déchiffrée", timeout: 15) { aliceClient.debugVerifiedTracks(of: bruno.identity) == 1 }
        for source in [Track.Source.camera, .microphone] {
            if source == .microphone {
                // Les appels se ferment avant le retour au vrai matériel : l'inverse fait planter WebRTC.
                addTeardownBlock {
                    await brunoClient.disconnect()
                    await aliceClient.disconnect()
                    try? AudioManager.shared.setManualRenderingMode(false)
                }
                do {
                    try await brunoClient.debugPublishSyntheticMicrophone()
                } catch let error as LiveKitError where error.type == .timedOut {
                    // Le serveur a la piste ; le SDK attend une première trame que le moteur audio du
                    // simulateur ne produit pas sur un Mac saturé. La caméra, elle, a été vérifiée.
                    throw XCTSkip("Pas de son du simulateur en 5 s : moitié « micro » à relancer, Mac au calme")
                }
                try await waitUntil("son déchiffré", timeout: 15) { aliceClient.debugVerifiedTracks(of: bruno.identity) == 2 }
            }
            await brunoClient.debugSetLocalTrack(source, enabled: false)
            try await Task.sleep(for: .seconds(7))
            XCTAssertEqual(aliceLog.losses + brunoLog.losses, [], "\(source) coupé")
            XCTAssertTrue(aliceClient.isE2EEVerified, "\(source) coupé : toujours vérifié")
            await brunoClient.debugSetLocalTrack(source, enabled: true)
            let expected = source == .camera ? 1 : 2
            try await waitUntil("\(source) remis et déchiffré", timeout: 8) {
                aliceClient.debugVerifiedTracks(of: bruno.identity) == expected
            }
            try await Task.sleep(for: .seconds(11))
            XCTAssertEqual(aliceLog.losses + brunoLog.losses, [], "\(source) remis")
            XCTAssertTrue(aliceClient.isE2EEVerified, "\(source) remis : toujours vérifié")
        }
    }

    /// À trois, le départ d'une personne en vidéo laisse les deux autres en appel, toujours vérifiés.
    @MainActor
    func testSomeoneLeavingAGroupVideoCallKeepsTheOthers() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno"), chloe = device("chloe")
        let directory = [alice, bruno, chloe]
        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, _) = try await join(url, call, as: bruno, trusting: directory)
        let (chloeClient, chloeLog) = try await join(url, call, as: chloe, trusting: directory)
        try await waitUntil("trois preuves échangées", timeout: 15) {
            aliceClient.isE2EEVerified && brunoClient.isE2EEVerified && chloeClient.isE2EEVerified
        }
        try await brunoClient.debugPublishSyntheticVideo(frame: try pixelBuffer())
        try await waitUntil("vidéo chiffrée montrée aux deux autres", timeout: 15) {
            [aliceClient, chloeClient].allSatisfy { $0.remoteVideos.contains { $0.participantID == bruno.identity } }
        }
        await brunoClient.disconnect()
        try await Task.sleep(for: .seconds(7))
        XCTAssertEqual(aliceLog.losses + chloeLog.losses, [], "Le départ de Bruno ne coupe pas les autres")
        XCTAssertEqual([aliceClient.state, chloeClient.state], [.connected, .connected])
        XCTAssertTrue(aliceClient.isE2EEVerified && chloeClient.isE2EEVerified, "Toujours vérifiés à deux")
    }

    /// Un arrivant tardif dans un appel à deux déjà prouvé : les trois se
    /// prouvent, grâce aux rediffusions, sans couper l'appel.
    @MainActor
    func testLateJoinerIsProvenByEveryone() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice"), bruno = device("bruno"), carla = device("carla")
        let directory = [alice, bruno, carla]

        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (brunoClient, brunoLog) = try await join(url, call, as: bruno, trusting: directory)
        try await waitUntil("appel à deux prouvé") { aliceClient.isE2EEVerified && brunoClient.isE2EEVerified }
        try await Task.sleep(for: .seconds(3))

        let (carlaClient, carlaLog) = try await join(url, call, as: carla, trusting: directory)
        try await waitUntil("appel à trois prouvé", timeout: 15) {
            aliceClient.isE2EEVerified && brunoClient.isE2EEVerified && carlaClient.isE2EEVerified
        }
        XCTAssertEqual(aliceLog.losses + brunoLog.losses + carlaLog.losses, [], "Aucune coupure")
    }

    /// Deux appareils du même compte dans le même appel : l'identité porte
    /// l'appareil, aucun n'éjecte l'autre (spec v0.4.3).
    @MainActor
    func testTwoDevicesOfTheSameAccountShareTheCall() async throws {
        let url = try loopbackURL()
        let call = try makeCall()
        let alice = device("alice")
        let brunoPhone = Device(userId: "user_bruno_01J7ABCD", deviceId: "device_bruno_ios_01J7ABCD", key: P256.Signing.PrivateKey())
        let brunoTablet = Device(userId: "user_bruno_01J7ABCD", deviceId: "device_bruno_ipad_01J7ABCD", key: P256.Signing.PrivateKey())
        let directory = [alice, brunoPhone, brunoTablet]

        let (aliceClient, aliceLog) = try await join(url, call, as: alice, trusting: directory)
        let (phoneClient, _) = try await join(url, call, as: brunoPhone, trusting: directory)
        let (tabletClient, _) = try await join(url, call, as: brunoTablet, trusting: directory)
        try await waitUntil("trois appareils prouvés", timeout: 15) {
            aliceClient.isE2EEVerified && phoneClient.isE2EEVerified && tabletClient.isE2EEVerified
        }
        XCTAssertEqual(aliceLog.losses, [])
        XCTAssertEqual(phoneClient.state, .connected, "Le téléphone n'a pas été éjecté par la tablette")
    }

    /// Diagnostic du banc : deux `Room` LiveKit nues, sans le client de l'app,
    /// avec puis sans chiffrement du canal de données.
    @MainActor
    func testRawRoomsExchangeData() async throws {
        let url = try loopbackURL()
        for encrypted in [false, true] {
            let roomName = "sq-raw-\(encrypted ? "e2ee" : "plain")-\(UUID().uuidString.prefix(6))"
            let received = RawDataRecorder()
            func options() -> RoomOptions {
                guard encrypted else { return RoomOptions() }
                let provider = BaseKeyProvider(options: E2EEV2LiveKitSession.keyProviderOptions)
                provider.setKey(key: "cle-de-banc-partagee-0123456789abcdef0123456789", index: 0)
                return RoomOptions(encryptionOptions: EncryptionOptions(keyProvider: provider, encryptionType: .gcm))
            }
            let sender = Room(roomOptions: options())
            let receiver = Room(delegate: received, roomOptions: options())
            addTeardownBlock { await sender.disconnect(); await receiver.disconnect() }
            try await receiver.connect(url: url.absoluteString, token: try token(identity: "raw_receiver", room: roomName))
            try await sender.connect(url: url.absoluteString, token: try token(identity: "raw_sender", room: roomName))
            for attempt in 1...20 {
                try await sender.localParticipant.publish(
                    data: Data("essai \(attempt)".utf8),
                    options: DataPublishOptions(topic: "sq.test.raw", reliable: true)
                )
                if received.count > 0 { break }
                try await Task.sleep(for: .milliseconds(500))
            }
            print("BANC-BRUT encrypted=\(encrypted) reçus=\(received.count) type=\(received.lastType.map { "\($0.rawValue)" } ?? "-") émetteur=\(received.lastSender ?? "-")")
            XCTAssertGreaterThan(received.count, 0, "Données reçues (chiffrement : \(encrypted))")
        }
    }

    // MARK: - Outils

    private struct Call {
        let roomName: String
        let epochKey: Data
        let descriptor: E2EEV2CallDescriptor
    }

    private func loopbackURL() throws -> URL {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["SQ_LIVEKIT_LOOPBACK_URL"] ?? environment["TEST_RUNNER_SQ_LIVEKIT_LOOPBACK_URL"] else {
            throw XCTSkip("Banc LiveKit local non demandé (SQ_LIVEKIT_LOOPBACK_URL)")
        }
        guard let url = URL(string: raw), ["127.0.0.1", "localhost", "::1"].contains(url.host ?? "") else {
            throw XCTSkip("Le banc n'accepte que la boucle locale")
        }
        if environment["SQ_LIVEKIT_LOOPBACK_DEBUG"] == "1" || environment["TEST_RUNNER_SQ_LIVEKIT_LOOPBACK_DEBUG"] == "1" {
            LiveKitSDK.setLogger(PrintLogger(minLevel: .debug, colors: false))
        }
        return url
    }

    private func makeCall() throws -> Call {
        var epochKey = Data(count: 32)
        _ = epochKey.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        let descriptor = E2EEV2CallDescriptor(
            conversationId: "conversation_loopback_01J7ABCD",
            callId: try E2EEV2CallDescriptorFactory.newCallId(),
            callerDeviceId: "device_alice_ios_01J7ABCD",
            epochId: "epoch_loopback_01J7ABCD",
            epochNumber: 1,
            keyCommitmentB64: try E2EEV2EpochCrypto.keyCommitment(epochKey),
            callNonceB64: try E2EEV2CallDescriptorFactory.newCallNonceB64(),
            createdAtMs: Int64(Date().timeIntervalSince1970 * 1_000)
        )
        return Call(roomName: "sq-loopback-\(UUID().uuidString.prefix(8))", epochKey: epochKey, descriptor: descriptor)
    }

    private func device(_ name: String) -> Device {
        Device(userId: "user_\(name)_01J7ABCD", deviceId: "device_\(name)_ios_01J7ABCD", key: P256.Signing.PrivateKey())
    }

    /// `device` nil : même clé de trame, sans preuve de jonction.
    @MainActor
    private func join(
        _ url: URL,
        _ call: Call,
        as device: Device?,
        identity explicitIdentity: String? = nil,
        trusting directory: [Device],
        withRealMicrophone: Bool = false,
        with client: LiveKitClient = LiveKitClient()
    ) async throws -> (LiveKitClient, Recorder) {
        let identity = explicitIdentity ?? device?.identity ?? "lk_\(UUID().uuidString.prefix(8))"
        let known = Dictionary(uniqueKeysWithValues: directory.map {
            ("\($0.userId)/\($0.deviceId)", $0.key.publicKey.x963Representation)
        })
        let join = device.map { device in
            let raw = device.key.rawRepresentation
            return E2EEV2CallJoinConfiguration(
                context: .init(
                    conversationId: call.descriptor.conversationId,
                    callId: call.descriptor.callId,
                    callNonceB64: call.descriptor.callNonceB64
                ),
                userId: device.userId,
                deviceId: device.deviceId,
                sign: { try E2EEV2LowS.sign($0, with: P256.Signing.PrivateKey(rawRepresentation: raw)) },
                deviceSigningKey: { user, deviceId in
                    known["\(user)/\(deviceId)"].flatMap { try? P256.Signing.PublicKey(x963Representation: $0) }
                }
            )
        }
        let session = try E2EEV2LiveKitSession.make(epochKey: call.epochKey, descriptor: call.descriptor, join: join)
        let log = Recorder()
        client.onE2EETrustLost = { log.losses.append($0) }
        client.onDataReceived = { sender, payload, topic in log.data.append((sender, payload, topic)) }
        addTeardownBlock { await client.disconnect() }
        if withRealMicrophone {
            client.prepareCallKitAudioSession()
            try AVAudioSession.sharedInstance().setActive(true)
            client.audioSessionDidActivate(.sharedInstance())
        }
        await client.connect(
            url: url, token: try token(identity: identity, room: call.roomName), room: call.roomName,
            video: false, managesAudioSession: false, e2eeSession: session, mediaSetupMode: withRealMicrophone ? .standard : .localQADataOnly
        )
        XCTAssertEqual(client.state, .connected, "Connexion de \(identity)")
        return (client, log)
    }

    private func pixelBuffer() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, attributes, &buffer)
        return try XCTUnwrap(buffer)
    }

    /// Jeton du mode développement de livekit-server (HS256, `devkey`/`secret`).
    private func token(identity: String, room: String, grants: [String: Bool] = [:]) throws -> String {
        let now = Int(Date().timeIntervalSince1970)
        let header = try JSONSerialization.data(withJSONObject: ["alg": "HS256", "typ": "JWT"], options: [.sortedKeys])
        let claims = try JSONSerialization.data(withJSONObject: [
            "iss": "devkey", "sub": identity, "name": identity, "nbf": now - 10, "exp": now + 600,
            "video": (["room": room, "roomJoin": true, "canPublish": true, "canSubscribe": true, "canPublishData": true] as [String: Any])
                .merging(grants) { $1 },
        ] as [String: Any], options: [.sortedKeys])
        let signingInput = "\(base64URL(header)).\(base64URL(claims))"
        let signature = HMAC<SHA256>.authenticationCode(
            for: Data(signingInput.utf8), using: SymmetricKey(data: Data("secret".utf8))
        )
        return "\(signingInput).\(base64URL(Data(signature)))"
    }

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    @MainActor
    private func waitUntil(_ label: String, timeout: TimeInterval = 12, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Délai dépassé : \(label)")
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
#endif
