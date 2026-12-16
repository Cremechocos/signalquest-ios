import Foundation

/// L34 : un tableur exporté, à la convention des exports du site (`apps/web/lib/exports/csv-file.ts`) :
/// BOM UTF-8 (Excel lit alors le fichier en UTF-8), séparateur « ; », fins de ligne CRLF, nombres
/// bruts (un RSRP de -94 reste -94), textes protégés contre l'injection de formule. Les notes
/// (source, licence, ce que le fichier ne contient pas) passent en tête, « # … », une par cellule.
enum SQExportCSV {
    /// Une cellule : un nombre n'est jamais du texte, une valeur absente est une cellule vide.
    enum Cell: Equatable, Sendable {
        case text(String)
        case number(Double)
        case empty

        init(_ text: String?) { self = text.map(Cell.text) ?? .empty }
        init(_ number: Double?) { self = number.map(Cell.number) ?? .empty }
        init(_ number: Int?) { self = number.map { Cell.number(Double($0)) } ?? .empty }
    }

    /// Écrit par son code, jamais en caractère invisible dans la source.
    static let bom = "\u{FEFF}"

    /// Un texte qui commence par `= + - @`, une tabulation ou un retour chariot est neutralisé par
    /// une apostrophe ; un texte qui porte `;`, `"` ou un saut de ligne est encadré, guillemets doublés.
    static func cell(_ value: Cell) -> String {
        switch value {
        case .empty:
            return ""
        case .number(let number):
            return Self.number(number)
        case .text(let text):
            let formulaStarts: Set<Unicode.Scalar> = ["=", "+", "-", "@", "\t", "\r"]
            let safe = text.unicodeScalars.first.map(formulaStarts.contains) == true ? "'" + text : text
            guard safe.contains(where: { $0 == "\"" || $0 == ";" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) else { return safe }
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
    }

    static func file(notes: [String], header: [String], rows: [[Cell]]) -> String {
        var lines = notes.map { cell(.text("# \($0)")) }
        lines.append(header.map { cell(.text($0)) }.joined(separator: ";"))
        lines.append(contentsOf: rows.map { row in row.map(cell).joined(separator: ";") })
        return bom + lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Un nombre écrit comme le site l'écrit (`String(number)` en JavaScript) : un entier sans
    /// décimale, sinon la plus courte écriture qui relit la même valeur. Non fini : cellule vide.
    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return "\(value)"
    }

    /// Une coordonnée à 6 décimales (environ 10 cm) ; `nil` si elle n'en est pas une. Arrondi de
    /// `Math.round` : la moitié monte, même en négatif.
    static func coordinate(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return (value * 1e6 + 0.5).rounded(.down) / 1e6
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// Un horodatage ISO 8601 en UTC, les millisecondes seulement quand elles ne sont pas nulles
    /// (« 2026-12-14T07:12:04Z », « 2026-12-14T07:12:04.250Z »).
    static func isoUTC(_ date: Date) -> String {
        let milliseconds = Int64((date.timeIntervalSince1970 * 1000).rounded())
        let fraction = ((milliseconds % 1000) + 1000) % 1000
        let seconds = Date(timeIntervalSince1970: TimeInterval((milliseconds - fraction) / 1000))
        let c = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: seconds)
        var text = String(format: "%04d-%02d-%02dT%02d:%02d:%02d",
                          c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        if fraction != 0 { text += String(format: ".%03d", Int(fraction)) }
        return text + "Z"
    }

    /// Le jour d'un export, en UTC (AAAA-MM-JJ), pour le nom du fichier.
    static func exportDay(_ date: Date) -> String { String(isoUTC(date).prefix(10)) }

    /// Les noms de fichier ne portent ni nom ni pseudo du membre : seulement de l'ASCII sûr.
    private static func asciiSlug(_ value: String, fallback: String) -> String {
        var kept = String.UnicodeScalarView()
        kept.append(contentsOf: value.unicodeScalars.filter { $0.isASCII && CharacterSet.alphanumerics.contains($0) })
        let slug = String(String(kept).suffix(8)).lowercased()
        return slug.isEmpty ? fallback : slug
    }

    static func sessionFileName(sessionId: String, format: SessionExport.Format, date: Date) -> String {
        "signalquest-session-\(asciiSlug(sessionId, fallback: "trajet"))-\(exportDay(date)).\(format.rawValue)"
    }

    static func visibleSitesFileName(date: Date) -> String {
        "signalquest-supports-\(exportDay(date)).csv"
    }
}
