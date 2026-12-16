import Foundation

/// L34 (I-08) : « Exporter les supports de la vue (CSV) », porté de
/// `apps/web/lib/exports/visible-sites-export.ts`. Le fichier reprend les supports que la carte a
/// DÉJÀ chargés et dessinés un par un dans la vue, du plus proche au plus loin du centre : aucune
/// requête, ni tuile, ni page de plus (SCRAPE-2). Les pastilles regroupées n'y sont pas, et
/// l'en-tête le dit.
enum VisibleSitesExport {
    enum Column: String, CaseIterable, Sendable {
        case support, latitude, longitude, operators, technology, height, distance, source, id
    }

    /// La provenance d'un support : l'ANFR (France, DROM), l'ISED (Canada), un autre registre
    /// officiel (Belgique, Suisse : son autorité, telle que le registre des marchés la nomme), ou la
    /// communauté.
    enum Source: Hashable, Sendable {
        case anfr
        case ised
        case official(authority: String)
        case community
    }

    /// Le résultat d'un export demandé depuis la feuille Calques.
    enum Outcome: Equatable, Sendable {
        case file(URL)
        /// Aucun support dessiné un par un dans la vue (dézoomé : tout est en pastilles).
        case nothingDrawn
        case failed
    }

    struct Site: Equatable, Sendable {
        var latitude: Double
        var longitude: Double
        /// Distance au centre de la vue, en mètres.
        var meters: Double
        var address: String?
        /// Noms affichés des opérateurs.
        var operators: [String]
        var technology: String?
        var height: Double?
        var source: Source
        /// L'identifiant public du support (numéro ANFR, identifiant du registre) ; jamais celui
        /// d'un site de la communauté.
        var id: String?
    }

    /// La source officielle d'un marché ; `nil` pour un marché sans registre officiel.
    static func officialSource(market: String, authority: String?) -> Source? {
        switch market.uppercased() {
        case "FR", "DROM": return .anfr
        case "CA": return .ised
        default:
            guard let authority = authority?.trimmingCharacters(in: .whitespacesAndNewlines), !authority.isEmpty else { return nil }
            return .official(authority: authority)
        }
    }

    /// Une ligne par support. Un site de la communauté ne sort qu'avec sa mesure (position,
    /// opérateurs, technologie, distance, source) : ni nom, ni adresse, ni hauteur, ni identifiant,
    /// rien de ce qu'un membre a saisi.
    static func rows(_ sites: [Site], sourceLabel: (Source) -> String) -> [[SQExportCSV.Cell]] {
        sites.map { site in
            let community = site.source == .community
            let address = site.address?.trimmingCharacters(in: .whitespacesAndNewlines)
            return [
                .init(community || address?.isEmpty != false ? nil : address),
                .init(SQExportCSV.coordinate(site.latitude)),
                .init(SQExportCSV.coordinate(site.longitude)),
                .init(site.operators.isEmpty ? nil : site.operators.joined(separator: ", ")),
                .init(site.technology),
                .init(community ? nil : site.height),
                .init((site.meters + 0.5).rounded(.down)),
                .init(sourceLabel(site.source)),
                .init(community ? nil : site.id),
            ]
        }
    }

    static func csv(_ sites: [Site], notes: [String], header: [Column: String], sourceLabel: (Source) -> String) -> String {
        SQExportCSV.file(notes: notes, header: Column.allCases.map { header[$0] ?? $0.rawValue },
                         rows: rows(sites, sourceLabel: sourceLabel))
    }

    /// Les sources présentes dans le fichier, dans l'ordre des notes : seules leurs mentions de
    /// licence vont dans l'en-tête.
    static func presentSources(_ sites: [Site]) -> [Source] {
        var seen = Set<Source>()
        return sites.map(\.source).filter { seen.insert($0).inserted }
    }

    /// Ce qui entre dans le fichier : les supports dessinés dans les bornes de la vue, du plus proche
    /// au plus loin du centre (à distance égale, l'ordre reçu).
    static func ordered(_ sites: [Site]) -> [Site] {
        sites.enumerated().sorted { left, right in
            left.element.meters != right.element.meters ? left.element.meters < right.element.meters : left.offset < right.offset
        }.map(\.element)
    }
}

extension VisibleSitesExport {
    /// Les notes d'en-tête, dans l'ordre du site : titre, unités, puis la mention de chaque source
    /// présente (ANFR, ISED, autre registre officiel, communauté), puis les pastilles laissées dehors.
    /// La date du jeu servi n'y est pas : l'app ne la connaît pas avec certitude.
    static func localizedNotes(count: Int, exportedAt: Date, sources: Set<Source>, grouped: Int) -> [String] {
        var notes = [
            String(localized: "SignalQuest · \(count) supports de la vue · \(SQExportCSV.isoUTC(exportedAt))"),
            String(localized: "Positions WGS 84 ; distance en mètres depuis le centre de la vue."),
        ]
        // Les noms de licence et la mention d'attribution de l'ISED sont des textes officiels : ils ne
        // passent pas par les variantes d'orthographe du catalogue.
        if sources.contains(.anfr) { notes.append(String(localized: "Supports officiels : ANFR, \(anfrLicence).")) }
        if sources.contains(.ised) {
            notes.append(String(localized: "Supports du Canada : ISED. \(isedAttribution(french: Self.appSpeaksFrench))"))
        }
        for case .official(let authority) in sources.sorted(by: { "\($0)" < "\($1)" }) {
            notes.append(String(localized: "Supports officiels : \(authority)."))
        }
        if sources.contains(.community) {
            notes.append(String(localized: "Contributions des membres de Signal Quest, partagées dans l’intérêt général selon les CGU ; toute tentative de ré-identification est interdite."))
        }
        if grouped > 0 {
            notes.append(String(localized: "\(grouped) supports regroupés en pastilles ne sont pas dans le fichier : zoome pour les inclure."))
        }
        return notes
    }

    /// La licence de l'ANFR (Etalab), sous son nom officiel dans toutes les langues, comme le site.
    static let anfrLicence = "Licence Ouverte 2.0"

    /// La mention exigée par la Licence du gouvernement ouvert – Canada, dans sa version officielle.
    static func isedAttribution(french: Bool) -> String {
        french ? "Contient de l’information visée par la Licence du gouvernement ouvert – Canada."
            : "Contains information licensed under the Open Government Licence – Canada."
    }

    /// La langue dans laquelle l'app s'affiche.
    static var appSpeaksFrench: Bool { Bundle.main.preferredLocalizations.first?.hasPrefix("fr") ?? true }

    static var localizedHeader: [Column: String] {
        [
            .support: String(localized: "Adresse du support"),
            .latitude: String(localized: "Latitude"),
            .longitude: String(localized: "Longitude"),
            .operators: String(localized: "Opérateurs"),
            .technology: String(localized: "Technologie"),
            .height: String(localized: "Hauteur (m)"),
            .distance: String(localized: "Distance au centre (m)"),
            .source: String(localized: "Source"),
            .id: String(localized: "Identifiant"),
        ]
    }

    static func localizedSourceLabel(_ source: Source) -> String {
        switch source {
        case .anfr: return "ANFR"
        case .ised: return "ISED"
        case .official(let authority): return authority
        case .community: return String(localized: "Communauté SignalQuest")
        }
    }
}
