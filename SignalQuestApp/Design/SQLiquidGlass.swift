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

enum SQSurfaceRole { case page, card, navigation, command, field, sheet }
enum SQPresentationContext { case page, sheet, subpage, drawer, fullScreen }

/// L’option reste mémorisée si la personne demande temporairement plus de contraste.
struct SQAppearance: Equatable {
    let usesGlass: Bool
    let oled: Bool
    let highContrast: Bool

    init(stored: Bool = false, oled: Bool = false, field: Bool = false,
         reduceTransparency: Bool = false, increasedContrast: Bool = false) {
        self.oled = oled
        highContrast = field || increasedContrast
        usesGlass = SQLiquidGlass.isActive(stored: stored) && !reduceTransparency && !highContrast
    }

    func glass(_ role: SQSurfaceRole, in context: SQPresentationContext) -> Bool {
        guard usesGlass else { return false }
        switch role {
        case .page, .card: return false
        case .navigation, .sheet: return true
        case .command, .field: return context == .page || context == .fullScreen
        }
    }

    func usesPageGradient(in context: SQPresentationContext, scheme: ColorScheme) -> Bool {
        usesGlass && (context == .page || context == .fullScreen) && !(oled && scheme == .dark)
    }
}

private struct SQAppearanceKey: EnvironmentKey {
    static let defaultValue = SQAppearance()
}

private struct SQPresentationKey: EnvironmentKey {
    static let defaultValue = SQPresentationContext.page
}

private struct SQSharedPageBackgroundKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var sqAppearance: SQAppearance {
        get { self[SQAppearanceKey.self] }
        set { self[SQAppearanceKey.self] = newValue }
    }
    var sqPresentation: SQPresentationContext {
        get { self[SQPresentationKey.self] }
        set { self[SQPresentationKey.self] = newValue }
    }
    var sqUsesLiquidGlass: Bool { sqAppearance.usesGlass }
    var sqSharedPageBackground: Bool {
        get { self[SQSharedPageBackgroundKey.self] }
        set { self[SQSharedPageBackgroundKey.self] = newValue }
    }
    var sqInSheet: Bool { sqPresentation == .sheet || sqPresentation == .subpage }
    var sqGlassCommands: Bool { sqAppearance.glass(.command, in: sqPresentation) }
}

/// Le fond principal d’une page peut déjà couvrir la barre et son contenu.
/// Les aperçus et les surfaces secondaires gardent leur propre SQPageSurface.
struct SQPageBackground: View {
    @Environment(\.sqSharedPageBackground) private var shared

    var body: some View {
        if shared { Color.clear } else { SQPageSurface().ignoresSafeArea() }
    }
}

struct SQPageSurface: View {
    var fallback: Color = SQColor.bg
    @Environment(\.sqAppearance) private var appearance
    @Environment(\.sqPresentation) private var context
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if appearance.usesGlass && (context == .sheet || context == .subpage || context == .drawer) {
            Color.clear
        } else if appearance.usesPageGradient(in: context, scheme: scheme) {
            LinearGradient(colors: Self.gradientColors, startPoint: .topLeading, endPoint: .bottomTrailing)
        } else {
            fallback
        }
    }

    static var gradientColors: [Color] { [SQColor.surface, SQColor.bg, SQColor.fill] }
}

/// Fond d'une barre posée à côté d'un défilement, jamais par-dessus (en-tête et champ d'une
/// conversation) : le papier en Halo ; en Liquid Glass, rien, le dégradé de la page continue. Un papier
/// uni y dessinait une marche au bord de la bande de l'heure, sur l'iPhone Duo.
struct SQPageBarFill: View {
    @Environment(\.sqAppearance) private var appearance
    @Environment(\.sqPresentation) private var context
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        appearance.usesPageGradient(in: context, scheme: scheme) ? Color.clear : SQColor.bg
    }
}

/// Haut du fond de page sous un en-tête épinglé au-dessus d'un défilement : la tranche du même
/// dégradé que la page, calé sur toute la hauteur de celle-ci. Un papier uni y dessinait une bande
/// d'une autre teinte en Liquid Glass (en-tête de Communauté, retour d'Alexandre du 20/12). À poser
/// en haut de la page, zone sûre du haut ignorée ; sans dégradé, c'est le fond de page habituel.
struct SQPageSurfaceTop: View {
    /// Hauteur de la page entière, zones sûres comprises : celle sur laquelle court le dégradé.
    let pageHeight: CGFloat
    @Environment(\.sqAppearance) private var appearance
    @Environment(\.sqPresentation) private var context
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if pageHeight > 0, appearance.usesPageGradient(in: context, scheme: scheme) {
            GeometryReader { band in
                // Même départ (coin haut gauche) et même arrivée (coin bas droit de la page) que le
                // dégradé de la page, exprimés dans le repère de la bande.
                LinearGradient(colors: SQPageSurface.gradientColors, startPoint: .topLeading,
                               endPoint: UnitPoint(x: 1, y: pageHeight / max(band.size.height, 1)))
            }
        } else {
            SQPageSurface()
        }
    }
}

/// Seuls des groupes de commandes sans état local sont regroupés.
struct SQGlassGroup: ViewModifier {
    @Environment(\.sqGlassCommands) private var usesGlass

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *), usesGlass {
            GlassEffectContainer(spacing: SQSpace.xs) { content }
        } else {
            content
        }
    }
}

/// Fond de « ton espace » : celui d'une page, papier en Halo, dégradé discret en Liquid Glass (un
/// papier uni paraissait plus sombre qu'elle en thème sombre). Jamais de verre, même pour le panneau
/// latéral (iPad, iPhone Duo déplié) : le fond uni de sa pile de navigation le cachait sous une bande
/// grise, et sans lui une carte noire de la page rendait la liste difficile à lire (essais du 26/12).
struct SQDrawerSurface: View {
    var body: some View {
        SQPageSurface().environment(\.sqPresentation, .page)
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
    @Environment(\.sqGlassCommands) private var usesGlass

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
    @Environment(\.sqGlassCommands) private var usesGlass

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
            content.background {
                Capsule().fill(.clear).glassEffect(.regular.interactive(), in: Capsule())
            }
        } else {
            content
        }
    }
}

/// Second plan de verre placé derrière les symboles, sans découper la loupe
/// quand elle dépasse de la capsule. Aucun matériau ajouté au thème Halo.
struct SQGlassDockSelection: View {
    @Environment(\.sqUsesLiquidGlass) private var usesGlass
    @Environment(\.colorScheme) private var scheme
    let active: Bool

    var body: some View {
        if #available(iOS 26.0, *), usesGlass {
            // Le centre clair porte le glyphe noir aussi en mode sombre.
            let tint = Color.white.opacity(scheme == .dark ? 0.70 : 0.18)
            Capsule()
                .fill(LinearGradient(colors: [.white.opacity(0.44), tint, .black.opacity(0.05)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .glassEffect(.regular.tint(tint), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.99), .white.opacity(0.3),
                                               .black.opacity(0.15), .white.opacity(0.9)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1.4
                    )
                }
                .shadow(color: .black.opacity(active ? 0.18 : 0.09), radius: active ? 7 : 3, y: 3)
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
    @Environment(\.sqGlassCommands) private var usesGlass

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), usesGlass, glassWhenEnabled {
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
    @Environment(\.sqGlassCommands) private var usesGlass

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
    @Environment(\.sqGlassCommands) private var usesGlass

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), usesGlass {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content.sqCardBackground(cornerRadius: cornerRadius)
        }
    }
}

/// Un UIHostingController crée une nouvelle racine et n’hérite pas des
/// préférences de la fenêtre SwiftUI qui l’a présenté.
struct SQHostedAppearance: ViewModifier {
    let presentation: SQPresentationContext
    @AppStorage(SQLiquidGlass.storageKey) private var glass = false
    @AppStorage(SQFieldMode.storageKey) private var field = false
    @AppStorage(SQOledPalette.storageKey) private var oled = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .environment(\.legibilityWeight, field ? .bold : nil)
            .controlSize(field ? .large : .regular)
            .toggleStyle(SQToggleStyle())
            .modifier(SQAppearanceRepaint(fieldMode: field, pureBlack: oled))
            .environment(\.sqPresentation, presentation)
            .environment(\.sqAppearance, SQAppearance(stored: glass, oled: oled, field: field,
                                                       reduceTransparency: reduceTransparency,
                                                       increasedContrast: contrast == .increased))
    }
}
