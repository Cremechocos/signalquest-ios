import Foundation

/// Un message posé sur la carte, au-dessus des commandes. Un seul est montré à la fois
/// (`MapMessageQueue`) ; le suivant apparaît quand on ferme celui-ci.
struct MapMessage: Identifiable, Equatable {
    /// Du plus grave au plus léger : l'ordre d'affichage.
    enum Severity: Int, Comparable {
        /// Résultat du dernier geste (« Site introuvable ») : il passe devant, puis s'efface.
        case confirmation
        case error
        case location
        case interrupted
        case info
        case tip

        static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    enum Action: Equatable {
        case retry, openSettings, recenter, clearFilters, zoomOut, tryZoneCompare, changeCountry, showCountryHere
    }

    enum Tone: Equatable { case warning, neutral, accent }

    let id: String
    let severity: Severity
    let icon: String
    let tone: Tone
    let title: String
    var detail: String? = nil
    var action: Action? = nil
    var actionTitle: String? = nil
}

enum MapMessageQueue {
    /// Messages à montrer : ceux que l'on n'a pas fermés, du plus grave au plus léger.
    /// À gravité égale, l'ordre d'arrivée est gardé.
    static func arranged(_ messages: [MapMessage], dismissed: Set<String>) -> [MapMessage] {
        messages.enumerated()
            .filter { !dismissed.contains($0.element.id) }
            .sorted { lhs, rhs in
                lhs.element.severity == rhs.element.severity
                    ? lhs.offset < rhs.offset
                    : lhs.element.severity < rhs.element.severity
            }
            .map(\.element)
    }

    /// Les messages fermés dont la cause a disparu sont oubliés : si elle revient, le message revient.
    static func prunedDismissals(_ dismissed: Set<String>, present: [MapMessage]) -> Set<String> {
        dismissed.intersection(present.map(\.id))
    }
}

/// Ce qui est vrai de la carte à cet instant, sans rien d'affiché.
struct MapStatusFacts {
    var hasLocationIssue = false
    var errorMessage: String?
    /// L'échec des amis a son propre petit message.
    var friendsPanelOwnsFailure = false
    var hasLimitMessages = false
    var viewportAdmitted = true
    var coverageNeedsOperator = false
    var isLoading = false
    var hasCurrentResponse = true
    var nothingShown = false
    var showsEmptyCellsNotice = false
    var onlyCommunitySiteLayerShown = false
}

/// Une cause réelle, une entrée, chacune avec sa propre condition : fermer un message laisse voir
/// les autres.
enum MapStatusCause: Equatable {
    case location, error, preparing, coverageNeedsOperator, emptyCells, empty, interrupted

    static func causes(_ facts: MapStatusFacts) -> [MapStatusCause] {
        var list: [MapStatusCause] = []
        if facts.hasLocationIssue { list.append(.location) }
        if facts.errorMessage != nil {
            if !facts.friendsPanelOwnsFailure { list.append(.error) }
            // Une réponse en échec n'est pas une carte vide : rien d'autre à dire.
            return list
        }
        // Le contrôle « Vue partielle » porte cet état et son explication.
        if facts.hasLimitMessages { return list }
        if !facts.viewportAdmitted { return list + [.preparing] }
        if facts.coverageNeedsOperator { list.append(.coverageNeedsOperator) }
        let emptyCells = facts.showsEmptyCellsNotice && (!facts.nothingShown || facts.onlyCommunitySiteLayerShown)
        if emptyCells { list.append(.emptyCells) }
        // « Rien à afficher » suppose une réponse reçue ; « interrompu », qu'il n'y en ait pas.
        if facts.nothingShown && facts.hasCurrentResponse && !emptyCells && !facts.coverageNeedsOperator { list.append(.empty) }
        if !facts.isLoading && !facts.hasCurrentResponse { list.append(.interrupted) }
        return list
    }
}
