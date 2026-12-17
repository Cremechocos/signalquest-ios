import XCTest

/// Lot UI 2 (choix d'Alexandre du 15/12) : plus aucun flou maison dans l'app.
/// Les surfaces sont opaques ; sur une photo ou une vidéo, le voile sombre
/// `SQColor.glass` (ou `glassDense` sous un petit texte) remplace le flou. Le
/// seul flou gardé est celui d'iOS 26 au bord haut des pages qui défilent
/// (choix du 16/12), que le code ne déclare nulle part. Seule exception : le verre du
/// réglage Liquid Glass, confiné par `testGlassEffectOnlyLivesBehindTheLiquidGlassSetting`.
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

    /// Réglage Liquid Glass (lots 4a et 4b de la session iOS, 16/12) : réglage activé, l'app passe
    /// en verre d'iOS 26 ; désactivé, par défaut, Halo reste sans flou. Le verre ne vit donc que
    /// dans Design/SQLiquidGlass.swift, et chaque `glassEffect` y est dans une branche
    /// `if #available(iOS 26.0, *), usesGlass`, `usesGlass` étant lu dans `sqUsesLiquidGlass`.
    func testGlassEffectOnlyLivesBehindTheLiquidGlassSetting() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("SignalQuestApp")
        let glassFile = "SQLiquidGlass.swift"
        var outside: [String] = []
        var unguarded: [String] = []
        var guardedCalls = 0
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains("glassEffect(") {
                let code = line.trimmingCharacters(in: .whitespaces)
                if code.hasPrefix("//") || code.hasPrefix("///") { continue }
                let place = "\(file.lastPathComponent):\(index + 1)"
                guard file.lastPathComponent == glassFile else {
                    outside.append(place)
                    continue
                }
                // La branche qui contient l'appel : la première ligne qui ouvre une condition
                // en remontant. Un `else` veut dire que le verre sort sans le réglage.
                let branch = lines[..<index].reversed()
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .first { $0.hasPrefix("if ") || $0.hasPrefix("} else") || $0.hasPrefix("else") }
                if let branch, branch.hasPrefix("if "), branch.contains("#available(iOS 26"),
                   branch.contains("usesGlass") {
                    guardedCalls += 1
                } else {
                    unguarded.append(place)
                }
            }
        }
        XCTAssertEqual(outside, [], "glassEffect hors de \(glassFile) : \(outside)")
        XCTAssertEqual(unguarded, [], "glassEffect sans la garde du réglage : \(unguarded)")
        XCTAssertGreaterThan(guardedCalls, 0, "Aucun glassEffect lu dans \(glassFile) : le test ne vérifie plus rien")
    }
}
