import XCTest
@testable import SignalQuest

/// Les textes de l'app sont en Sora, par `SQType` ou `SQFont` : une police système (`.caption`, `.body`…)
/// posée sur un `Text` ou un `Label` se voyait à côté des autres. Un pictogramme, lui, garde la sienne.
final class Wave9TypographyTests: XCTestCase {
    /// Écrans volontairement en police système : le masque du sélecteur d'apps et les emojis seuls.
    private let exceptions = ["AppPrivacyShield.swift", "SpeedtestShareImageRenderer.swift"]

    func testTextsUseTheAppFont() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("SignalQuestApp")
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            throw XCTSkip("Sources absentes de cette machine")
        }
        let system = #"\.font\(\.(caption2?|footnote|subheadline|body|callout|headline|title[23]?|largeTitle)\b"#
        var found: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" && !exceptions.contains(file.lastPathComponent) {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.range(of: system, options: .regularExpression) != nil {
                let element = owner(of: index, in: lines)
                let isText = element.hasPrefix("Text(") || element.hasPrefix("Label(") || element.hasPrefix("label")
                if isText, !element.hasPrefix("Text(emoji") { found.append("\(file.lastPathComponent):\(index + 1) \(element)") }
            }
        }
        XCTAssertEqual(found, [], "Utiliser SQType ou SQFont")
    }

    /// La vue qui porte le modificateur de la ligne : on remonte la chaîne jusqu'à elle.
    private func owner(of index: Int, in lines: [String]) -> String {
        func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }
        func bare(_ line: String) -> String { line.trimmingCharacters(in: .whitespaces) }
        guard bare(lines[index]).hasPrefix(".") else { return bare(lines[index]) }
        var current = index - 1
        while current > 0 {
            let text = bare(lines[current])
            let inside = text.isEmpty || text.hasPrefix(".") || text.hasPrefix("//") || indent(lines[current]) >= indent(lines[index])
            if !inside { return text }
            current -= 1
        }
        return ""
    }
}
