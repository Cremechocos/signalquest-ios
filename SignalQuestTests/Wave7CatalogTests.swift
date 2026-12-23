import XCTest
@testable import SignalQuest

/// Règles d'écriture des catalogues : elles valent pour toute clé ajoutée plus tard.
final class Wave7CatalogTests: XCTestCase {
    private func table(_ bundle: Bundle, _ language: String, _ name: String = "Localizable") throws -> [String: String] {
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "strings", subdirectory: "\(language).lproj"),
                                "\(name) \(language)")
        return try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), options: [], format: nil) as? [String: String])
    }

    private func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// Une indication à l'impératif a toujours sa variante au vouvoiement (DSG-9).
    func testEveryImperativeHintHasItsFormalVariant() throws {
        let french = try table(.main, "fr")
        let missing = french.keys.filter { key in
            !key.contains("|") && matches("^(Ouvre|Retrouve|Choisis|Touche|Réessaie|Vérifie|Reviens|Écris) ", key)
                && french[SQAddress.formalKeyPrefix + key] == nil
        }
        XCTAssertEqual(missing.sorted(), [])
    }

    /// Hors de l'app, le ton choisi n'est pas lu : widgets, partage, notifications et demandes
    /// d'autorisation s'écrivent sans tutoiement ni vouvoiement (AG3-4).
    func testTextsOutsideTheAppAddressNobody() throws {
        var texts = try table(.main, "fr", "InfoPlist").map(\.value)
        let plugIns = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let extensions = try FileManager.default.contentsOfDirectory(at: plugIns, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "appex" }
        XCTAssertGreaterThanOrEqual(extensions.count, 3)
        for url in extensions {
            texts += try table(XCTUnwrap(Bundle(url: url)), "fr").map(\.value)
        }
        XCTAssertGreaterThan(texts.count, 100)
        let address = "(?i)(^|[^\\p{L}])(tu|te|toi|ton|ta|tes|t[’']|vous|votre|vos)([^\\p{L}]|$)"
        XCTAssertEqual(texts.filter { matches(address, $0) }, [])
        XCTAssertEqual(texts.filter { matches("(^|[.:] )(Ouvre|Lance|Affiche|Réessaie|Choisis) ", $0) }, [])
    }

    /// En anglais, « carrier » est la porteuse radio, « operator » l'opérateur, « mast » le pylône,
    /// et la Sentinelle s'appelle « Sentinel » (DSG-3, DSG-10, AG3-2).
    func testEnglishUsesOneWordPerThing() throws {
        // Les variantes de ton et d'orthographe (« SQFormal|… ») n'ont pas toutes un texte anglais.
        let english = try table(.main, "en").filter { !$0.key.hasPrefix(SQAddress.formalKeyPrefix) }
        XCTAssertEqual(english.filter { matches("(?i)\\bcarriers?\\b", $0.value) && !matches("(?i)porteuse", $0.key) }.map(\.key), [])
        XCTAssertEqual(english.filter { $0.value.contains("Sentinelle") }.map(\.key), [])
        XCTAssertEqual(english.filter { matches("(?i)pylône", $0.key) && matches("(?i)\\btowers?\\b", $0.value) && !$0.key.contains("château") }.map(\.key), [])
    }
}
