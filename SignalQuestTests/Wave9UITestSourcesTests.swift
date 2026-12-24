import XCTest

/// Vague 9, QLT-1 : les tests d'interface cherchaient « Réglages » en texte alors que c'est le bouton
/// rond `profile.settings`, et passaient sans rien vérifier. Ce filet lit leurs sources.
final class Wave9UITestSourcesTests: XCTestCase {
    private var repository: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    private func uiTestSources() throws -> [(name: String, text: String)] {
        let folder = repository.appendingPathComponent("SignalQuestUITests")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            throw XCTSkip("Sources des tests d'interface absentes de cette machine")
        }
        return try names.filter { $0.hasSuffix(".swift") }.sorted().map {
            ($0, try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8))
        }
    }

    /// Réglages est le bouton `profile.settings` du pied du tiroir : plus aucune ligne de texte à chercher.
    func testNoUITestLooksForTheSettingsRowAsText() throws {
        let sources = try uiTestSources()
        XCTAssertFalse(sources.isEmpty)
        let oldQuery = try NSRegularExpression(pattern: #"staticTexts\[[^\]\n]*"(Réglages|Settings)""#)
        for source in sources {
            let range = NSRange(source.text.startIndex..., in: source.text)
            XCTAssertNil(oldQuery.firstMatch(in: source.text, range: range),
                         "\(source.name) cherche « Réglages » en texte : utiliser buttons[\"profile.settings\"]")
        }
    }

    /// L'identifiant que les tests visent existe toujours dans l'app.
    func testSettingsButtonIdentifierStillExistsInTheApp() throws {
        let profile = try String(
            contentsOf: repository.appendingPathComponent("SignalQuestApp/Features/Profile/ProfileView.swift"),
            encoding: .utf8)
        XCTAssertTrue(profile.contains(#"identifier: "profile.settings""#))
    }
}
