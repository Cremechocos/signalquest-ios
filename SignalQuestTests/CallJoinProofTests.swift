import CryptoKit
import XCTest
@testable import SignalQuest
#if canImport(LiveKit)
import LiveKit
#endif

/// IOS-CALL-3 (plan 3, jalon A) : preuve de jonction d'un appel chiffré
/// (spec §10.4, vecteur `call-join-proof-v1`).
final class CallJoinProofTests: XCTestCase {
    // Champs de la preuve du vecteur.
    private let conversationId = "conversation_01J7ABCD23456789"
    private let callId = "call_01J7ABCD23456789XY"
    private let callNonceB64 = "kJGSk5SVlpeYmZqbnJ2en6ChoqOkpaanqKmqq6ytrq8="
    private let identity = "user_bruno_01J7ABCD23456789.device_bruno_android_01J7ABCD"
    private let userId = "user_bruno_01J7ABCD23456789"
    private let deviceId = "device_bruno_android_01J7ABCD"

    func testVectorProofBindsTheSenderToItsCertifiedDevice() throws {
        let vector = try loadVector()
        let verifier = makeVerifier(keys: [owner(deviceId): vector.publicKey])
        XCTAssertNil(verifier.provenUserId(identity), "Aucun utilisateur avant la preuve")

        XCTAssertEqual(verifier.receive(vector.message, from: identity), .proven)
        XCTAssertTrue(verifier.isProven(identity))
        XCTAssertEqual(verifier.provenUserId(identity), userId, "L'utilisateur vient de la preuve signée")
        XCTAssertEqual(verifier.receive(vector.message, from: identity), .confirmed, "Une preuve renvoyée ne change rien")
    }

    /// Émetteur non résolu par le SDK (paquet chiffré d'un autre SDK, D.11) :
    /// la preuve n'est attribuée à l'identité qu'elle nomme que si ce
    /// participant est dans la salle, puis vérifiée en entier.
    func testUnresolvedSenderIsTheNamedIdentityOnlyWhenPresent() throws {
        let vector = try loadVector()
        let verifier = makeVerifier(keys: [owner(deviceId): vector.publicKey])
        XCTAssertNil(verifier.receiveUnattributed(vector.message), "Participant absent : rien n'est conclu")
        verifier.expect("user_mallory_01J7ABCD23456.device_mallory_01J7ABCD", at: Date())
        XCTAssertNil(verifier.receiveUnattributed(vector.message), "Un autre participant ne suffit pas")

        // Présent sans délai (déjà là à notre arrivée) : l'attribution vaut déjà.
        verifier.announce(identity)
        XCTAssertTrue(verifier.overdue(at: Date().addingTimeInterval(60)).allSatisfy { $0 != identity }, "Annoncer ne lance pas le délai")
        let first = try XCTUnwrap(verifier.receiveUnattributed(vector.message))
        XCTAssertEqual(first.identity, identity)
        XCTAssertEqual(first.outcome, .proven)
        XCTAssertEqual(verifier.receiveUnattributed(vector.message)?.outcome, .confirmed)
        XCTAssertNil(verifier.receiveUnattributed(Data("{}".utf8)))

        verifier.remove(identity)
        XCTAssertNil(verifier.receiveUnattributed(vector.message), "Parti de la salle")
    }

    /// v0.4.25 : une preuve d'avant un départ, rejouée, ne prouve pas un
    /// retour ; l'heure de jonction reste plausible face au descripteur et à
    /// l'horloge locale.
    func testReplayAfterDepartureAndImplausibleJoinTimesAreRefused() throws {
        let vector = try loadVector()
        let keys = [owner(deviceId): vector.publicKey]
        let joinedAt = try XCTUnwrap(E2EEV2CallJoinProof.parse(E2EEV2CallJoinProof.readMessage(vector.message).canonical)).joinedAtMs
        let verifier = makeVerifier(keys: keys)
        verifier.expect(identity, at: Date())
        XCTAssertEqual(verifier.receive(vector.message, from: identity), .proven)
        verifier.remove(identity)
        verifier.expect(identity, at: Date())
        XCTAssertEqual(verifier.receive(vector.message, from: identity), .stale, "Même preuve après un départ : ignorée, le délai court")

        let skew = E2EEV2CallJoinVerifier.joinClockSkewMs
        let beforeDescriptor = makeVerifier(
            context: .init(conversationId: conversationId, callId: callId, callNonceB64: callNonceB64, createdAtMs: joinedAt + skew + 1),
            keys: keys
        )
        XCTAssertEqual(beforeDescriptor.receive(vector.message, from: identity), .rejected, "Jonction avant le descripteur")
        let future = makeVerifier(keys: keys, nowMs: joinedAt - skew - 1)
        XCTAssertEqual(future.receive(vector.message, from: identity), .rejected, "Jonction dans le futur")
        let plausible = makeVerifier(
            context: .init(conversationId: conversationId, callId: callId, callNonceB64: callNonceB64, createdAtMs: joinedAt - 5_000),
            keys: keys, nowMs: joinedAt + 1_000
        )
        XCTAssertEqual(plausible.receive(vector.message, from: identity), .proven)
    }

    func testUnresolvedProofOfAnotherCallOrDeviceEndsTheCall() throws {
        let vector = try loadVector()
        let otherNonce = Data(repeating: 7, count: 32).base64EncodedString()
        let otherCall = makeVerifier(
            context: .init(conversationId: conversationId, callId: callId, callNonceB64: otherNonce),
            keys: [owner(deviceId): vector.publicKey]
        )
        otherCall.announce(identity)
        XCTAssertEqual(otherCall.receiveUnattributed(vector.message)?.outcome, .rejected)
        let uncertified = makeVerifier(keys: [:])
        uncertified.announce(identity)
        XCTAssertEqual(uncertified.receiveUnattributed(vector.message)?.outcome, .rejected)
    }

#if canImport(LiveKit)
    /// Seule une preuve chiffrée sans émetteur résolu passe par l'attribution ;
    /// un émetteur résolu prime toujours.
    func testOnlyAnEncryptedProofWithoutResolvedSenderIsAttributedByItsContent() {
        let topic = E2EEV2CallJoinProof.topic
        XCTAssertTrue(E2EEV2CallDataPolicy.attributesByProof(resolvedSender: nil, topic: topic, encryptionType: .gcm))
        XCTAssertFalse(E2EEV2CallDataPolicy.attributesByProof(resolvedSender: identity, topic: topic, encryptionType: .gcm))
        XCTAssertFalse(E2EEV2CallDataPolicy.attributesByProof(resolvedSender: nil, topic: "sq.qa.cross", encryptionType: .gcm))
        XCTAssertFalse(E2EEV2CallDataPolicy.attributesByProof(resolvedSender: nil, topic: topic, encryptionType: .none))
        XCTAssertEqual(
            E2EEV2CallDataPolicy.verdict(requiresE2EE: true, senderIdentity: nil, encryptionType: .gcm), .ignore,
            "Un autre sujet sans émetteur reste écarté"
        )
        XCTAssertEqual(
            E2EEV2CallDataPolicy.verdict(requiresE2EE: true, senderIdentity: nil, encryptionType: .none), .endCall,
            "Un paquet en clair met fin à l'appel, sans repli"
        )
    }
#endif

    func testVectorNegativeCasesEndTheCall() throws {
        let vector = try loadVector()
        XCTAssertFalse(vector.negatives.isEmpty)
        for (name, message) in vector.negatives {
            let verifier = makeVerifier(keys: [owner(deviceId): vector.publicKey])
            XCTAssertEqual(verifier.receive(message, from: identity), .rejected, name)
            XCTAssertFalse(verifier.isProven(identity), name)
        }
    }

    func testProofMustMatchTheCallTheSenderAndACertifiedDevice() throws {
        let vector = try loadVector()
        let keys = [owner(deviceId): vector.publicKey]
        XCTAssertEqual(
            makeVerifier(keys: keys).receive(vector.message, from: "lk_user_mallory_01J7ABCD2345"),
            .rejected, "L'identité signée doit être celle de l'émetteur du paquet"
        )
        let otherNonce = Data(repeating: 7, count: 32).base64EncodedString()
        for context in [
            E2EEV2CallJoinContext(conversationId: conversationId, callId: callId, callNonceB64: otherNonce),
            E2EEV2CallJoinContext(conversationId: conversationId, callId: "call_01J7ABCD2345678999", callNonceB64: callNonceB64),
            E2EEV2CallJoinContext(conversationId: "conversation_01J7ABCD99999999", callId: callId, callNonceB64: callNonceB64),
        ] {
            XCTAssertEqual(
                makeVerifier(context: context, keys: keys).receive(vector.message, from: identity),
                .rejected, "Une preuve d'un autre appel"
            )
        }
        XCTAssertEqual(
            makeVerifier(keys: [:]).receive(vector.message, from: identity),
            .rejected, "Un appareil que la pile v2 ne certifie pas"
        )
        XCTAssertEqual(
            makeVerifier(localDeviceId: deviceId, keys: keys).receive(vector.message, from: identity),
            .rejected, "L'appareil local ne rejoint qu'une fois"
        )
    }

    func testIdentityCarriesItsDevice() throws {
        let vector = try loadVector()
        let tabletKey = P256.Signing.PrivateKey()
        let tabletId = "device_bruno_tablet_01J7ABCD"
        // Preuve bien signée par la tablette, sous l'identité du téléphone.
        let borrowed = E2EEV2CallJoinProof(
            conversationId: conversationId, callId: callId, callNonceB64: callNonceB64,
            livekitIdentity: identity, userId: userId, deviceId: tabletId, joinedAtMs: 1_790_000_003_000
        )
        let message = E2EEV2CallJoinProof.message(try E2EEV2SignedString.sign(borrowed.canonical, with: tabletKey))

        let verifier = makeVerifier(keys: [owner(deviceId): vector.publicKey, owner(tabletId): tabletKey.publicKey])
        XCTAssertEqual(verifier.receive(vector.message, from: identity), .proven)
        XCTAssertEqual(verifier.receive(message, from: identity), .rejected, "L'identité nomme un autre appareil")

        let tablet = makeVerifier(localUserId: userId, localDeviceId: tabletId, signingKey: tabletKey, keys: [:])
        XCTAssertThrowsError(
            try tablet.localProof(livekitIdentity: identity, joinedAtMs: 1_790_000_003_000),
            "Un jeton émis sous une autre identité que <userId>.<deviceId> : aucune preuve ne part"
        )
    }

    func testLocalProofIsAcceptedByTheOtherParticipants() throws {
        let aliceKey = P256.Signing.PrivateKey()
        let aliceUser = "user_alice_01J7ABCD23456789"
        let aliceDevice = "device_alice_ios_01J7ABCD2345"
        let alice = makeVerifier(localUserId: aliceUser, localDeviceId: aliceDevice, signingKey: aliceKey, keys: [:])
        let aliceIdentity = E2EEV2CallJoinProof.livekitIdentity(userId: aliceUser, deviceId: aliceDevice)
        let message = try alice.localProof(livekitIdentity: aliceIdentity, joinedAtMs: 1_790_000_001_000)

        let signed = try E2EEV2CallJoinProof.readMessage(message)
        XCTAssertEqual(E2EEV2CallJoinProof.message(signed), message, "JSON canonique, deux clés")
        let bruno = makeVerifier(localDeviceId: deviceId, keys: ["\(aliceUser)/\(aliceDevice)": aliceKey.publicKey])
        XCTAssertEqual(bruno.receive(message, from: aliceIdentity), .proven)

        for wrong in ["", aliceUser, "lk_user_alice_01J7ABCD23456789"] {
            XCTAssertThrowsError(
                try alice.localProof(livekitIdentity: wrong, joinedAtMs: 1_790_000_001_000),
                "Jamais de preuve que les autres refuseraient : « \(wrong) »"
            )
        }
    }

    func testMissingProofThirtySecondsAfterAnArrivalEndsTheCall() throws {
        let vector = try loadVector()
        let verifier = makeVerifier(keys: [owner(deviceId): vector.publicKey])
        let arrival = Date(timeIntervalSince1970: 1_790_000_000)

        verifier.expect(identity, at: arrival)
        verifier.expect(identity, at: arrival.addingTimeInterval(5))
        XCTAssertEqual(verifier.overdue(at: arrival.addingTimeInterval(29.9)), [])
        XCTAssertEqual(verifier.overdue(at: arrival.addingTimeInterval(30)), [identity], "Une seconde annonce ne relance rien")
        XCTAssertTrue(verifier.awaitsProof)

        XCTAssertEqual(verifier.receive(vector.message, from: identity), .proven)
        XCTAssertEqual(verifier.overdue(at: arrival.addingTimeInterval(60)), [])
        XCTAssertFalse(verifier.awaitsProof)

        verifier.expect("lk_user_carla_01J7ABCD23456789", at: arrival)
        verifier.remove("lk_user_carla_01J7ABCD23456789")
        XCTAssertEqual(verifier.overdue(at: arrival.addingTimeInterval(60)), [], "Parti avant son délai")
    }

    /// §10.6, « Personne sans preuve » : un retour donne un nouveau délai, sous un plafond commun.
    func testComingBackRestartsTheDeadlineUnderACeiling() throws {
        let vector = try loadVector()
        let verifier = makeVerifier(keys: [owner(deviceId): vector.publicKey])
        let arrival = Date(timeIntervalSince1970: 1_790_000_000)
        let carla = "user_carla_01J7ABCD.device_carla_ios_01J7ABCD"

        verifier.expect(carla, at: arrival)
        verifier.remove(carla)
        XCTAssertEqual(verifier.awaitedUserId(carla), "user_carla_01J7ABCD", "Attendue même sans preuve")
        XCTAssertEqual(verifier.patience(for: "user_carla_01J7ABCD", at: arrival.addingTimeInterval(21)), 24)
        verifier.expect(carla, at: arrival.addingTimeInterval(24))
        XCTAssertEqual(verifier.overdue(at: arrival.addingTimeInterval(44.9)), [], "Appelant coupé 25 secondes : il a le temps de prouver")
        XCTAssertEqual(verifier.overdue(at: arrival.addingTimeInterval(45)), [carla], "Le plafond passe avant les 30 secondes")
        // Absente au plafond, elle n'est plus attendue ; son retour, plus tard, est une nouvelle arrivée.
        verifier.remove(carla)
        verifier.expect(carla, at: arrival.addingTimeInterval(100))
        XCTAssertEqual(verifier.overdue(at: arrival.addingTimeInterval(129)), [])
        XCTAssertEqual(verifier.overdue(at: arrival.addingTimeInterval(130)), [carla])
        verifier.reset()
        verifier.expect(carla, at: arrival.addingTimeInterval(20))
        XCTAssertEqual(verifier.overdue(at: arrival.addingTimeInterval(25)), [], "Un nouvel appel repart de zéro")
    }

    // MARK: Reprise après une coupure (§10.6, CALL-REJOIN-1)

    private let aliceUser = "user_alice_01J7ABCD23456789"
    private let aliceDevice = "device_alice_ios_01J7ABCD2345"
    private var aliceIdentity: String { E2EEV2CallJoinProof.livekitIdentity(userId: aliceUser, deviceId: aliceDevice) }

    /// Alice signe ses preuves, Bruno les vérifie.
    private func pair() -> (alice: E2EEV2CallJoinVerifier, bruno: E2EEV2CallJoinVerifier) {
        let key = P256.Signing.PrivateKey()
        return (makeVerifier(localUserId: aliceUser, localDeviceId: aliceDevice, signingKey: key, keys: [:]),
                makeVerifier(localDeviceId: deviceId, keys: ["\(aliceUser)/\(aliceDevice)": key.publicKey]))
    }

    /// Un retour rapide change le `sid` sans départ ni arrivée annoncés : rien d'elle ne vaut avant sa nouvelle preuve.
    func testANewConnectionUnprovesWithoutAnyDepartureEvent() throws {
        let (alice, bruno) = pair()
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let first = try alice.localProof(livekitIdentity: aliceIdentity, joinedAtMs: 1_790_000_001_000)
        XCTAssertEqual(bruno.connection(aliceIdentity, sid: "PA_1", at: start), .first)
        XCTAssertEqual(bruno.receive(first, from: aliceIdentity), .proven)
        XCTAssertEqual(bruno.connection(aliceIdentity, sid: "PA_1", at: start), .unchanged)
        XCTAssertTrue(bruno.isProven(aliceIdentity))

        let back = start.addingTimeInterval(100)
        XCTAssertEqual(bruno.connection(aliceIdentity, sid: "PA_2", at: back), .returned)
        XCTAssertFalse(bruno.isProven(aliceIdentity))
        XCTAssertEqual(bruno.receive(first, from: aliceIdentity), .stale, "Preuve d'avant la coupure : ignorée")
        XCTAssertFalse(bruno.isProven(aliceIdentity))
        XCTAssertEqual(bruno.overdue(at: back.addingTimeInterval(29.9)), [], "Un délai neuf")
        XCTAssertEqual(bruno.overdue(at: back.addingTimeInterval(30)), [aliceIdentity], "Sans preuve neuve, l'appel prend fin")
        XCTAssertEqual(bruno.connection(aliceIdentity, sid: "PA_3", at: back.addingTimeInterval(28)), .returned)
        XCTAssertEqual(bruno.overdue(at: back.addingTimeInterval(44.9)), [])
        XCTAssertEqual(bruno.overdue(at: back.addingTimeInterval(45)), [aliceIdentity], "Plafond depuis le premier retour sans preuve")

        let fresh = try alice.localProof(livekitIdentity: aliceIdentity, joinedAtMs: 1_790_000_001_001)
        XCTAssertEqual(bruno.receive(fresh, from: aliceIdentity), .proven)
        XCTAssertEqual(bruno.overdue(at: back.addingTimeInterval(60)), [])
    }

    /// Celui qui revient : les autres n'ont pas bougé et renvoient leur preuve d'origine, qui vaut encore.
    /// Seule une heure strictement plus ancienne est ignorée.
    func testTheReturningDeviceAcceptsTheUnchangedProofOfThoseWhoStayed() throws {
        let (alice, bruno) = pair()
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let older = try alice.localProof(livekitIdentity: aliceIdentity, joinedAtMs: 1_790_000_000_999)
        let original = try alice.localProof(livekitIdentity: aliceIdentity, joinedAtMs: 1_790_000_001_000)
        _ = bruno.connection(aliceIdentity, sid: "PA_1", at: now)
        XCTAssertEqual(bruno.receive(original, from: aliceIdentity), .proven)

        bruno.startRejoin()
        XCTAssertFalse(bruno.isProven(aliceIdentity), "Rien de prouvé avant la coupure ne reste")
        XCTAssertEqual(bruno.missingUserIds(), [aliceUser], "Pas encore revue : son réseau a pu couper aussi")
        XCTAssertFalse(bruno.hasSeenSomeone)
        XCTAssertEqual(bruno.overdue(at: now.addingTimeInterval(60)), [], "Salle vide : aucun délai de preuve ne court")
        XCTAssertEqual(bruno.connection(aliceIdentity, sid: "PA_1", at: now), .first, "Notre reprise n'est pas un retour d'Alice")
        XCTAssertEqual(bruno.missingUserIds(), [])
        XCTAssertEqual(bruno.receive(older, from: aliceIdentity), .stale)
        XCTAssertEqual(bruno.receive(original, from: aliceIdentity), .proven)

        XCTAssertEqual(bruno.connection(aliceIdentity, sid: "PA_2", at: now), .returned)
        XCTAssertEqual(bruno.receive(original, from: aliceIdentity), .stale, "Alice est revenue : il lui faut une preuve neuve")
    }

    /// La nouvelle preuve et l'annonce de la nouvelle connexion n'ont pas d'ordre garanti : arrivée en avance,
    /// la preuve n'enregistre rien, et son renvoi prouve encore la personne.
    func testAProofReceivedBeforeTheNewConnectionStillCountsWhenResent() throws {
        for announcesDeparture in [false, true] {
            let (alice, bruno) = pair()
            let first = try alice.localProof(livekitIdentity: aliceIdentity, joinedAtMs: 1_790_000_001_000)
            let fresh = try alice.localProof(livekitIdentity: aliceIdentity, joinedAtMs: 1_790_000_002_000)
            _ = bruno.connection(aliceIdentity, sid: "PA_1", at: Date())
            XCTAssertEqual(bruno.receive(first, from: aliceIdentity), .proven)
            if announcesDeparture { bruno.remove(aliceIdentity) }
            XCTAssertEqual(bruno.receive(fresh, from: aliceIdentity), announcesDeparture ? .stale : .confirmed)
            XCTAssertEqual(bruno.connection(aliceIdentity, sid: "PA_2", at: Date()), .returned)
            XCTAssertEqual(bruno.receive(fresh, from: aliceIdentity), .proven)
        }
    }

    /// Une preuve mal signée coupe toujours l'appel, même pour une personne déjà prouvée.
    func testAnInvalidProofStillEndsTheCallForAProvenParticipant() throws {
        let (alice, bruno) = pair()
        _ = bruno.connection(aliceIdentity, sid: "PA_1", at: Date())
        XCTAssertEqual(bruno.receive(try alice.localProof(livekitIdentity: aliceIdentity, joinedAtMs: 1_790_000_001_000), from: aliceIdentity), .proven)
        let forged = try makeVerifier(localUserId: aliceUser, localDeviceId: aliceDevice, signingKey: P256.Signing.PrivateKey(), keys: [:])
            .localProof(livekitIdentity: aliceIdentity, joinedAtMs: 1_790_000_002_000)
        XCTAssertEqual(bruno.receive(forged, from: aliceIdentity), .rejected)
    }

    /// L'égalité ne vaut que pour la première preuve acceptée : une vieille preuve ignorée ne la consomme pas.
    func testTheSameHourIsAcceptedOnlyOnceAfterOurOwnReturn() throws {
        let (alice, bruno) = pair()
        let older = try alice.localProof(livekitIdentity: aliceIdentity, joinedAtMs: 1_790_000_000_500)
        let original = try alice.localProof(livekitIdentity: aliceIdentity, joinedAtMs: 1_790_000_001_000)
        _ = bruno.connection(aliceIdentity, sid: "PA_1", at: Date())
        XCTAssertEqual(bruno.receive(original, from: aliceIdentity), .proven)
        bruno.startRejoin()
        _ = bruno.connection(aliceIdentity, sid: "PA_1", at: Date())
        XCTAssertEqual(bruno.receive(older, from: aliceIdentity), .stale)
        XCTAssertEqual(bruno.receive(original, from: aliceIdentity), .proven)
        bruno.remove(aliceIdentity)
        bruno.expect(aliceIdentity, at: Date())
        XCTAssertEqual(bruno.receive(original, from: aliceIdentity), .stale)
    }

    func testTheEleventhReturnEndsTheCall() {
        let (_, bruno) = pair()
        XCTAssertEqual(bruno.connection(aliceIdentity, sid: "PA_0", at: Date()), .first)
        for index in 1...10 { XCTAssertEqual(bruno.connection(aliceIdentity, sid: "PA_\(index)", at: Date()), .returned) }
        XCTAssertEqual(bruno.connection(aliceIdentity, sid: "PA_11", at: Date()), .tooManyReturns)
    }

    /// Une personne jamais prouvée qui change de connexion a un nouveau délai, sous le même plafond.
    func testChangingConnectionBeforeAnyProofKeepsTheCeiling() {
        let (_, bruno) = pair()
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        _ = bruno.connection(aliceIdentity, sid: "PA_1", at: start)
        bruno.expect(aliceIdentity, at: start)
        XCTAssertEqual(bruno.connection(aliceIdentity, sid: "PA_2", at: start.addingTimeInterval(20)), .returned)
        XCTAssertEqual(bruno.overdue(at: start.addingTimeInterval(44)), [])
        XCTAssertEqual(bruno.overdue(at: start.addingTimeInterval(45)), [aliceIdentity])
        XCTAssertEqual(bruno.patience(for: "inconnue", at: start), .infinity, "Prouvée ou inconnue : l'attente ordinaire")
    }

    func testANewProofIsAlwaysSignedLaterThanThePreviousOne() {
        XCTAssertEqual(E2EEV2CallJoinVerifier.nextJoinedAtMs(after: 1_000, now: 5_000), 5_000)
        XCTAssertEqual(E2EEV2CallJoinVerifier.nextJoinedAtMs(after: 5_000, now: 5_000), 5_001)
        XCTAssertEqual(E2EEV2CallJoinVerifier.nextJoinedAtMs(after: 5_000, now: 2_000), 5_001, "Horloge reculée")
    }

    func testTheBudgetStopsAtThirtySecondsAndTenRejoinedRooms() {
        let start = ContinuousClock.now
        func at(_ seconds: Double) -> ContinuousClock.Instant { start.advanced(by: .seconds(seconds)) }
        var budget = E2EEV2CallRejoinBudget()
        budget.lost(at: start)
        budget.lost(at: at(5))
        XCTAssertEqual(budget.remaining(at: at(10)), .seconds(20), "Le premier signe de coupure compte seul")
        XCTAssertEqual([10, 11, 13, 17].map { budget.nextPause(at: at($0)) }, [.zero, .seconds(1), .seconds(2), .seconds(4)])
        XCTAssertEqual(budget.attemptLimit(at: at(12)), .seconds(8))
        XCTAssertEqual(budget.attemptLimit(at: at(27)), .seconds(3), "Jamais au-delà des 30 secondes")
        XCTAssertEqual(budget.nextPause(at: at(23)), .seconds(7), "Le réseau peut revenir jusqu'à la trentième seconde")
        budget.networkReturned()
        XCTAssertEqual(budget.nextPause(at: at(23)), .zero, "Le réseau revient : essai immédiat")
        XCTAssertNil(budget.nextPause(at: at(31)), "Réveillée trop tard : fin sans essayer")

        // La reprise n'est finie qu'à la première preuve acceptée : avant elle, l'ancien chronomètre continue.
        budget.joinedAgain()
        budget.restored()
        budget.lost(at: at(25))
        XCTAssertEqual(budget.remaining(at: at(26)), .seconds(4))
        budget.finished()
        budget.lost(at: at(28))
        XCTAssertEqual(budget.remaining(at: at(29)), .seconds(29))

        for _ in 2...10 { budget.joinedAgain(); budget.finished(); budget.lost(at: start) }
        XCTAssertNil(budget.nextPause(at: start), "Onzième reprise")

        var failing = E2EEV2CallRejoinBudget()
        failing.lost(at: start)
        _ = failing.nextPause(at: start)
        failing.enteredInVain()
        XCTAssertEqual(failing.rejoined, 1, "Salle vue par les autres, même sans liaison")
        XCTAssertEqual(failing.nextPause(at: start), .seconds(1), "Les attentes entre essais continuent")
    }

    /// Départs et arrivées répétés sous le même `sid`, sans preuve : chacun compte dans les dix.
    func testComingBackUnderTheSameConnectionCountsAsAReturn() {
        let (_, bruno) = pair()
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        XCTAssertEqual(bruno.connection(aliceIdentity, sid: "PA_1", at: start), .first)
        for index in 1...10 {
            bruno.remove(aliceIdentity)
            bruno.stopAwaiting(aliceUser)
            XCTAssertEqual(bruno.connection(aliceIdentity, sid: "PA_1", at: start.addingTimeInterval(Double(index) * 50)), .returned)
        }
        bruno.remove(aliceIdentity)
        XCTAssertEqual(bruno.connection(aliceIdentity, sid: "PA_1", at: start.addingTimeInterval(600)), .tooManyReturns)
    }

    /// Partie avant d'avoir prouvé : attendue, cadenas ouvert, et cherchée aussi après notre propre reprise.
    func testAnAbsentUnprovenPersonIsAwaited() {
        let (_, bruno) = pair()
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        _ = bruno.connection(aliceIdentity, sid: "PA_1", at: start)
        bruno.expect(aliceIdentity, at: start)
        XCTAssertFalse(bruno.awaitsAbsentUnproven, "Présente : c'est son délai qui court")
        bruno.remove(aliceIdentity)
        XCTAssertTrue(bruno.awaitsAbsentUnproven)
        bruno.startRejoin()
        XCTAssertEqual(bruno.missingUserIds(), [aliceUser])
        XCTAssertEqual(bruno.patience(for: aliceUser, at: start.addingTimeInterval(20)), 25, "Même plafond après notre reprise")
        bruno.stopAwaiting(aliceUser)
        XCTAssertFalse(bruno.awaitsAbsentUnproven)
        XCTAssertEqual(bruno.missingUserIds(), [])
    }

    /// Le serveur tranche entre raccrochage et coupure.
    func testTheServerTellsAHangUpFromALostNetwork() throws {
        func state(_ call: String, _ person: String?) throws -> CallLiveState {
            let people = person.map { #"{"userId":"u1","status":"\#($0)"}"# } ?? ""
            return try JSONDecoder.signalQuest.decode(CallLiveState.self, from: Data(
                #"{"callId":"c1","status":"\#(call)","participants":[\#(people)]}"#.utf8))
        }
        XCTAssertEqual(E2EEV2CallDeparture.verdict(of: "u1", in: try state("ACTIVE", "joined")), .waiting)
        XCTAssertEqual(E2EEV2CallDeparture.verdict(of: "u1", in: try state("ACTIVE", "left")), .left)
        XCTAssertEqual(E2EEV2CallDeparture.verdict(of: "u1", in: try state("ACTIVE", nil)), .left)
        XCTAssertEqual(E2EEV2CallDeparture.verdict(of: "u1", in: try state("ENDED", "joined")), .callEnded)
        XCTAssertTrue(E2EEV2CallDeparture.someoneRings(in: try state("ACTIVE", "ringing")))
        XCTAssertFalse(E2EEV2CallDeparture.someoneRings(in: try state("ACTIVE", "left")))
    }

    func testOnlyTransientRefusalsAllowAnotherAttempt() {
        for (status, code) in [(nil, nil), (429, nil), (500, nil), (503, nil), (409, "E2EE_REQUEST_REPLAYED")] as [(Int?, String?)] {
            XCTAssertTrue(CallE2EEV2Wire.mayRetryRejoin(status: status, code: code), "\(status ?? 0) \(code ?? "")")
        }
        for (status, code) in [(409, "CALL_ENDED"), (409, "CALL_REJOIN_LIMIT"), (409, "E2EE_EPOCH_STALE"), (403, "E2EE_DEVICE_REVOKED"),
                               (403, "FORBIDDEN"), (401, "UNAUTHORIZED"), (400, "INVALID_BODY"), (503, "E2EE_CALLS_CLOSED")] as [(Int?, String?)] {
            XCTAssertFalse(CallE2EEV2Wire.mayRetryRejoin(status: status, code: code), code ?? "")
        }
    }

    #if canImport(LiveKit)
    func testProvenCallShowsOnlyProvenParticipants() {
        let verification = E2EEV2LiveKitVerification(requiresJoinProof: true)
        verification.expectParticipant("local")
        verification.expect(participantID: "local", trackID: "local-audio")
        verification.update("local-audio", state: .ok)
        verification.expectParticipant("remote")
        verification.expect(participantID: "remote", trackID: "remote-audio")
        verification.update("remote-audio", state: .ok)
        XCTAssertFalse(verification.isVerified, "Pistes déchiffrées, mais aucun appareil prouvé")
        XCTAssertFalse(verification.isTrackVerified("remote-audio"), "Rien n'est joué d'un participant non prouvé")

        verification.markJoinProven("remote")
        XCTAssertTrue(verification.isTrackVerified("remote-audio"))
        XCTAssertFalse(verification.isVerified, "Notre propre preuve n'est pas encore partie")
        verification.markJoinProven("local")
        XCTAssertTrue(verification.isVerified)

        verification.markDataVerified("observer")
        XCTAssertFalse(verification.isVerified, "Un paquet quelconque ne prouve rien")
    }

    func testSessionRequiresProofsOnlyWithAJoinConfiguration() throws {
        let epochKey = Data((0..<32).map { UInt8($0) })
        let context = E2EEV2CallFrameKeyContext(
            conversationId: "conv_0123456789abcdef", epochNumber: 1, callId: "call_0123456789abcdef"
        )
        XCTAssertNil(try E2EEV2LiveKitSession.make(epochKey: epochKey, context: context).joinVerifier)
        let join = E2EEV2CallJoinConfiguration(
            context: .init(conversationId: conversationId, callId: callId, callNonceB64: callNonceB64),
            userId: userId,
            deviceId: deviceId,
            sign: { _ in Data() },
            deviceSigningKey: { _, _ in nil }
        )
        XCTAssertNotNil(try E2EEV2LiveKitSession.make(epochKey: epochKey, context: context, join: join).joinVerifier)
    }
    #endif

    // MARK: - Outils

    private struct Vector {
        let publicKey: P256.Signing.PublicKey
        let message: Data
        let negatives: [(String, Data)]
    }

    private func loadVector() throws -> Vector {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("contracts/e2ee-v2/call-join-proof-v1.json")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let publicKey = try P256.Signing.PublicKey(
            x963Representation: try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(json["signingPublicX963B64"] as? String)))
        )
        let message = Data(try XCTUnwrap(json["messageUtf8"] as? String).utf8)
        let negatives = try XCTUnwrap(json["negative"] as? [[String: Any]]).map { negative in
            (negative["case"] as? String ?? "cas négatif", Data(try XCTUnwrap(negative["messageUtf8"] as? String).utf8))
        }
        return Vector(publicKey: publicKey, message: message, negatives: negatives)
    }

    /// Clé de `keys` pour un appareil de Bruno.
    private func owner(_ device: String) -> String {
        "\(userId)/\(device)"
    }

    /// Vérificateur d'un participant ; `keys` associe « utilisateur/appareil »
    /// à la clé de signature que la pile v2 certifie.
    private func makeVerifier(
        context: E2EEV2CallJoinContext? = nil,
        localUserId: String = "user_alice_01J7ABCD23456789",
        localDeviceId: String = "device_alice_ios_01J7ABCD2345",
        signingKey: P256.Signing.PrivateKey? = nil,
        keys: [String: P256.Signing.PublicKey],
        nowMs: Int64? = nil
    ) -> E2EEV2CallJoinVerifier {
        let signingKeyRaw = signingKey?.rawRepresentation
        let publicKeys = keys.mapValues(\.x963Representation)
        return E2EEV2CallJoinVerifier(configuration: .init(
            context: context ?? .init(conversationId: conversationId, callId: callId, callNonceB64: callNonceB64),
            userId: localUserId,
            deviceId: localDeviceId,
            sign: { message in
                guard let signingKeyRaw else { throw E2EEV2CallFormatError.invalidSignature }
                return try E2EEV2LowS.sign(message, with: P256.Signing.PrivateKey(rawRepresentation: signingKeyRaw))
            },
            deviceSigningKey: { user, device in
                guard let raw = publicKeys["\(user)/\(device)"] else { return nil }
                return try? P256.Signing.PublicKey(x963Representation: raw)
            },
            nowMs: { nowMs ?? Int64(Date().timeIntervalSince1970 * 1_000) }
        ))
    }
}
