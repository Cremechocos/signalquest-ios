import Foundation

/// Couches lourdes de la carte que `refreshMapRender` reconstruit.
struct MapRenderLayers: OptionSet, Sendable {
    let rawValue: Int
    static let annotations = MapRenderLayers(rawValue: 1 << 0)
    static let coverage = MapRenderLayers(rawValue: 1 << 1)
    static let speedtests = MapRenderLayers(rawValue: 1 << 2)
    static let all: MapRenderLayers = [.annotations, .coverage, .speedtests]
}

/// Regroupe les publications de données qui se suivent (antennes, sites ajoutés,
/// pannes… arrivent l'une après l'autre) : la première reconstruit tout de suite, les
/// suivantes, tant que la fenêtre est ouverte, ne font qu'une reconstruction à sa fin.
/// Machine à états pure : le minuteur est celui de la vue.
struct MapRenderCoalescer {
    private(set) var pending: MapRenderLayers = []
    private(set) var isWindowOpen = false

    /// Couches à reconstruire maintenant, ou `nil` si la demande attend la fin de la fenêtre.
    mutating func request(_ layers: MapRenderLayers) -> MapRenderLayers? {
        guard !layers.isEmpty else { return nil }
        if isWindowOpen {
            pending.formUnion(layers)
            return nil
        }
        isWindowOpen = true
        return layers
    }

    /// Fin de fenêtre : les couches demandées entre-temps, ou `nil` (la fenêtre se ferme).
    mutating func windowElapsed() -> MapRenderLayers? {
        guard !pending.isEmpty else {
            isWindowOpen = false
            return nil
        }
        defer { pending = [] }
        return pending
    }
}
