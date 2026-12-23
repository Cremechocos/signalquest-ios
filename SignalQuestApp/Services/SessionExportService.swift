import Foundation

/// L34 : le réglage « cacher le début et la fin de mes trajets » (TRIP-ENDPOINT-MASK v1 §1), relu
/// au moment d'exporter un trajet.
protocol SessionExportPrivacyReading: Sendable {
    /// `nil` : réglage illisible (réseau, délai, réponse mal formée). Rien n'est alors exporté,
    /// jamais un fichier complet par défaut (échec fermé, comme sur le site).
    func hideTripEndpoints() async -> Bool?
}

struct SessionExportPrivacyReader: SessionExportPrivacyReading {
    let api: APIClient

    /// Délai de la lecture, celui du site.
    static let deadline: Duration = .seconds(15)

    func hideTripEndpoints() async -> Bool? {
        struct Response: Decodable {
            struct Settings: Decodable { let hideTripEndpoints: Bool? }
            let settings: Settings?
        }
        let endpoint = APIEndpoint(path: "/api/social/privacy",
                                   query: [URLQueryItem(name: "include", value: "trips")],
                                   responseDeadline: Self.deadline)
        // Une valeur qui n'est pas un booléen fait échouer le décodage : `nil`, donc rien d'exporté.
        guard let response = try? await api.request(endpoint, as: Response.self) else { return nil }
        return response.settings?.hideTripEndpoints
    }
}

/// Le fichier d'un export de trajet, fait sur le téléphone.
struct SessionExportFile: Equatable, Sendable {
    let fileName: String
    let contents: String

    /// Les textes du fichier, déjà traduits (notes d'en-tête, titres des colonnes, libellé d'une SIM).
    struct Texts: Sendable {
        var notes: @Sendable (_ name: String, _ exportedAt: String, _ trimmed: Bool) -> [String]
        var header: [SessionExport.Column: String]
        var simLabel: @Sendable (Int) -> String
        /// Piste (GPX) des points sans SIM identifiée, d'un trajet à plusieurs SIM.
        var noSimLabel: String
        /// Dite dans le fichier quand de tels points y sont.
        var noSimNote: String
    }

    static func make(sessionId: String, name: String, points: [SessionExportPoint], hideTripEndpoints: Bool,
                     format: SessionExport.Format, context: SessionExport.Context, texts: Texts,
                     exportedAt: Date) -> SessionExportFile {
        let kept = SessionExport.exportablePoints(points, hideTripEndpoints: hideTripEndpoints)
        var notes = texts.notes(name, SQExportCSV.isoUTC(exportedAt), kept.trimmed)
        if SessionExport.hasPointsWithoutSim(kept.points) { notes.append(texts.noSimNote) }
        let contents: String
        switch format {
        case .csv:
            contents = SessionExport.csv(kept.points, context: context, notes: notes, header: texts.header)
        case .gpx:
            contents = SessionExport.gpx(kept.points, context: context, name: name, description: notes.joined(separator: " "),
                                         simLabel: texts.simLabel, noSimLabel: texts.noSimLabel, exportedAt: exportedAt)
        }
        return SessionExportFile(fileName: SQExportCSV.sessionFileName(sessionId: sessionId, format: format, date: exportedAt),
                                 contents: contents)
    }

    /// Écrit le fichier dans un dossier à lui (le nom reste lisible dans la feuille de partage).
    func write(in directory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let folder = directory.appendingPathComponent("signalquest-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName)
        try Data(contents.utf8).write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    /// Retire le fichier et son dossier.
    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

extension SessionExportFile.Texts {
    /// Les textes de l'app, dans sa langue.
    static var localized: SessionExportFile.Texts {
        SessionExportFile.Texts(
            notes: { name, date, trimmed in
                var notes = [
                    String(localized: "SignalQuest · trajet « \(name) » · exporté le \(date)"),
                    String(localized: "Mesures de ton téléphone, enregistrées avec SignalQuest."),
                    String(localized: "Heures en UTC, positions WGS 84 ; RSRP et RSSI en dBm, RSRQ et SINR en dB ; une cellule vide est une mesure absente."),
                ]
                if trimmed {
                    notes.append(String(localized: "Début et fin du trajet retirés (500 m), selon ton réglage de confidentialité."))
                }
                return notes
            },
            header: [
                .time: String(localized: "Heure (UTC)"),
                .latitude: String(localized: "Latitude"),
                .longitude: String(localized: "Longitude"),
                .accuracy: String(localized: "Précision (m)"),
                .technology: String(localized: "Technologie"),
                .rsrp: String(localized: "RSRP (dBm)"),
                .rsrq: String(localized: "RSRQ (dB)"),
                .sinr: String(localized: "SINR (dB)"),
                .rssi: String(localized: "RSSI (dBm)"),
                .operator: String(localized: "Opérateur"),
                .mcc: "MCC",
                .mnc: "MNC",
                .node: "eNB/gNB",
                .cell: String(localized: "Cellule"),
                .pci: "PCI",
                .channel: "EARFCN/NR-ARFCN",
                .band: String(localized: "Bande"),
                .sim: "SIM",
            ],
            simLabel: { String(localized: "SIM \($0)") },
            noSimLabel: String(localized: "Sans SIM identifiée"),
            noSimNote: String(localized: "Certains points n’ont pas de SIM identifiée : ils n’ont pas de numéro de SIM dans ce fichier.")
        )
    }
}
