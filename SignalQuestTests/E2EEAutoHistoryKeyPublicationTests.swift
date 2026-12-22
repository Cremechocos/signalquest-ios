import CryptoKit
import XCTest
@testable import SignalQuest

/// Lot C1 (E2EE-AUTO §5.1) : publication de HK signée ici, comparaison-échange
/// sur la dernière HK du journal, déclaration `present` une seule fois.
final class E2EEAutoHistoryKeyPublicationTests: XCTestCase {
    private static let userId = "user_alice_00000000001"
    private static let salt = Data(repeating: 7, count: 16).base64EncodedString()
    private let signing = P256.Signing.PrivateKey()
    private let ownId = "ios_device_own_000000000"

    private static func newKey() -> String {
        P256.KeyAgreement.PrivateKey().publicKey.x963Representation.base64EncodedString()
    }

    private var ownDevice: E2EEV2DeviceDescriptor {
        E2EEV2DeviceDescriptor(
            deviceId: ownId, platform: "ios", label: nil, publicIdentityKeyB64: Self.newKey(),
            publicSigningKeyB64: signing.publicKey.x963Representation.base64EncodedString(),
            identityKeyAlgorithm: E2EEV2DeviceAlgorithms.identityKeyAlgorithm,
            signingKeyAlgorithm: E2EEV2DeviceAlgorithms.signingKeyAlgorithm, keyVersion: 1
        )
    }

    private func account(
        hk: String? = nil, status: E2EEAutoLog.DeviceStatus = .active, addedAtMs: Int64 = 1,
        last: String = E2EEAutoLog.digest("last")
    ) -> E2EEAutoLog.AccountState {
        let key = Self.newKey()
        var account = E2EEAutoLog.AccountState(userId: Self.userId, accountSaltB64: Self.salt)
        account.devices[ownId] = E2EEAutoLog.DeviceState(
            deviceId: ownId, platform: .ios, identityKeyB64: key, signingKeyB64: ownDevice.publicSigningKeyB64,
            keyVersion: 1, status: status, addedAtMs: addedAtMs, activatedAtMs: status == .pending ? nil : addedAtMs,
            addEntryHash: E2EEAutoLog.digest("add"), identityKeys: [.init(keyVersion: 1, identityKeyB64: key, sinceMs: addedAtMs)],
            revokeReason: nil, revokeSeq: nil, revokedAtMs: nil
        )
        account.historyKeyPubB64 = hk
        account.lastEntryHash = last
        return account
    }

    /// La `HISTORY_KEY` que le serveur écrirait, signée par `key`.
    private func written(hk: String, previous: String?, prev: String, key: P256.Signing.PrivateKey? = nil) throws -> Data {
        let payload = E2EEAutoHistoryKeyContract.payload(
            userId: Self.userId, prevUserEntryHash: prev, signerDeviceId: ownId, previousHkPubB64: previous, hkPubB64: hk
        )
        let signature = try E2EEV2LowS.sign(Data(payload.utf8), with: key ?? signing).base64EncodedString()
        let entry = E2EEAutoLog.Entry(
            seq: 30, userId: Self.userId, prevUserEntryHash: prev, op: .historyKey, deviceId: E2EEAutoLog.none,
            platform: E2EEAutoLog.none, identityKeyB64: E2EEAutoLog.none, signingKeyB64: E2EEAutoLog.none,
            keyVersion: E2EEAutoLog.none, detail: "\(ownId):\(hk):\(signature)", createdAtMs: 9
        ).canonical
        let link = ["SQ-E2EE-AUTO-LOG-LINK", "1", "30", E2EEAutoLog.digest("prev"), "ENTRY", E2EEAutoLog.digest("tag"),
                    E2EEAutoLog.digest(entry), "0"].joined(separator: "\n")
        return try JSONSerialization.data(withJSONObject: ["entry": entry, "link": link, "head": ["text": "t", "signatureB64": "s"]])
    }

    private static func failure(_ status: Int, _ code: String, retryAfter: Int? = nil) -> E2EEV2TransportResult<Data> {
        .failure(.init(
            kind: E2EEV2TransportFailurePolicy.classify(statusCode: status, code: code), statusCode: status, code: code, message: "x",
            retryAfterSeconds: retryAfter
        ))
    }

    private final class Fake: @unchecked Sendable {
        var reads: [E2EEAutoEnrollment.OwnAccount]
        var readCount = 0
        var responses: [(E2EEAutoHistoryKeyPublicationTests.Fake) -> E2EEV2TransportResult<Data>] = []
        var putResult: E2EEV2TransportResult<Data> = .success(value: Data("{}".utf8), statusCode: 200, idempotentReplay: false)
        var held: Set<String> = []
        var pending: String?
        var reported: String?
        var vouched = false
        /// HK de rotation portées par un maillon à preuve.
        var vouchedKeys: Set<String> = []
        /// « C'est moi » rangés (§5.1 r23) et rotations non prouvées dont la grâce est finie.
        var acknowledged: Set<String> = []
        var graceOverKeys: Set<String> = []
        private(set) var vouchedCalls = 0
        private(set) var created: [String] = []
        private(set) var discarded: [String] = []
        private(set) var posts: [[String: Any]] = []
        private(set) var puts: [(path: String, body: [String: Any])] = []
        var nowMs: Int64 = 1_000_000

        init(reads: [E2EEAutoEnrollment.OwnAccount]) { self.reads = reads }

        func dependencies(device: E2EEV2DeviceDescriptor, signing: P256.Signing.PrivateKey) -> E2EEAutoHistoryKeyPublication.Dependencies {
            .init(
                userId: E2EEAutoHistoryKeyPublicationTests.userId,
                device: { device },
                sign: { try E2EEV2LowS.sign($0, with: signing) },
                post: { [self] _, body, _ in
                    posts.append((try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:])
                    return responses.isEmpty ? .failure(.init(kind: .retryable, statusCode: 503, message: "x")) : responses.removeFirst()(self)
                },
                put: { [self] path, body, _ in
                    puts.append((path, (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]))
                    return putResult
                },
                readOwnAccount: { [self] in
                    defer { readCount += 1 }
                    return reads[min(readCount, reads.count - 1)]
                },
                holds: { [self] in held.contains($0) },
                create: { [self] in
                    let key = E2EEAutoHistoryKeyPublicationTests.newKey()
                    created.append(key)
                    held.insert(key)
                    return key
                },
                discard: { [self] in
                    discarded.append($0)
                    held.remove($0)
                },
                pendingKey: { [self] in pending },
                recordPendingKey: { [self] in pending = $0 },
                reportedStatus: { [self] in reported },
                recordReportedStatus: { [self] in reported = $0 },
                nowMs: { [self] in nowMs },
                vouched: { [self] _, record in
                    vouchedCalls += 1
                    return vouched || vouchedKeys.contains(record.hkPubB64)
                },
                acknowledged: { [self] in acknowledged },
                graceOver: { [self] in graceOverKeys.contains($0.hkPubB64) }
            )
        }
    }

    private func publication(_ fake: Fake) -> E2EEAutoHistoryKeyPublication {
        E2EEAutoHistoryKeyPublication(fake.dependencies(device: ownDevice, signing: signing))
    }

    /// Réponse au corps reçu : l'entrée écrite sur la clé et l'état envoyés.
    private func echo(key: P256.Signing.PrivateKey? = nil) -> (Fake) -> E2EEV2TransportResult<Data> {
        { [self] fake in
            let body = fake.posts.last ?? [:]
            let previous = body["previousHkPubB64"] as? String
            let data = try! written(
                hk: body["hkPubB64"] as! String, previous: previous == "-" ? nil : previous,
                prev: body["prevUserEntryHash"] as! String, key: key
            )
            return .success(value: data, statusCode: 201, idempotentReplay: false)
        }
    }

    // MARK: Contrat

    func testBodyHasTheFourFieldsAndADashWithoutPreviousKey() throws {
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: E2EEAutoHistoryKeyContract.body(
            prevUserEntryHash: "h", previousHkPubB64: nil, hkPubB64: "k", signatureB64: "s"
        )) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["prevUserEntryHash", "previousHkPubB64", "hkPubB64", "signatureB64"])
        XCTAssertEqual(body["previousHkPubB64"] as? String, "-")
        XCTAssertEqual(
            E2EEAutoHistoryKeyContract.payload(userId: "u", prevUserEntryHash: "p", signerDeviceId: "d", previousHkPubB64: nil, hkPubB64: "k"),
            "SQ-E2EE-AUTO-HISTORY-KEY\n1\nu\np\nd\n-\nk"
        )
        XCTAssertEqual(E2EEAutoHistoryKeyContract.historyStatusPath(deviceId: ownId), "/api/e2ee/auto/devices/\(ownId)/history-status")
        let status = try XCTUnwrap(JSONSerialization.jsonObject(with: E2EEAutoHistoryKeyContract.statusBody(present: true)) as? [String: String])
        XCTAssertEqual(status, ["historyKey": "present"])
    }

    func testResponseMustBeThisKeySignedHere() throws {
        let hk = Self.newKey(), prev = E2EEAutoLog.digest("last")
        func parse(_ data: Data, hk expected: String? = nil) -> Bool {
            E2EEAutoHistoryKeyContract.parse(
                data, userId: Self.userId, signerDeviceId: ownId, previousHkPubB64: nil, hkPubB64: expected ?? hk,
                signingKeyB64: ownDevice.publicSigningKeyB64
            )
        }
        XCTAssertTrue(parse(try written(hk: hk, previous: nil, prev: prev)))
        XCTAssertTrue(parse(try written(hk: hk, previous: nil, prev: E2EEAutoLog.digest("replay"))), "rejeu : entrée déjà écrite")
        XCTAssertFalse(parse(try written(hk: hk, previous: nil, prev: prev), hk: Self.newKey()), "autre clé publiée")
        XCTAssertFalse(parse(try written(hk: hk, previous: Self.newKey(), prev: prev)), "autre HK précédente")
        XCTAssertFalse(parse(try written(hk: hk, previous: nil, prev: prev, key: P256.Signing.PrivateKey())), "autre signataire")
    }

    // MARK: Publication

    func testFirstDevicePublishesThenReportsPresentOnce() async {
        let fake = Fake(reads: [.verified(account())])
        fake.responses = [echo()]
        let outcome = await publication(fake).run()
        let key = fake.created.first
        XCTAssertEqual(outcome, key.map { .present(hkPubB64: $0) })
        XCTAssertEqual(fake.posts.first?["previousHkPubB64"] as? String, "-")
        XCTAssertEqual(fake.posts.first?["prevUserEntryHash"] as? String, E2EEAutoLog.digest("last"))
        XCTAssertEqual(fake.puts.map(\.path), [E2EEAutoHistoryKeyContract.historyStatusPath(deviceId: ownId)])
        XCTAssertEqual(fake.puts.first?.body["historyKey"] as? String, "present")

        // Une fois au journal, le marqueur tombe et la déclaration n'est pas refaite.
        let again = Fake(reads: [.verified(account(hk: key))])
        again.held = fake.held
        again.pending = fake.pending
        again.reported = fake.reported
        let second = await publication(again).run()
        XCTAssertEqual(second, key.map { .present(hkPubB64: $0) })
        XCTAssertNil(again.pending)
        XCTAssertTrue(again.posts.isEmpty)
        XCTAssertTrue(again.puts.isEmpty, "present déjà déclaré pour cette HK")
    }

    func testDeviceWithoutTheAccountKeyIsMissingAndPublishesNothing() async {
        let hk = Self.newKey()
        let fake = Fake(reads: [.verified(account(hk: hk))])
        let outcome = await publication(fake).run()
        XCTAssertEqual(outcome, .missing(hkPubB64: hk))
        XCTAssertTrue(fake.created.isEmpty)
        XCTAssertTrue(fake.posts.isEmpty)
        XCTAssertTrue(fake.puts.isEmpty, "absent n'est pas déclaré à ce stade")
    }

    func testLostCompareAndSwapDiscardsItsKeyAndRereads() async {
        let winner = Self.newKey()
        let fake = Fake(reads: [.verified(account()), .verified(account(hk: winner))])
        fake.responses = [{ _ in Self.failure(409, "E2EE_HISTORY_KEY_STALE") }]
        let outcome = await publication(fake).run()
        XCTAssertEqual(outcome, .missing(hkPubB64: winner))
        XCTAssertEqual(fake.discarded, fake.created, "la HK perdante quitte le trousseau")
        XCTAssertNil(fake.pending)
        XCTAssertEqual(fake.readCount, 2)
    }

    /// CHG-2 : une HK déjà au journal vérifié ne quitte jamais le trousseau (la suppression y est synchronisée).
    func testPendingKeyAlreadyInTheJournalIsNotDiscardedWhenAnotherKeyTakesOver() async {
        let published = Self.newKey(), current = Self.newKey()
        func record(_ hk: String, _ seq: Int64) -> E2EEAutoLog.HistoryKeyRecord {
            .init(seq: seq, entryHash: E2EEAutoLog.digest("e\(seq)"), hkPubB64: hk, previousHkPubB64: nil, signerDeviceId: ownId,
                  signerAddedAtMs: 1, createdAtMs: 1, afterRevokeSeq: nil)
        }
        var state = account(hk: current)
        state.historyKeys = [record(published, 10), record(current, 20)]
        let fake = Fake(reads: [.verified(state)])
        fake.pending = published
        fake.held = [published]
        _ = await publication(fake).run()
        XCTAssertTrue(fake.discarded.isEmpty, "la HK publiée reste au trousseau")
        XCTAssertNil(fake.pending)

        // Une clé tirée mais jamais publiée, elle, quitte toujours le trousseau.
        let orphan = Self.newKey()
        let other = Fake(reads: [.verified(account(hk: current))])
        other.pending = orphan
        other.held = [orphan]
        _ = await publication(other).run()
        XCTAssertEqual(other.discarded, [orphan])
        XCTAssertNil(other.pending)
    }

    func testLostResponseRepublishesTheSamePendingKey() async {
        let fake = Fake(reads: [.verified(account())])
        let first = await publication(fake).run()
        XCTAssertEqual(first, .retryLater(afterSeconds: nil))
        let pending = fake.pending
        XCTAssertNotNil(pending)
        fake.responses = [echo()]
        let second = await publication(fake).run()
        XCTAssertEqual(fake.created.count, 1, "pas de nouvelle HK tant que la première peut être écrite")
        XCTAssertEqual(fake.posts.last?["hkPubB64"] as? String, pending)
        XCTAssertEqual(second, pending.map { .present(hkPubB64: $0) })
    }

    func testReplacingALostKeyWaitsForTheSignerAge() async {
        let lost = Self.newKey()
        let fake = Fake(reads: [.verified(account(hk: lost, addedAtMs: 1_000_000))])
        fake.nowMs = 1_000_000 + E2EEAutoLog.signerMinAgeMs - 1
        let early = await publication(fake).replaceLostKey()
        XCTAssertEqual(early, .tooRecent)
        XCTAssertTrue(fake.posts.isEmpty)

        fake.nowMs = 1_000_000 + E2EEAutoLog.signerMinAgeMs
        fake.responses = [echo()]
        let outcome = await publication(fake).replaceLostKey()
        XCTAssertEqual(fake.posts.first?["previousHkPubB64"] as? String, lost, "comparaison-échange sur la HK perdue")
        XCTAssertEqual(outcome, fake.created.first.map { .present(hkPubB64: $0) })
    }

    /// Rotation après un REVOKE (§5.6) : HK′ par-dessus la HK détenue, seulement si la
    /// rotation est encore due ; sinon la HK courante reste simplement déclarée.
    func testRotationPublishesOverTheHeldKeyOnlyWhileDue() async {
        let current = Self.newKey()
        var due = account(hk: current)
        due.rotationDueRevokeSeq = 40
        let fake = Fake(reads: [.verified(account(hk: current))])
        fake.held = [current]
        fake.nowMs = 1 + E2EEAutoLog.signerMinAgeMs
        let settled = await publication(fake).rotate()
        XCTAssertEqual(settled, .present(hkPubB64: current))
        XCTAssertTrue(fake.posts.isEmpty, "rotation plus due : rien de publié")

        let rotating = Fake(reads: [.verified(due)])
        rotating.held = [current]
        rotating.nowMs = 1 + E2EEAutoLog.signerMinAgeMs
        rotating.responses = [echo()]
        let outcome = await publication(rotating).rotate()
        XCTAssertEqual(rotating.posts.first?["previousHkPubB64"] as? String, current, "comparaison-échange sur la HK détenue")
        XCTAssertEqual(outcome, rotating.created.first.map { .present(hkPubB64: $0) })
    }

    func testPendingDeviceAndRefusalsPublishNothingFurther() async {
        let pendingDevice = Fake(reads: [.verified(account(status: .pending))])
        let notActive = await publication(pendingDevice).run()
        XCTAssertEqual(notActive, .notActive)
        XCTAssertTrue(pendingDevice.posts.isEmpty)

        let limited = Fake(reads: [.verified(account())])
        limited.responses = [{ _ in Self.failure(429, "E2EE_HISTORY_KEY_RATE_LIMITED", retryAfter: 60) }]
        let rateLimited = await publication(limited).run()
        XCTAssertEqual(rateLimited, .retryLater(afterSeconds: 60))
        XCTAssertNotNil(limited.pending, "la HK tirée reste pour le prochain passage")

        let invalid = Fake(reads: [.verified(account())])
        invalid.responses = [{ _ in Self.failure(400, "E2EE_HISTORY_KEY_REQUEST_INVALID") }]
        let refused = await publication(invalid).run()
        XCTAssertEqual(refused, .failed("e2ee-auto-history-key-refused"))
        XCTAssertEqual(invalid.posts.count, 1, "un 400 n'est pas réessayé")

        let forged = Fake(reads: [.verified(account())])
        forged.responses = [echo(key: P256.Signing.PrivateKey())]
        let unsigned = await publication(forged).run()
        XCTAssertEqual(unsigned, .failed("invalid-e2ee-auto-history-key-response"))
        XCTAssertTrue(forged.puts.isEmpty)

        let refusedLog = Fake(reads: [.refused])
        let logRefused = await publication(refusedLog).run()
        XCTAssertEqual(logRefused, .logRefused)
    }

    // MARK: HK inattendue (§5.1)

    /// Entrées `HISTORY_KEY` du journal dans l'ordre : `previous` vaut la HK d'avant,
    /// sauf `previous` donné ; `afterRevokeSeq` non nul = forme d'une rotation.
    private func chain(_ keys: [(hk: String, afterRevokeSeq: Int64?, previous: String?)]) -> E2EEAutoLog.AccountState {
        var state = account(hk: keys.last?.hk)
        for (index, key) in keys.enumerated() {
            state.historyKeys.append(.init(
                seq: Int64(10 * (index + 1)), entryHash: E2EEAutoLog.digest("hk\(index)"), hkPubB64: key.hk,
                previousHkPubB64: key.previous ?? (index > 0 ? keys[index - 1].hk : nil), signerDeviceId: ownId,
                signerAddedAtMs: 1, createdAtMs: Int64(index + 1), afterRevokeSeq: key.afterRevokeSeq
            ))
        }
        return state
    }

    /// La HK `index` devient celle d'un appareil révoqué juste après elle, en `reason` :
    /// `NOT_ME` ou `EMAIL_NOT_ME` l'annulent (§5.6 bis), les autres raisons non.
    private func signedByRevoked(
        _ state: E2EEAutoLog.AccountState, _ index: Int, reason: E2EEAutoLog.RevokeReason = .notMe
    ) -> E2EEAutoLog.AccountState {
        var state = state
        let record = state.historyKeys[index], deviceId = "web_device_intruder_000\(index)", key = Self.newKey()
        state.historyKeys[index] = .init(
            seq: record.seq, entryHash: record.entryHash, hkPubB64: record.hkPubB64, previousHkPubB64: record.previousHkPubB64,
            signerDeviceId: deviceId, signerAddedAtMs: 1, createdAtMs: record.createdAtMs, afterRevokeSeq: record.afterRevokeSeq
        )
        state.devices[deviceId] = E2EEAutoLog.DeviceState(
            deviceId: deviceId, platform: .web, identityKeyB64: key, signingKeyB64: Self.newKey(), keyVersion: 1, status: .revoked,
            addedAtMs: 1, activatedAtMs: 1, addEntryHash: E2EEAutoLog.digest("add-\(deviceId)"),
            identityKeys: [.init(keyVersion: 1, identityKeyB64: key, sinceMs: 1)],
            revokeReason: reason, revokeSeq: record.seq + 1, revokedAtMs: 2
        )
        return state
    }

    /// La dernière HK est annulée : le détenteur de la base publie HK″ par-dessus la HK
    /// littérale (CAS inchangé) ; sans la base, rien ne se publie.
    func testRotationAfterACancelledKeyPublishesFromTheBase() async {
        let base = Self.newKey(), cancelled = Self.newKey()
        var due = signedByRevoked(chain([(base, nil, nil), (cancelled, nil, nil)]), 1)
        due.rotationDueRevokeSeq = 21
        XCTAssertEqual(due.rotationBaseHkPubB64, base)
        let rotating = Fake(reads: [.verified(due)])
        rotating.held = [base]
        rotating.nowMs = 1 + E2EEAutoLog.signerMinAgeMs
        rotating.responses = [echo()]
        let outcome = await publication(rotating).rotate()
        XCTAssertEqual(rotating.posts.first?["previousHkPubB64"] as? String, cancelled, "previousHkPubB64 reste la littérale")
        XCTAssertEqual(outcome, rotating.created.first.map { .present(hkPubB64: $0) })

        let cancelledOnly = Fake(reads: [.verified(due)])
        cancelledOnly.held = [cancelled]
        cancelledOnly.nowMs = 1 + E2EEAutoLog.signerMinAgeMs
        _ = await publication(cancelledOnly).rotate()
        XCTAssertTrue(cancelledOnly.posts.isEmpty, "jamais depuis la HK annulée")
        XCTAssertTrue(cancelledOnly.created.isEmpty)
    }

    /// Une dernière HK annulée ne se demande pas (« C'est moi ») : on attend la rotation depuis la base.
    func testCancelledLastKeyIsNotRequested() async {
        let base = Self.newKey(), cancelled = Self.newKey()
        let log = signedByRevoked(chain([(base, nil, nil), (cancelled, nil, nil)]), 1)
        for held in [Set([base]), Set<String>()] {
            let fake = Fake(reads: [.verified(log)])
            fake.held = held
            let outcome = await publication(fake).run()
            XCTAssertEqual(outcome, .cancelled(hkPubB64: cancelled))
            XCTAssertEqual(outcome.traceStep, "cancelled")
            XCTAssertTrue(fake.posts.isEmpty)
            XCTAssertTrue(fake.puts.isEmpty)
        }
        // Révoqué en EMAIL_NOT_ME aussi ; en USER, la HK n'est pas annulée et reste inattendue.
        let email = Fake(reads: [.verified(signedByRevoked(chain([(base, nil, nil), (cancelled, nil, nil)]), 1, reason: .emailNotMe))])
        email.held = [base]
        let emailOutcome = await publication(email).run()
        XCTAssertEqual(emailOutcome, .cancelled(hkPubB64: cancelled))
        let user = Fake(reads: [.verified(signedByRevoked(chain([(base, nil, nil), (cancelled, nil, nil)]), 1, reason: .user))])
        user.held = [base]
        let userOutcome = await publication(user).run()
        XCTAssertEqual(userOutcome, .unexpected(.init(hkPubB64: cancelled, signerDeviceId: "web_device_intruder_0001")))
    }

    /// §5.1 (révision 23) : une HK annulée sort du jugement, les autres HK non (vecteurs 12, 13 et 14).
    func testCancelledKeysLeaveTheUnexpectedRule() {
        let a = Self.newKey(), b = Self.newKey(), c = Self.newKey(), d = Self.newKey()
        let holdsA: (String) -> Bool = { $0 == a }
        let rotatedAfter = chain([(a, nil, nil), (b, nil, nil), (c, 21, nil)])
        XCTAssertFalse(E2EEAutoHistoryKeyPublication.isUnexpected(signedByRevoked(rotatedAfter, 1), holds: holdsA), "13 : HK2 annulée")
        XCTAssertTrue(
            E2EEAutoHistoryKeyPublication.isUnexpected(signedByRevoked(rotatedAfter, 1, reason: .user), holds: holdsA),
            "12 : un REVOKE sans annulation ne blanchit pas HK2"
        )
        XCTAssertTrue(E2EEAutoHistoryKeyPublication.isUnexpected(
            signedByRevoked(chain([(a, nil, nil), (b, nil, nil), (c, nil, nil), (d, 31, nil)]), 1), holds: holdsA
        ), "14 : la plus ancienne annulée, la suivante non")
        XCTAssertEqual(
            E2EEAutoHistoryKeyPublication.keysAfterLatestHeld(signedByRevoked(rotatedAfter, 1), holds: holdsA).map(\.hkPubB64), [c]
        )
    }

    /// Une HK écrite hors rotation par-dessus celle que l'appareil détient : aucune
    /// demande ne part seule (ni « C'est moi », ni absent déclaré), rien n'est publié.
    func testKeyWrittenOutsideARotationOverAHeldOneIsUnexpected() async {
        let held = Self.newKey(), intruder = Self.newKey()
        let fake = Fake(reads: [.verified(chain([(held, nil, nil), (intruder, nil, nil)]))])
        fake.held = [held]
        fake.nowMs = 1 + E2EEAutoLog.signerMinAgeMs
        let outcome = await publication(fake).run()
        XCTAssertEqual(outcome, .unexpected(.init(hkPubB64: intruder, signerDeviceId: ownId)))
        XCTAssertEqual(outcome.traceStep, "unexpected")
        XCTAssertTrue(fake.created.isEmpty)
        XCTAssertTrue(fake.posts.isEmpty)
        XCTAssertTrue(fake.puts.isEmpty)

        let rotating = Fake(reads: [.verified(chain([(held, nil, nil), (intruder, nil, nil)]))])
        rotating.held = [held]
        rotating.nowMs = 1 + E2EEAutoLog.signerMinAgeMs
        let rotated = await publication(rotating).rotate()
        XCTAssertEqual(rotated, .unexpected(.init(hkPubB64: intruder, signerDeviceId: ownId)), "la rotation ne demande rien non plus")
        XCTAssertTrue(rotating.posts.isEmpty)
    }

    /// Une rotation après un REVOKE, par-dessus la HK détenue, reste attendue si un
    /// maillon à preuve la porte : l'appareil la reçoit par un transfert, ou la demande.
    /// Sans ce maillon, rien ne part seul (révision 23).
    func testRotationOverTheHeldKeyNeedsAProvenLink() async {
        let held = Self.newKey(), next = Self.newKey()
        let proven = Fake(reads: [.verified(chain([(held, nil, nil), (next, 40, nil)]))])
        proven.held = [held]
        proven.vouched = true
        let missing = await publication(proven).run()
        XCTAssertEqual(missing, .missing(hkPubB64: next))
        XCTAssertTrue(proven.posts.isEmpty)

        let unproven = Fake(reads: [.verified(chain([(held, nil, nil), (next, 40, nil)]))])
        unproven.held = [held]
        let waiting = await publication(unproven).run()
        XCTAssertEqual(waiting, .unvouched(hkPubB64: next))
        XCTAssertEqual(waiting.traceStep, "unvouched")
        XCTAssertTrue(unproven.posts.isEmpty)
        XCTAssertTrue(unproven.puts.isEmpty)
    }

    /// Chaque rotation écrite après la HK détenue doit porter son maillon à preuve : une
    /// HK′ non prouvée ne se blanchit pas par une rotation prouvée qui la suit.
    func testEveryRotationAfterTheHeldKeyIsProven() async {
        let held = Self.newKey(), first = Self.newKey(), second = Self.newKey()
        let log = chain([(held, nil, nil), (first, 40, nil), (second, 41, nil)])
        let laundered = Fake(reads: [.verified(log)])
        laundered.held = [held]
        laundered.vouchedKeys = [second]
        let outcome = await publication(laundered).run()
        XCTAssertEqual(outcome, .unvouched(hkPubB64: second))
        XCTAssertEqual(laundered.vouchedCalls, 2, "chaque rotation est jugée ; la première, non prouvée, attend sa grâce")

        let proven = Fake(reads: [.verified(log)])
        proven.held = [held]
        proven.vouchedKeys = [first, second]
        let missing = await publication(proven).run()
        XCTAssertEqual(missing, .missing(hkPubB64: second))
        XCTAssertEqual(proven.vouchedCalls, 2)
    }

    /// Révision 23 : passé sa grâce, une rotation sans maillon à preuve lève l'alerte, avec
    /// son signataire ; tant que la grâce court, rien ne se demande (14d, 14f).
    func testUnprovenRotationAlertsOnceItsGraceIsOver() async {
        let held = Self.newKey(), next = Self.newKey()
        let log = chain([(held, nil, nil), (next, 40, nil)])
        let waiting = Fake(reads: [.verified(log)])
        waiting.held = [held]
        let during = await publication(waiting).run()
        XCTAssertEqual(during, .unvouched(hkPubB64: next))

        let over = Fake(reads: [.verified(log)])
        over.held = [held]
        over.graceOverKeys = [next]
        let outcome = await publication(over).run()
        XCTAssertEqual(outcome, .unexpected(.init(hkPubB64: next, signerDeviceId: ownId)))
        XCTAssertTrue(over.posts.isEmpty)
        XCTAssertTrue(over.puts.isEmpty)
    }

    /// « C'est moi » sur la HK suspecte (A3) : elle se demande comme une HK absente (§5.3).
    func testAcknowledgedKeyIsRequestedLikeAMissingOne() async {
        let held = Self.newKey(), intruder = Self.newKey()
        let fake = Fake(reads: [.verified(chain([(held, nil, nil), (intruder, nil, nil)]))])
        fake.held = [held]
        fake.acknowledged = [intruder]
        let outcome = await publication(fake).run()
        XCTAssertEqual(outcome, .missing(hkPubB64: intruder))
        XCTAssertTrue(fake.posts.isEmpty)
    }

    /// Un appareil qui n'a jamais eu de HK du compte la demande comme avant (§5.3).
    func testDeviceThatNeverHeldAKeyStaysMissing() async {
        let first = Self.newKey(), second = Self.newKey()
        let fake = Fake(reads: [.verified(chain([(first, nil, nil), (second, nil, nil)]))])
        let outcome = await publication(fake).run()
        XCTAssertEqual(outcome, .missing(hkPubB64: second))
        XCTAssertEqual(fake.vouchedCalls, 0)
    }

    /// La règle porte sur toutes les HK écrites après la plus récente détenue :
    /// une rotation venue après une HK inattendue ne la blanchit pas.
    func testUnexpectedKeyIsJudgedAfterTheLatestHeldOne() {
        let a = Self.newKey(), b = Self.newKey(), c = Self.newKey()
        let holdsA: (String) -> Bool = { $0 == a }
        XCTAssertTrue(E2EEAutoHistoryKeyPublication.isUnexpected(chain([(a, nil, nil), (b, nil, nil), (c, 41, nil)]), holds: holdsA))
        XCTAssertFalse(E2EEAutoHistoryKeyPublication.isUnexpected(chain([(a, nil, nil), (b, 40, nil), (c, 41, nil)]), holds: holdsA))
        XCTAssertTrue(
            E2EEAutoHistoryKeyPublication.isUnexpected(chain([(a, nil, nil), (b, 40, c)]), holds: holdsA),
            "une rotation qui ne part pas de la HK d'avant n'en est pas une"
        )
        // Détenir une HK plus récente que la HK inattendue : rien à signaler.
        XCTAssertFalse(E2EEAutoHistoryKeyPublication.isUnexpected(
            chain([(a, nil, nil), (b, nil, nil), (c, 41, nil)]), holds: { $0 == a || $0 == b }
        ))
        XCTAssertFalse(E2EEAutoHistoryKeyPublication.isUnexpected(chain([(a, nil, nil)]), holds: holdsA))
        XCTAssertFalse(E2EEAutoHistoryKeyPublication.isUnexpected(chain([]), holds: holdsA))
    }

    func testFailedStatusReportIsRetriedNextTime() async {
        let hk = Self.newKey()
        let fake = Fake(reads: [.verified(account(hk: hk))])
        fake.held = [hk]
        fake.putResult = .failure(.init(kind: .retryable, statusCode: 503, message: "x"))
        _ = await publication(fake).run()
        XCTAssertNil(fake.reported)
        fake.putResult = .success(value: Data("{}".utf8), statusCode: 200, idempotentReplay: false)
        _ = await publication(fake).run()
        XCTAssertEqual(fake.puts.count, 2)
        XCTAssertEqual(fake.reported, "\(ownId):\(hk)")
    }
}
