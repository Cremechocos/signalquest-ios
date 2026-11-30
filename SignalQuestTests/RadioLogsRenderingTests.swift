import SwiftUI
import XCTest
@testable import SignalQuest

/// TRX-12 (plan 3, lot 11) : la carte d'un site du journal radio au plancher
/// de 12 pt, rendue en français et en anglais, en taille normale et agrandie,
/// pour une relecture visuelle (`build/qa/radio-logs-card`). Le mode démo n'a
/// pas de journal : ce rendu est la seule vue de ses rangées hors compte réel.
@MainActor
final class RadioLogsRenderingTests: XCTestCase {
    func testSiteCardRendersAtTheTwelvePointFloor() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let output = repository.appendingPathComponent("build/qa/radio-logs-card")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let site = RadioLogSite(
            id: "orange|208|01|eNB|812345", kind: .enb, node: "812345", operatorName: "Orange", rawOperatorName: "Orange F",
            operatorKey: "orange", marketCode: "FR", countryCode: "FR", isRoaming: false, mcc: "208", mnc: "01",
            cells: [
                RadioLogCell(
                    id: "c1", pci: 35, ci: 207_960_321, eciCellId: nil, identityKind: "ECI",
                    networkIdentitySource: "SERVING_CELL", band: 3, earfcn: 1_501, bestRsrp: -87, logCount: 42
                ),
                RadioLogCell(
                    id: "c2", pci: 412, ci: 207_960_322, eciCellId: nil, identityKind: "ECI",
                    networkIdentitySource: "SERVING_CELL", band: 20, earfcn: 6_300, bestRsrp: -104, logCount: 7
                ),
            ],
            logCount: 49, firstSeenAt: Date(timeIntervalSince1970: 1_790_000_000),
            lastSeenAt: Date(timeIntervalSince1970: 1_790_050_000), latitude: 45.19, longitude: 5.72, band: 3, earfcn: 1_501
        )
        let cases: [(String, Locale, DynamicTypeSize, Bool)] = [
            ("fr", Locale(identifier: "fr_FR"), .large, true),
            ("en", Locale(identifier: "en_US"), .large, true),
            ("fr-xxl", Locale(identifier: "fr_FR"), .xxxLarge, true),
            // Site à identifier avec un support proposé : bloc « C’est lui ».
            ("fr-proposition", Locale(identifier: "fr_FR"), .large, false),
            ("en-proposition", Locale(identifier: "en_US"), .large, false),
        ]
        let proposal = RadioLogSiteHypothesis(
            siteId: "0381522", latitude: 45.24, longitude: 5.68, confidenceScore: nil,
            distanceMeters: 240, resolutionMode: "proximity", commune: "Le Fontanil"
        )
        for (name, locale, size, identified) in cases {
            let content = RadioLogSiteCard(
                site: site,
                state: identified ? .identified(siteId: "0381234") : .unidentified,
                siteName: identified ? "Grenoble · 12 rue Félix Poulat" : nil,
                proposal: identified ? nil : proposal,
                onOpen: {}, onIdentify: {}, onOpenMap: {}, onConfirmProposal: {}
            )
            .padding(16)
            .frame(width: 390)
            .background(SQColor.bg)
            .environment(\.dynamicTypeSize, size)
            .environment(\.locale, locale)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertEqual(image.size.width, 390, accuracy: 0.1)
            XCTAssertGreaterThan(image.size.height, 60, "Rangée écrasée")
            try XCTUnwrap(image.pngData()).write(to: output.appendingPathComponent("\(name).png"))
        }
    }

    private func neighbours(_ count: Int) -> [RadioLogCandidate] {
        (0..<count).map { index in
            RadioLogCandidate(id: "c\(index)", siteId: "\(1_000_000 + index)", latitude: 48.86, longitude: 2.34,
                              operators: ["SFR"], technologies: ["4G"], address: "Rue \(index)",
                              distanceMeters: 17 * (index + 1), confidenceScore: nil, isServerHypothesis: index == 0)
        }
    }

    /// Sans anneaux, la feuille listait toutes les antennes de la zone (250 en plein Paris)
    /// avant « Choisir sur la carte » (audit QA iOS, IOS-099) : dix, puis « Voir N autres ».
    func testALongCandidateListShowsTenThenTheRest() {
        let all = neighbours(250)
        let first = RadioLogCandidateCard.split(all, selectedId: nil, expanded: false)
        XCTAssertEqual(first.shownIds, (0..<10).map { "c\($0)" }, "la piste du serveur en tête, puis les plus proches")
        XCTAssertEqual(first.hidden, 240)
        let picked = RadioLogCandidateCard.split(all, selectedId: "c50", expanded: false)
        XCTAssertEqual(picked.shownIds.last, "c50", "le choix en cours reste visible")
        XCTAssertEqual(picked.hidden, 239)
        XCTAssertEqual(RadioLogCandidateCard.split(all, selectedId: nil, expanded: true).hidden, 0)
        XCTAssertEqual(RadioLogCandidateCard.split(neighbours(10), selectedId: nil, expanded: false).hidden, 0)
        XCTAssertEqual(RadioLogCandidateCard.split(all, selectedId: "absent", expanded: false).shownIds.count, 10)
    }

    /// La carte rendue avec 250 voisines garde le choix sur la carte à portée de pouce.
    func testALongCandidateListKeepsTheCardShort() throws {
        let content = RadioLogCandidateCard(
            candidates: neighbours(250), selectedId: "c0", mapLabel: "Choisir une autre antenne sur la carte",
            onSelect: { _ in }, onOpenMap: {}
        )
        .frame(width: 390)
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(width: 390, height: nil)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.uiImage)
        XCTAssertLessThan(image.size.height, 1_500, "dix antennes, « Voir 240 autres antennes » et la carte")
    }

    /// Lot 2 de la refonte Logs : candidats numérotés de la file, « Proposé » et
    /// « Le plus proche », rendus en français et en anglais.
    func testChainCandidatesRenderNumberedWithTheirEvidence() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let output = repository.appendingPathComponent("build/qa/radio-logs-chain")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let candidates = [
            RadioLogCandidate(id: "a", siteId: "0381522", latitude: 45.2, longitude: 5.7, operators: ["ORANGE"],
                              technologies: ["4G"], address: "Chemin des Buissières, Le Fontanil", distanceMeters: 640,
                              confidenceScore: nil, isServerHypothesis: true),
            RadioLogCandidate(id: "b", siteId: "0381209", latitude: 45.21, longitude: 5.71, operators: ["ORANGE"],
                              technologies: ["4G"], address: "Rue de la Gare, Saint-Égrève", distanceMeters: 240,
                              confidenceScore: nil, isServerHypothesis: false),
        ]
        for (name, locale) in [("fr", Locale(identifier: "fr_FR")), ("en", Locale(identifier: "en_US"))] {
            let content = RadioLogCandidateCard(
                candidates: candidates, selectedId: "a", mapLabel: "Aucun de ceux-là ? Choisir sur la carte",
                numbered: true, onSelect: { _ in }, onOpenMap: {}
            )
            .padding(16)
            .frame(width: 390)
            .background(SQColor.bg)
            .environment(\.locale, locale)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertGreaterThan(image.size.height, 150)
            try XCTUnwrap(image.pngData()).write(to: output.appendingPathComponent("candidates-\(name).png"))
        }
    }
}
