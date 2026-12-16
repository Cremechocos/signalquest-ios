import XCTest

/// Lot UI 2 (choix d'Alexandre du 15/12) : plus aucun flou maison dans l'app.
/// Les surfaces sont opaques ; sur une photo ou une vidéo, le voile sombre
/// `SQColor.glass` (ou `glassDense` sous un petit texte) remplace le flou. Le
/// seul flou gardé est celui d'iOS 26 au bord haut des pages qui défilent
/// (choix du 16/12), que le code ne déclare nulle part.
final class HaloNoBlurTests: XCTestCase {
    func testTheAppDeclaresNoMaterialBlur() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("SignalQuestApp")
        let blur = try NSRegularExpression(
            pattern: #"\.(ultraThin|thin|regular|thick|ultraThick)Material\b|[(,]\s*\.bar\s*[,)]|UIBlurEffect|UIVisualEffectView"#
        )
        var found: [String] = []
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                if blur.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                    found.append("\(file.lastPathComponent):\(index + 1)")
                }
            }
        }
        XCTAssertGreaterThan(FileManager.default.subpaths(atPath: sources.path)?.count ?? 0, 100,
                             "Sources de l'app introuvables : le test ne lirait rien")
        XCTAssertEqual(found, [], "Flou maison trouvé : \(found)")
    }
}
