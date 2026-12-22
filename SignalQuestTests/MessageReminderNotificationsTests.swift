import UserNotifications
import XCTest
@testable import SignalQuest

/// Notifications des messages : rappels locaux (MSG-3), bannières d'une conversation lue (MSG-2),
/// badge (MSG-1) et retour des Réglages d'iOS (APL-6).
final class MessageReminderNotificationsTests: XCTestCase {
    private let owner = "user:abc"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func entry(_ id: String, in seconds: TimeInterval, from start: Date? = nil, owner: String? = nil,
                       conversation: String = "c1", hidesContent: Bool = false) -> MessageReminderNotifications.Entry {
        MessageReminderNotifications.Entry(
            reminderId: id, ownerScopeId: owner ?? self.owner, conversationId: conversation, messageId: "m-\(id)",
            fireDate: (start ?? now).addingTimeInterval(seconds), name: "Léa",
            reason: hidesContent ? nil : "Rappeler", messageText: nil, hidesContent: hidesContent
        )
    }

    // MARK: MSG-3

    /// Un message chiffré (ou protégé) ne montre jamais son contenu, ni son motif.
    func testHiddenContentNeverLeaksTheMessageOrTheReason() {
        for privacy in E2EEV2NotificationPrivacy.allCases {
            let shown = MessageReminderNotifications.presentation(
                name: "Léa", reason: "code 4521", messageText: "le code est 4521",
                hidesContent: true, privacy: privacy
            )
            XCTAssertFalse((shown.title + shown.body).contains("4521"), "\(privacy)")
            XCTAssertEqual(shown.title, "SignalQuest")
            XCTAssertEqual(shown.body.contains("Léa"), privacy != .hidden, "Le nom disparaît en « Tout masquer » : \(privacy)")
        }
    }

    func testPlainReminderShowsItsReasonThenTheMessageThenTheName() {
        func body(reason: String?, text: String?) -> String {
            MessageReminderNotifications.presentation(
                name: "Léa", reason: reason, messageText: text, hidesContent: false, privacy: .full
            ).body
        }
        XCTAssertEqual(body(reason: "Appeler le syndic", text: "salut"), "Appeler le syndic")
        XCTAssertEqual(body(reason: "  ", text: "salut\nça va"), "salut ça va")
        XCTAssertTrue(body(reason: nil, text: nil).contains("Léa"))
        let vowel = MessageReminderNotifications.presentation(
            name: "Inès", reason: nil, messageText: nil, hidesContent: true, privacy: .full
        ).body
        XCTAssertFalse(vowel.contains("de Inès"), vowel)
        XCTAssertEqual(body(reason: nil, text: String(repeating: "a", count: 500)).count, 140)
    }

    func testPlanKeepsTheNearestUpcomingRemindersOfTheAccountOnly() {
        let entries = [
            entry("late", in: 900), entry("past", in: -5), entry("soon", in: 60),
            entry("other", in: 30, owner: "user:autre"), entry("mid", in: 300),
        ]
        let planned = MessageReminderNotifications.plan(entries: entries, owner: owner, now: now, limit: 2)
        XCTAssertEqual(planned.map(\.reminderId), ["soon", "mid"])
        XCTAssertEqual(MessageReminderNotifications.plan(entries: entries, owner: owner, now: now).count, 3)
    }

    func testChangesAddMissingAndRemoveStaleOnesWithoutTouchingOtherNotifications() {
        let wanted = [entry("a", in: 60), entry("b", in: 120)]
        let shown = MessageReminderNotifications.presentation(for: wanted[0], privacy: .full)
        let pending = [
            MessageReminderNotifications.identifier(reminderId: "a"): shown,
            MessageReminderNotifications.identifier(reminderId: "gone"): shown,
        ]
        let diff = MessageReminderNotifications.changes(wanted: wanted, pending: pending, privacy: .full)
        XCTAssertEqual(diff.add.map(\.reminderId), ["b"])
        XCTAssertEqual(diff.remove, [MessageReminderNotifications.identifier(reminderId: "gone")])

        let foreign = MessageReminderNotifications.changes(
            wanted: [], pending: ["e2ee-v2:x": shown, "autre": shown], privacy: .full
        )
        XCTAssertTrue(foreign.remove.isEmpty, "Seuls les rappels sont retirés")
    }

    /// « Tout masquer » choisi après coup : le rappel déjà programmé est refait, sans le nom.
    func testPrivacyChangeReschedulesAnAlreadyPendingReminder() {
        let item = entry("a", in: 60, hidesContent: true)
        let pending = [
            MessageReminderNotifications.identifier(reminderId: "a"): MessageReminderNotifications.presentation(for: item, privacy: .full),
        ]
        XCTAssertTrue(MessageReminderNotifications.changes(wanted: [item], pending: pending, privacy: .full).add.isEmpty)
        XCTAssertEqual(MessageReminderNotifications.changes(wanted: [item], pending: pending, privacy: .hidden).add, [item])
        XCTAssertFalse(MessageReminderNotifications.request(for: item, privacy: .hidden).content.body.contains("Léa"))
    }

    func testRequestFiresAtTheInstantAndCarriesTheRouteAndTheAccount() throws {
        // `nextTriggerDate()` lit l'horloge réelle : l'échéance part donc de maintenant.
        let item = entry("r1", in: 3_600, from: Date())
        let request = MessageReminderNotifications.request(for: item, privacy: .full)
        let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
        XCTAssertFalse(trigger.repeats)
        let next = try XCTUnwrap(trigger.nextTriggerDate())
        XCTAssertEqual(next.timeIntervalSince(item.fireDate), 0, accuracy: 1)
        let info = request.content.userInfo
        XCTAssertEqual(info["type"] as? String, MessageReminderNotifications.type)
        XCTAssertEqual(info["conversationId"] as? String, "c1")
        XCTAssertEqual(info["messageId"] as? String, "m-r1")
        XCTAssertTrue(PushRecipientPolicy.accepts(info, currentOwnerScopeId: owner))
        XCTAssertFalse(PushRecipientPolicy.accepts(info, currentOwnerScopeId: "user:autre"))
    }

    func testLocalStoreRoundTripsAndEmptiesItsKey() throws {
        let suite = "MessageReminderNotificationsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(MessageReminderNotifications.load(defaults: defaults).isEmpty)
        let entries = [entry("a", in: 60), entry("b", in: 120)]
        MessageReminderNotifications.save(entries, defaults: defaults)
        XCTAssertEqual(MessageReminderNotifications.load(defaults: defaults), entries)
        MessageReminderNotifications.save([], defaults: defaults)
        XCTAssertTrue(MessageReminderNotifications.load(defaults: defaults).isEmpty)
    }

    /// Conversation chiffrée : la page Rappels lit l'appareil, et une relecture du serveur, qui
    /// n'en sait rien, ne les efface pas.
    func testDeviceOnlyRemindersAreListedAndSurviveAServerReading() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "reminders-\(UUID().uuidString)"))
        let deviceOnly = MessageReminderNotifications.makeDeviceOnlyId()
        XCTAssertTrue(MessageReminderNotifications.isDeviceOnly(deviceOnly))
        XCTAssertFalse(MessageReminderNotifications.isDeviceOnly("r1"))
        let start = Date()
        MessageReminderNotifications.save([
            entry(deviceOnly, in: 7_200, from: start, hidesContent: true), entry("r1", in: 3_600, from: start),
            entry("ailleurs", in: 60, from: start, conversation: "c2"), entry("passe", in: -60, from: start),
        ], defaults: defaults)
        func listed() -> [String] {
            MessageReminderNotifications.upcoming(conversationId: "c1", owner: owner, now: start, defaults: defaults).map(\.reminderId)
        }
        XCTAssertEqual(listed(), ["r1", deviceOnly])
        await MessageReminderNotifications.cancelMissing(conversationId: "c1", keeping: [], defaults: defaults)
        XCTAssertEqual(listed(), [deviceOnly])
    }

    func testReminderIsOfferedOnEveryServerOrEncryptedMessage() {
        XCTAssertTrue(EncryptedConversationSurfaces.allowsReminder(messageId: "msg_1"))
        XCTAssertFalse(EncryptedConversationSurfaces.allowsReminder(messageId: "local-1"))
    }

    func testOnlyGrantedStatusesAllowReminders() {
        XCTAssertTrue(MessageReminderNotifications.isAllowed(.authorized))
        XCTAssertTrue(MessageReminderNotifications.isAllowed(.provisional))
        XCTAssertFalse(MessageReminderNotifications.isAllowed(.denied))
        XCTAssertFalse(MessageReminderNotifications.isAllowed(.notDetermined))
    }

    // MARK: MSG-2

    func testReadingAConversationClearsItsMessageNotificationsButNotItsReminders() {
        let readable: [AnyHashable: Any] = ["type": "message_new", "conversationId": "c1"]
        XCTAssertTrue(PushNotificationService.isReadableMessageNotification(readable, conversationId: "c1"))
        XCTAssertTrue(PushNotificationService.isReadableMessageNotification(
            ["type": "message_mention", "conversation_id": "c1"], conversationId: "c1"))
        XCTAssertTrue(PushNotificationService.isReadableMessageNotification(
            ["type": "e2ee_v2_envelope", "conversationId": "c1"], conversationId: "c1"))
        XCTAssertFalse(PushNotificationService.isReadableMessageNotification(readable, conversationId: "c2"))
        XCTAssertFalse(PushNotificationService.isReadableMessageNotification(
            ["type": MessageReminderNotifications.type, "conversationId": "c1"], conversationId: "c1"))
        XCTAssertFalse(PushNotificationService.isReadableMessageNotification(
            ["type": "call", "conversationId": "c1"], conversationId: "c1"))
    }

    func testPlainMessageNotificationsAreGroupedByConversation() {
        let content = UNMutableNotificationContent()
        content.userInfo = ["type": "message_new", "conversationId": "c7"]
        XCTAssertEqual(MessageNotificationCategory.categorized(content).threadIdentifier, "c7")

        let other = UNMutableNotificationContent()
        other.userInfo = ["type": "social_like", "conversationId": "c7"]
        XCTAssertEqual(MessageNotificationCategory.categorized(other).threadIdentifier, "")
    }

    // MARK: MSG-1

    func testOnlyMessagePushesRefreshTheIconBadge() {
        for type in ["message_new", "message_mention", "message_reaction", "e2ee_v2_envelope"] {
            XCTAssertTrue(PushNotificationService.isInboxMessagePush(["type": type]), type)
        }
        for type in [MessageReminderNotifications.type, "message_request", "call", "social_like"] {
            XCTAssertFalse(PushNotificationService.isInboxMessagePush(["type": type]), type)
        }
    }

    // MARK: APL-6

    func testForegroundRegistrationFollowsTheAuthorization() {
        typealias Push = PushNotificationService
        XCTAssertEqual(Push.foregroundRegistration(status: .authorized, wasDenied: false), .register)
        XCTAssertEqual(Push.foregroundRegistration(status: .authorized, wasDenied: true), .registerAndEnableMessages)
        XCTAssertEqual(Push.foregroundRegistration(status: .provisional, wasDenied: true), .registerAndEnableMessages)
        XCTAssertEqual(Push.foregroundRegistration(status: .denied, wasDenied: true), .nothing)
        XCTAssertEqual(Push.foregroundRegistration(status: .notDetermined, wasDenied: false), .nothing)
    }
}
