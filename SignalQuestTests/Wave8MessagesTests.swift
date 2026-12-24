import XCTest
@testable import SignalQuest

/// Vague 8, Messages : lignes grises du fil v2 tirées de la chaîne gardée (CHF-10), aperçu « Messages
/// expirés », hauteur du menu d'un message (MSB-17), « 1er » des dates (UI-36). Aucune de ces règles
/// ne dépend de la langue : les lignes se comparent par leur nature, pas par leur texte.
final class Wave8MessagesTests: XCTestCase {
    private let conversationId = "conv-wave8-0000001"
    private let alice = "user-alice-000001"
    private let bruno = "user-bruno-000002"
    private let chloe = "user-chloe-000003"
    private let david = "user-david-000004"
    private let zoe = "user-zoe-00000005"

    private var members: [String: MessageUser] {
        [alice: "Alice", bruno: "Bruno", chloe: "Chloé", david: "David"].reduce(into: [:]) { result, pair in
            result[pair.key] = MessageUser(id: pair.key, name: pair.value, email: "", avatarUrl: nil)
        }
    }

    private func genesis(
        isGroup: Bool = true, memberIds: [String], adminIds: [String], excludesWeb: Bool = false
    ) throws -> [E2EEV2MembershipChange] {
        try E2EEV2MembershipChain.genesis(
            conversationId: conversationId, memberIds: memberIds, adminIds: adminIds, isGroup: isGroup,
            excludesWeb: excludesWeb, actor: .init(userId: alice, deviceId: "device-alice-00001"), createdAtMs: 1_000
        )
    }

    private func change(_ number: Int, _ action: String, target: String, by actor: String) -> E2EEV2MembershipChange {
        E2EEV2MembershipChange(
            conversationId: conversationId, changeNumber: number, action: action, targetUserId: target,
            actorUserId: actor, actorDeviceId: "device-\(actor)", previousChangeDigest: "-",
            createdAtMs: Int64(2_000 + number)
        )
    }

    private func lines(
        _ changes: [E2EEV2MembershipChange], genesisLength: Int, isGroup: Bool = true, own: String,
        firstMessageMs: Int64? = nil, reachedStart: Bool = true, createdAtMs: Int64? = nil
    ) -> [E2EEV2MembershipEvent] {
        E2EEV2MembershipEvents.thread(
            .init(changes: changes, genesisLength: genesisLength), isGroup: isGroup, ownUserId: own,
            members: members, firstMessageMs: firstMessageMs, reachedStart: reachedStart,
            conversationCreatedAtMs: createdAtMs
        )
    }

    private func tags(_ events: [E2EEV2MembershipEvent]) -> [String] {
        events.map { event in
            switch event.kind {
            case .enabled: return "enabled"
            case .admins: return "admins"
            case .added(let user, _): return "added:\(user)"
            case .removed(let user, _): return "removed:\(user)"
            case .left(let user): return "left:\(user)"
            case .madeAdmin: return "madeAdmin"
            case .adminRoleRemoved: return "adminRoleRemoved"
            case .browsersExcluded: return "browsersExcluded"
            case .browsersAllowed: return "browsersAllowed"
            }
        }
    }

    // MARK: Création et admins

    func testCreationAndAdminsOnlyAtTheTopOfTheThread() throws {
        let changes = try genesis(memberIds: [alice, bruno, chloe], adminIds: [alice])
        XCTAssertEqual(tags(lines(changes, genesisLength: 4, own: alice, firstMessageMs: 1_500)), ["enabled", "admins"])
        XCTAssertEqual(tags(lines(changes, genesisLength: 4, own: alice)), ["enabled", "admins"], "Aucun message : la création se lit")
        XCTAssertEqual(tags(lines(changes, genesisLength: 4, own: alice, firstMessageMs: 1_000 - 61_000)), [], "Un message avant la création")
        XCTAssertEqual(tags(lines(changes, genesisLength: 4, own: alice, firstMessageMs: 1_500, reachedStart: false)), [],
                       "Des messages plus anciens restent à charger")
    }

    func testAConversationOlderThanTenMinutesStaysSilentAboutItsCreation() throws {
        let changes = try genesis(memberIds: [alice, bruno], adminIds: [alice])
        let eleven: Int64 = 11 * 60_000, nine: Int64 = 9 * 60_000
        XCTAssertEqual(tags(lines(changes, genesisLength: 3, own: alice, createdAtMs: 1_000 - eleven)), [])
        XCTAssertEqual(tags(lines(changes, genesisLength: 3, own: alice, createdAtMs: 1_000 - nine)), ["enabled", "admins"])
    }

    // MARK: Arrivées et départs

    func testSomeoneAddedLaterDoesNotSeeWhatCameBeforeThem() throws {
        let changes = try genesis(memberIds: [alice, bruno], adminIds: [alice]) + [
            change(4, "ADD", target: chloe, by: alice),
            change(5, "LEAVE", target: bruno, by: bruno),
            change(6, "ADD", target: david, by: alice),
            change(7, "ROLE_ADMIN", target: david, by: alice),
            change(8, "ADD", target: zoe, by: alice),
        ]
        XCTAssertEqual(
            tags(lines(changes, genesisLength: 3, own: david)),
            ["enabled", "admins", "added:\(david)", "added:\(zoe)"]
        )
        XCTAssertEqual(
            tags(lines(changes, genesisLength: 3, own: alice)),
            ["enabled", "admins", "added:\(chloe)", "left:\(bruno)", "added:\(david)", "added:\(zoe)"],
            "Les changements de rôle ne s'affichent jamais"
        )
    }

    func testOnlyWhatHappenedDuringTheAbsenceIsHiddenAfterBeingAddedAgain() throws {
        let changes = try genesis(memberIds: [alice, bruno, chloe], adminIds: [alice]) + [
            change(5, "ADD", target: david, by: alice),
            change(6, "REMOVE", target: bruno, by: alice),
            change(7, "ADD", target: zoe, by: alice),
            change(8, "LEAVE", target: chloe, by: chloe),
            change(9, "ADD", target: bruno, by: alice),
            change(10, "REMOVE", target: zoe, by: alice),
        ]
        XCTAssertEqual(
            tags(lines(changes, genesisLength: 4, own: bruno)),
            ["enabled", "admins", "added:\(david)", "removed:\(bruno)", "added:\(bruno)", "removed:\(zoe)"]
        )
    }

    // MARK: Navigateurs

    func testBrowsersExcludedBeforeArrivalAreRepeatedJustBeforeIt() throws {
        let changes = try genesis(memberIds: [alice, bruno], adminIds: [alice], excludesWeb: true)
            + [change(5, "ADD", target: chloe, by: alice)]
        let late = lines(changes, genesisLength: 4, own: chloe)
        XCTAssertEqual(tags(late), ["enabled", "admins", "browsersExcluded", "added:\(chloe)"])
        XCTAssertEqual(late[2].atMs, late[3].atMs, "Juste avant l'arrivée")
        XCTAssertEqual(Set(late.map(\.id)).count, late.count, "Chaque ligne a son identifiant")
        let creator = lines(changes, genesisLength: 4, own: alice)
        XCTAssertEqual(tags(creator), ["enabled", "admins", "browsersExcluded", "added:\(chloe)"], "Pas de doublon pour qui y était")
    }

    func testOneToOneKeepsOnlyTheBrowsersLines() throws {
        let changes = try genesis(isGroup: false, memberIds: [alice, bruno], adminIds: [], excludesWeb: true)
            + [change(4, "EXCLUDE_WEB_OFF", target: "-", by: bruno)]
        XCTAssertEqual(tags(lines(changes, genesisLength: 3, isGroup: false, own: alice)), ["browsersExcluded", "browsersAllowed"])
    }

    func testLinesOlderThanTheFirstShownMessageWaitForTheOlderPage() throws {
        let changes = try genesis(memberIds: [alice, bruno], adminIds: [alice])
            + [change(4, "ADD", target: chloe, by: alice)]
        XCTAssertEqual(tags(lines(changes, genesisLength: 3, own: alice, firstMessageMs: 5_000, reachedStart: false)), [])
        XCTAssertEqual(tags(lines(changes, genesisLength: 3, own: alice, firstMessageMs: 1_500, reachedStart: false)), ["added:\(chloe)"])
    }

    // MARK: Chaîne illisible

    func testAnUnreadableChainShowsNothing() {
        let broken = [E2EEV2SignedString(canonical: "pas une chaîne", signatureB64: "x")]
        XCTAssertNil(E2EEV2MembershipEvents.input(chain: broken, genesisLength: 1))
        XCTAssertNil(E2EEV2MembershipEvents.input(chain: [], genesisLength: 1))
    }

    // MARK: Placement et rendu

    private func message(_ id: String, atMs: Int64) -> MessageItem {
        MessageItem(
            id: id, conversationId: conversationId, senderId: alice, kind: "TEXT", content: "x", e2eeVersion: 2, e2eeIvB64: nil,
            e2eeCiphertextB64: nil, e2eeAadB64: nil, metadata: nil, createdAt: Date(timeIntervalSince1970: Double(atMs) / 1_000),
            editedAt: nil, deletedAt: nil, expiresAt: nil, replyToId: nil, threadReplyCount: nil, sender: nil,
            attachments: [], reactions: []
        )
    }

    func testLinesAreSlottedByTheirSignedTime() throws {
        let changes = try genesis(memberIds: [alice, bruno], adminIds: [alice])
            + [change(4, "ADD", target: chloe, by: alice), change(5, "LEAVE", target: bruno, by: bruno)]
        let events = lines(changes, genesisLength: 3, own: alice)
        // enabled et admins à 1 000 ms, l'arrivée à 2 004 ms, le départ à 2 005 ms.
        let placement = E2EEV2MembershipEventPlacement.make(
            messages: [message("m1", atMs: 1_500), message("m2", atMs: 2_500)], events: events
        )
        XCTAssertEqual(tags(placement.before["m1"] ?? []), ["enabled", "admins"])
        XCTAssertEqual(tags(placement.before["m2"] ?? []), ["added:\(chloe)", "left:\(bruno)"])
        XCTAssertTrue(placement.trailing.isEmpty)
        let after = E2EEV2MembershipEventPlacement.make(messages: [message("m1", atMs: 1_500)], events: events)
        XCTAssertEqual(tags(after.trailing), ["added:\(chloe)", "left:\(bruno)"])
    }

    func testNamesAndTheReadersOwnSubjectAreEmphasised() throws {
        let changes = try genesis(memberIds: [alice, bruno], adminIds: [alice])
            + [change(4, "ADD", target: zoe, by: alice), change(5, "ADD", target: chloe, by: bruno)]
        let own = lines(changes, genesisLength: 3, own: alice)
        let addedByMe = try XCTUnwrap(own.first { tags([$0]) == ["added:\(zoe)"] })
        XCTAssertTrue(addedByMe.emphasizesLeadingWord, "« Tu as ajouté… » : le sujet est le lecteur")
        XCTAssertTrue(addedByMe.highlights.allSatisfy { addedByMe.text.contains($0) }, "Un nom inconnu reste écrit « Un membre »")
        let byBruno = try XCTUnwrap(own.first { tags([$0]) == ["added:\(chloe)"] })
        XCTAssertFalse(byBruno.emphasizesLeadingWord)
        XCTAssertEqual(byBruno.highlights, ["Bruno", "Chloé"])
        let parts = E2EEV2MembershipEvents.segments(of: byBruno)
        XCTAssertEqual(parts.map(\.text).joined(), byBruno.text, "Les morceaux redonnent la phrase")
        XCTAssertEqual(parts.filter(\.bold).map(\.text), ["Bruno", "Chloé"])
        let mine = E2EEV2MembershipEvents.segments(of: addedByMe)
        XCTAssertTrue(mine.first?.bold == true)
        XCTAssertEqual(mine.map(\.text).joined(), addedByMe.text)
    }

    func testSegmentsKeepAnInventedSentenceWhole() {
        let event = E2EEV2MembershipEvent(
            changeNumber: 1, kind: .left("u"), atMs: 0, text: "Léa a ajouté Camille.",
            highlights: ["Léa", "Camille"]
        )
        let parts = E2EEV2MembershipEvents.segments(of: event)
        XCTAssertEqual(parts.map(\.text), ["Léa", " a ajouté ", "Camille", "."])
        XCTAssertEqual(parts.map(\.bold), [true, false, true, false])
    }

    // MARK: Liste : messages expirés

    func testListStateReadsAllMessagesExpiredOnlyWhenTrue() throws {
        func state(_ json: String) throws -> E2EEV2ConversationListState {
            try JSONDecoder().decode(E2EEV2ConversationListState.self, from: Data(json.utf8))
        }
        let expired = try state(#"{"lastMessage":null,"unreadCount":"0","allMessagesExpired":true}"#)
        XCTAssertTrue(expired.allMessagesExpired)
        XCTAssertNil(expired.lastMessage)
        XCTAssertFalse(try state(#"{"lastMessage":null,"unreadCount":"0"}"#).allMessagesExpired)
        XCTAssertFalse(try state(#"{"lastMessage":null,"unreadCount":"0","allMessagesExpired":"oui"}"#).allMessagesExpired)
        XCTAssertFalse(E2EEV2ConversationListState(lastMessage: nil, unreadCount: 0).allMessagesExpired)
    }

    // MARK: Menu d'un message

    func testMessageMenuTakesItsFullHeightWhileItFitsOnASmallPhone() {
        let height = MessageMenuLayout.maxHeight(screenHeight: 667, margin: 12, barSpace: 62, gap: 10, bubbleHeight: 100)
        XCTAssertGreaterThan(height, 667 * 0.5, "Plus de plafond à la moitié de l'écran")
        XCTAssertEqual(height, 667 - 24 - 62 - 10 - 35, accuracy: 0.01)
        // Une grande bulle ne descend pas sous 35 % : le menu lui laisse cette place, sinon son bas sortait de l'écran.
        XCTAssertEqual(MessageMenuLayout.maxHeight(screenHeight: 667, margin: 12, barSpace: 62, gap: 10, bubbleHeight: 400),
                       667 - 24 - 62 - 10 - 140, accuracy: 0.01)
        XCTAssertEqual(MessageMenuLayout.maxHeight(screenHeight: 200, margin: 12, barSpace: 62, gap: 10, bubbleHeight: 100), 140,
                       "Jamais moins de 140 pt")
    }

    // MARK: « 1er » des dates

    func testFirstOfTheMonthReadsFirstInFrench() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        func date(_ day: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 12)))
        }
        let fr = Locale(identifier: "fr_FR"), en = Locale(identifier: "en_US")
        XCTAssertEqual(try date(1).sqFirstOfMonth("1 déc.", calendar: calendar, locale: fr), "1er déc.")
        XCTAssertEqual(try date(1).sqFirstOfMonth("lundi 1 décembre", calendar: calendar, locale: fr), "lundi 1er décembre")
        XCTAssertEqual(try date(21).sqFirstOfMonth("21 déc.", calendar: calendar, locale: fr), "21 déc.")
        XCTAssertEqual(try date(1).sqFirstOfMonth("Dec 1", calendar: calendar, locale: en), "Dec 1")
    }
}
