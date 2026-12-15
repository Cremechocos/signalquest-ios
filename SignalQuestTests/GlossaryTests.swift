import Foundation
import XCTest
@testable import SignalQuest

/// Lot 3c : chaque terme expliqué par un ⓘ l'est aussi en anglais, et le
/// glossaire reste cohérent (familles non vides, renvois qui mènent ailleurs).
final class GlossaryTests: XCTestCase {
    /// Lit le fichier compilé plutôt que `String(localized:)`, qui suit la
    /// langue du processus : ce test tourne dans la passe française.
    private func compiledStrings(_ language: String) throws -> [String: String] {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Localizable", withExtension: "strings",
            subdirectory: "\(language).lproj"))
        return try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), options: [], format: nil) as? [String: String])
    }

    func testEveryTermIsTranslatedInEnglish() throws {
        // `term.entry` rend les chaînes de la langue du processus : en anglais, elles ne sont plus
        // les clés françaises que ce test cherche dans en.lproj.
        guard Bundle.main.preferredLocalizations.first == "fr" else {
            throw XCTSkip("Passe française seulement : les clés lues sont celles du français")
        }
        let english = try compiledStrings("en")
        for term in SQTerm.allCases {
            let entry = term.entry
            var keys = [entry.title, entry.definition] + entry.scale.flatMap { [$0.0, $0.1] }
            if let example = entry.example { keys.append(example) }
            for key in keys {
                XCTAssertNotNil(english[key], "\(term.rawValue) : « \(key) » n’a pas de traduction anglaise")
            }
        }
        for group in SQGlossaryGroup.allCases {
            XCTAssertNotNil(english[group.title], "Famille « \(group.title) » sans traduction anglaise")
        }
        XCTAssertEqual(english["Aide et glossaire"], "Help and glossary")
    }

    func testGlossaryStaysConsistent() {
        for group in SQGlossaryGroup.allCases {
            XCTAssertFalse(SQTerm.allCases.filter { $0.group == group }.isEmpty, "\(group.rawValue) est vide")
        }
        for term in SQTerm.allCases {
            XCTAssertFalse(term.related.contains(term), "\(term.rawValue) renvoie vers lui-même")
            XCTAssertEqual(term.entry.related, term.related)
        }
        XCTAssertEqual(Set(SQTerm.allCases.map(\.entry.title)).count, SQTerm.allCases.count,
            "Deux termes portent le même titre")
    }

    /// Choix du 15/12 : le glossaire suit le contrat commun quality-scale-v3, celui des couleurs
    /// de la carte (RSRQ −9/−12/−15/−19 dB, SINR 20/13/5/0 dB, cinq niveaux), et dit « SINR ».
    func testSignalQualityScalesFollowTheMapContract() {
        func bounds(_ term: SQTerm) -> String { term.entry.scale.map(\.0).joined(separator: " | ") }
        let rsrq = SQQualityScale.Signal.Metric.rsrq.thresholds
        XCTAssertEqual(SQTerm.rsrq.entry.scale.count, rsrq.count + 1)
        for value in rsrq {
            XCTAssertTrue(bounds(.rsrq).contains("\u{2212}\(abs(value)) dB"), "RSRQ : \(value) absent de « \(bounds(.rsrq)) »")
        }
        let sinr = SQQualityScale.Signal.Metric.sinr.thresholds
        XCTAssertEqual(SQTerm.snr.entry.scale.count, sinr.count + 1)
        for value in sinr {
            XCTAssertTrue(bounds(.snr).contains("\(value)"), "SINR : \(value) absent de « \(bounds(.snr)) »")
        }
        XCTAssertTrue(SQTerm.snr.entry.title.contains("SINR"))
        // Le tilt : une seule définition, celle du glossaire, reprise par la fiche d'antenne.
        XCTAssertTrue(AntennaGlossary.downtilt(4).definition.hasPrefix(SQTerm.tilt.entry.definition))
    }
}
