import SwiftUI

/// Seul fichier de l'app qui appelle `glassEffect`, toujours derrière `sqUsesLiquidGlass`
/// (accord avec la session UI du 16/12 : le mode Halo reste garanti sans flou).
///
/// Réglage « Liquid Glass » (lot 4 de la refonte de la navigation, décision d'Alexandre du 16/12) :
/// sur iOS 26 et plus, la barre, les boutons ronds, les pilules, la carte des actions rapides et
/// les feuilles passent au verre d'iOS. Désactivé, l'app reste Halo, opaque. Activé, la règle
/// « zéro flou » du lot UI 2 ne s'applique pas : l'app est en Liquid Glass entier (précision
/// d'Alexandre du 16/12). Les textes longs restent sur leurs cartes opaques.
enum SQLiquidGlass {
    static let storageKey = "sq_liquidGlass_enabled"

    /// Le verre d'iOS n'existe qu'à partir d'iOS 26 : avant, le réglage ne s'affiche pas.
    static var isSupported: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    static func isActive(stored: Bool) -> Bool { isSupported && stored }
}

private struct SQUsesLiquidGlassKey: EnvironmentKey {
    static let defaultValue = false
}

private struct SQInSheetKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Posé à la racine depuis le réglage : les composants le lisent pour choisir verre ou Halo,
    /// et se redessinent dès qu'il change.
    var sqUsesLiquidGlass: Bool {
        get { self[SQUsesLiquidGlassKey.self] }
        set { self[SQUsesLiquidGlassKey.self] = newValue }
    }

    /// Vrai dans le contenu d'une feuille (`sqSheet`, `SQFittedSheet`) : en Liquid Glass, le fond
    /// papier s'y efface pour laisser voir le verre de la feuille ; les pages gardent le leur.
    var sqInSheet: Bool {
        get { self[SQInSheetKey.self] }
        set { self[SQInSheetKey.self] = newValue }
    }
}

/// Fond d'un bouton, d'une capsule ou d'une petite carte : le verre d'iOS avec le réglage,
/// sinon la surface Halo (et son ombre douce quand on la demande).
struct SQGlassSurface<S: InsettableShape>: ViewModifier {
    let fallback: Color
    let shape: S
    var interactive = false
    var softShadow = false
    /// Teinte du verre (un état « ouvert » qui se lisait par le fond Halo plus foncé).
    var glassTint: Color?
    @Environment(\.sqUsesLiquidGlass) private var usesGlass

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), usesGlass {
            let glass: Glass = glassTint.map { Glass.regular.tint($0) } ?? .regular
            content.glassEffect(interactive ? glass.interactive() : glass, in: shape)
        } else if softShadow {
            content.sqSurface(fallback, in: shape).sqShadowSoft()
        } else {
            content.sqSurface(fallback, in: shape)
        }
    }
}

extension View {
    nonisolated func sqGlassSurface<S: InsettableShape>(_ fallback: Color, in shape: S, interactive: Bool = false,
                                            softShadow: Bool = false, glassTint: Color? = nil) -> some View {
        modifier(SQGlassSurface(fallback: fallback, shape: shape, interactive: interactive, softShadow: softShadow,
                                glassTint: glassTint))
    }

    /// Ombre d'une surface posée par `sqGlassSurface` : en Halo, l'ombre carte (ou douce) ; en
    /// Liquid Glass, aucune, le verre a la sienne (une ombre sur du verre translucide ombrait
    /// aussi les textes posés dessus). Une valeur, pas deux branches : basculer le réglage ne
    /// recrée pas le contrôle.
    nonisolated func sqHaloShadowCard() -> some View {
        modifier(SQHaloShadow(soft: false))
    }

    nonisolated func sqHaloShadowSoft() -> some View {
        modifier(SQHaloShadow(soft: true))
    }
}

private struct SQHaloShadow: ViewModifier {
    let soft: Bool
    @Environment(\.sqUsesLiquidGlass) private var usesGlass

    func body(content: Content) -> some View {
        let color = soft ? SQColor.shadowSoft : SQColor.shadowCard
        content.shadow(color: usesGlass ? .clear : color, radius: soft ? 4 : 9, x: 0, y: soft ? 2 : 4)
    }
}

/// Liquid Glass (lot 4) : une rangée (les icônes de la barre) dans une capsule de verre interactive,
/// comme la barre d'iOS 26. Rien sans le réglage.
struct SQGlassRowCapsule: ViewModifier {
    @Environment(\.sqUsesLiquidGlass) private var usesGlass

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), usesGlass {
            content
                .padding(.horizontal, SQSpace.xs)
                .glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
        }
    }
}

/// Fond d'un contrôle (bouton, puce, champ, piste) : en Liquid Glass, un verre, teinté pour un
/// aplat plein (bouton principal à l'encre, puce choisie) ; sinon le fond Halo et son filet.
/// `glassWhenEnabled` à faux : le fond Halo reste (bouton fantôme, sans fond à vitrer).
/// Dans une feuille (déjà en verre), le fond Halo reste aussi : pas de verre dans le verre.
struct SQGlassFill<S: InsettableShape>: ViewModifier {
    let fallback: AnyShapeStyle
    var tint: Color?
    var outline: Color?
    let shape: S
    var interactive = true
    var glassWhenEnabled = true
    @Environment(\.sqUsesLiquidGlass) private var usesGlass
    @Environment(\.sqInSheet) private var inSheet

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), usesGlass, glassWhenEnabled, !inSheet {
            let glass: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
            content.glassEffect(interactive ? glass.interactive() : glass, in: shape)
        } else {
            content
                .background(fallback, in: shape)
                .overlay {
                    if let outline {
                        shape.strokeBorder(outline, lineWidth: 1).allowsHitTesting(false)
                    }
                }
        }
    }
}

extension View {
    nonisolated func sqGlassFill<S: InsettableShape>(_ fallback: some ShapeStyle, tint: Color? = nil, outline: Color? = nil,
                                         in shape: S, interactive: Bool = true,
                                         glassWhenEnabled: Bool = true) -> some View {
        modifier(SQGlassFill(fallback: AnyShapeStyle(fallback), tint: tint, outline: outline, shape: shape,
                             interactive: interactive, glassWhenEnabled: glassWhenEnabled))
    }
}

/// Fond posé en `background` (contrôles de la carte, du Drive Test, de la visionneuse) : du verre en
/// Liquid Glass, sinon la surface opaque et son liseré « Noir intense ».
struct SQGlassBackdrop<S: InsettableShape>: View {
    let shape: S
    @Environment(\.sqUsesLiquidGlass) private var usesGlass

    var body: some View {
        if #available(iOS 26.0, *), usesGlass {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            shape
                .fill(SQColor.surface)
                .overlay { shape.strokeBorder(SQOledPalette.cardStroke, lineWidth: 1) }
        }
    }
}

/// Carte flottante (message passager posé sur la carte) : du verre en Liquid Glass, sinon la carte
/// Halo et son ombre.
struct SQGlassCardBackground: ViewModifier {
    var cornerRadius: CGFloat = SQRadius.xl
    @Environment(\.sqUsesLiquidGlass) private var usesGlass

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), usesGlass {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content.sqCardBackground(cornerRadius: cornerRadius)
        }
    }
}
