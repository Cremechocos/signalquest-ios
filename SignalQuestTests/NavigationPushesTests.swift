import SwiftUI
import XCTest
@testable import SignalQuest

/// Une vue qui pousse plusieurs pages passe par une seule destination de navigation (`sqPushes`).
@MainActor
final class NavigationPushesTests: XCTestCase {
    private final class Flags {
        var notifications = false
        var friends = false
        var conversation: String?
    }

    private func pushes(_ flags: Flags) -> [SQPush] {
        [
            .page("notifications", isPresented: Binding(get: { flags.notifications }, set: { flags.notifications = $0 })) { Text(verbatim: "n") },
            .page("friends", isPresented: Binding(get: { flags.friends }, set: { flags.friends = $0 })) { Text(verbatim: "f") },
            .item("conversation", Binding(get: { flags.conversation }, set: { flags.conversation = $0 })) { id in Text(verbatim: id) },
        ]
    }

    func testTheLastRequestedPageWinsOverTheOneAlreadyShown() throws {
        let flags = Flags()
        XCTAssertNil(SQPush.top(of: SQPush.open(pushes(flags)), shown: nil))

        flags.notifications = true
        let bell = try XCTUnwrap(SQPush.top(of: SQPush.open(pushes(flags)), shown: nil))
        XCTAssertEqual(bell.name, "notifications")

        // Un message touché dans la cloche : la conversation s'ouvre, la cloche se referme.
        flags.conversation = "c1"
        let top = try XCTUnwrap(SQPush.top(of: SQPush.open(pushes(flags)), shown: bell))
        XCTAssertEqual(top.name, "conversation")
        XCTAssertEqual(SQPush.displayed(of: SQPush.open(pushes(flags)), shown: bell)?.name, "notifications",
                       "La cloche reste affichée jusqu'à la relève")
        SQPush.close(pushes(flags), except: top)
        XCTAssertFalse(flags.notifications)
        XCTAssertEqual(flags.conversation, "c1")

        // Et dans l'autre sens, quel que soit l'ordre de déclaration.
        flags.friends = true
        XCTAssertEqual(SQPush.top(of: SQPush.open(pushes(flags)), shown: top)?.name, "friends")
    }

    func testGoingBackClosesEveryPage() {
        let flags = Flags()
        flags.notifications = true; flags.conversation = "c1"
        SQPush.close(pushes(flags))
        XCTAssertFalse(flags.notifications)
        XCTAssertNil(flags.conversation)
    }

    /// La valeur fait partie de la clé : passer de A à B recrée l'écran (SOC-11).
    func testAnotherValueIsAnotherKey() {
        let flags = Flags()
        flags.conversation = "a"
        let first = SQPush.open(pushes(flags)).first
        flags.conversation = "b"
        XCTAssertNotEqual(SQPush.open(pushes(flags)).first, first)
        XCTAssertNotEqual(SQPush.open(pushes(flags)).first?.id, first?.id, "En feuille aussi (iPad)")
    }

    /// Deux `navigationDestination` à la suite sur une même vue figent l'app à l'ouverture d'une page
    /// dès que le processeur est chargé (22/12) : `sqPushes` les réunit.
    func testNoViewStacksSeveralNavigationDestinations() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("SignalQuestApp")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        // Deux écrans distincts dans le même fichier.
        let allowed = ["UserProfileView.swift": 2, "SQCompat.swift": 3]
        var offenders: [String] = []
        for case let url as URL in files where url.pathExtension == "swift" {
            let source = try String(contentsOf: url, encoding: .utf8)
            let count = source.split(separator: "\n").filter {
                let line = $0.trimmingCharacters(in: .whitespaces)
                return !line.hasPrefix("//") && (line.contains(".navigationDestination(") || line.contains("navigationDestinationItemCompat("))
                    && !line.hasPrefix("func ")
            }.count
            if count > (allowed[url.lastPathComponent] ?? 1) { offenders.append("\(url.lastPathComponent) : \(count)") }
        }
        XCTAssertEqual(offenders, [], "Réunir ces destinations avec sqPushes")
    }
}
