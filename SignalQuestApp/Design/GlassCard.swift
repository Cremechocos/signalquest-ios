import SwiftUI

/// Fond des contrôles posés sur une carte (Drive Test, visionneuse photo de la
/// carte) : surface opaque avec le liseré « Noir intense », comme les contrôles
/// de la carte principale (`sqSurface`). Plus de verre dépoli (lot UI 2).
func sqMapGlassBackground<S: InsettableShape>(_ shape: S) -> some View {
    // Liquid Glass (lot 4) : du verre sur la carte ; sinon la surface opaque et son liseré.
    SQGlassBackdrop(shape: shape)
}

/// Élévation d'une carte : `card` pour les cartes de contenu, `rest` (ombre
/// repos) pour les rangées et les petites tuiles.
enum SQCardElevation {
    case card
    case rest
}

extension View {
    /// Fond de carte : surface, rayon continu, ombre carte. En « Noir intense »,
    /// carte et fond sont tous deux noirs et l'ombre s'efface : le liseré prend le
    /// relais, sans quoi les cartes se fondaient dans le fond (TRX-09, SOC-26).
    /// Hors OLED il est transparent : jamais ombre et bordure à la fois.
    func sqCardBackground(
        _ fill: Color = SQColor.surface,
        cornerRadius: CGFloat = SQRadius.xl,
        elevation: SQCardElevation = .card
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        // L'ombre est portée par la FORME du fond, pas par la carte : posée sur la carte entière,
        // SwiftUI la calculait pour chaque texte et chaque filet du contenu (≈ 360 rendus hors
        // écran par image en faisant défiler la fiche speedtest, iPhone du 24/11). Même dessin,
        // une seule ombre par carte.
        return background { shape.fill(fill).modifier(SQCardShadow(elevation: elevation)) }
            .overlay { SQReadingCardStroke(shape: shape) }
    }

    /// Fond plein posé directement (tuile, chip, pastille, bouton), sans ombre.
    /// En « Noir intense », `surface` et `surfaceMuted` sont noirs comme le fond :
    /// même liseré que `sqCardBackground`, sinon la forme disparaît. Hors OLED,
    /// identique à `background(fill, in: shape)`.
    nonisolated func sqSurface<S: InsettableShape>(_ fill: Color = SQColor.surface, in shape: S) -> some View {
        background(fill, in: shape)
            .overlay { shape.strokeBorder(SQOledPalette.cardStroke, lineWidth: 1).allowsHitTesting(false) }
    }

    /// Champ de saisie : fond tuile et filet de 1 pt dans les quatre modes. Le fond
    /// tuile a la couleur de la page ; sans le filet, un champ posé dessus disparaît.
    nonisolated func sqFieldSurface<S: InsettableShape>(in shape: S) -> some View {
        background(SQColor.surfaceMuted, in: shape)
            .overlay { shape.strokeBorder(SQOledPalette.fieldStroke, lineWidth: 1).allowsHitTesting(false) }
    }
}

private struct SQReadingCardStroke: View {
    let shape: RoundedRectangle
    @Environment(\.sqAppearance) private var appearance
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let fineLine = appearance.usesGlass && !(appearance.oled && scheme == .dark)
        shape.strokeBorder(fineLine ? SQColor.separator : SQOledPalette.cardStroke, lineWidth: fineLine ? 0.5 : 1)
            .allowsHitTesting(false)
    }
}

private struct SQCardShadow: ViewModifier {
    @Environment(\.sqUsesLiquidGlass) private var usesGlass
    let elevation: SQCardElevation

    @ViewBuilder
    func body(content: Content) -> some View {
        if usesGlass {
            content.sqShadowSoft()
        } else {
            switch elevation {
            case .card: content.sqShadowCard()
            case .rest: content.sqShadowSoft()
            }
        }
    }
}

/// Carte Halo : surface blanche posée sur le papier, 22 pt de coins, 14 pt de
/// marge, ombre douce, aucune bordure hors « Noir intense » et mode terrain.
/// (Nom historique conservé — c'était le conteneur « glass » d'une ancienne DA.)
struct GlassCard<Content: View>: View {
    private let cornerRadius: CGFloat
    private let padding: CGFloat
    private let content: Content

    init(
        cornerRadius: CGFloat = SQRadius.xl,
        padding: CGFloat = SQSpace.cardPadding,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .sqCardBackground(cornerRadius: cornerRadius)
    }
}

/// Bouton pilule Halo (planche P2-33, « Boutons et liens ») ; nom historique conservé.
/// - `primary` : pilule d'encre, l'action principale de l'écran (une seule).
/// - `secondary` : fond carte et filet ; `ghost` : sans fond, encre secondaire.
/// - `destructive` : fond carte, filet et texte rouge, pour supprimer depuis une page ;
///   `destructiveFill` (rouge plein) ne sert que dans la confirmation d'un geste
///   irréversible.
/// - `glass` sur une photo ou une vidéo ; `inverse` sur un bandeau d'encre.
/// - `accent` est conservé pour l'API : Halo ne remplit jamais un bouton de carmin,
///   il se dessine donc comme `primary`.
struct GradientButton: View {
    enum Style { case primary, secondary, ghost, accent, destructive, destructiveFill, glass, inverse }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    let title: String
    let systemImage: String?
    let isBusy: Bool
    let style: Style
    let allowsMultiline: Bool
    let action: () -> Void
    /// Titre composé à l'exécution (nom de conversation, numéro) : affiché tel quel.
    private var isVerbatim = false

    init(
        _ title: String,
        systemImage: String? = nil,
        isBusy: Bool = false,
        style: Style = .primary,
        allowsMultiline: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isBusy = isBusy
        self.style = style
        self.allowsMultiline = allowsMultiline
        self.action = action
    }

    /// Titre dynamique : jamais cherché dans le catalogue ni interprété (Markdown, `%`).
    init(
        verbatim title: String,
        systemImage: String? = nil,
        isBusy: Bool = false,
        style: Style = .primary,
        allowsMultiline: Bool = false,
        action: @escaping () -> Void
    ) {
        self.init(title, systemImage: systemImage, isBusy: isBusy, style: style, allowsMultiline: allowsMultiline, action: action)
        isVerbatim = true
    }

    /// Backwards-compatible initializer accepting the previous `isProminent` flag.
    init(
        _ title: String,
        systemImage: String? = nil,
        isBusy: Bool = false,
        isProminent: Bool,
        action: @escaping () -> Void
    ) {
        self.init(title, systemImage: systemImage, isBusy: isBusy, style: isProminent ? .primary : .secondary, action: action)
    }

    var body: some View {
        Button {
            Haptics.medium()
            action()
        } label: {
            HStack(spacing: SQSpace.sm) {
                if isBusy {
                    SQSpinner().tint(foreground)
                } else if let systemImage {
                    // Décorative : VoiceOver lirait « sélectionné » pour une coche.
                    Image(systemName: systemImage)
                        .font(SQFont.body(15, .semibold, relativeTo: .body))
                        .accessibilityHidden(true)
                }
                (isVerbatim ? Text(verbatim: title) : Text(LocalizedStringKey(title)))
                    .font(SQType.button)
                    .lineLimit(allowsMultiline || dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.vertical, SQSpace.sm)
            .frame(maxWidth: .infinity)
            // Mode terrain : `controlSize(.large)` posé à la racine agrandit la cible.
            .frame(minHeight: controlSize == .large ? SQSpace.primaryActionHeight + 8 : SQSpace.primaryActionHeight)
            .foregroundStyle(foreground)
            // Liquid Glass (lot 4) : un verre, teinté pour les aplats pleins ; le fantôme reste nu.
            // Inactif : le fond crème et son filet, jamais le verre.
            .sqGlassFill(background, tint: glassTint, outline: outline, in: Capsule(style: .continuous),
                         glassWhenEnabled: style != .ghost && !isInactive)
            // Style `ghost` : son fond transparent ne capte pas le toucher ; toute la capsule doit réagir.
            .contentShape(Capsule(style: .continuous))
        }
        .disabled(isBusy)
        .buttonStyle(SQPressButtonStyle(scale: 0.97))
    }

    /// Désactivé hors envoi : un envoi en cours (`isBusy`) garde son dessin plein et sa roue.
    private var isInactive: Bool { !isEnabled && !isBusy }

    /// Bouton inactif (choix d'Alexandre du 22/12) : fond crème, filet et libellé gris lisible
    /// (4,5:1 au moins), au lieu d'un dessin atténué par l'opacité. Partagé par les boutons maison.
    static var inactiveFill: Color { SQColor.chip }
    static var inactiveInk: Color { SQColor.labelSecondary }
    static var inactiveLine: Color { SQColor.dots }

    private var foreground: Color {
        if isInactive { return Self.inactiveInk }
        switch style {
        case .primary, .accent: return SQColor.onInk
        case .secondary: return SQColor.label
        case .ghost: return SQColor.ink2
        case .destructive: return SQColor.dangerInk
        case .destructiveFill: return SQColor.bg
        case .glass: return SQColor.onGlass
        case .inverse: return SQColor.label
        }
    }

    private var background: AnyShapeStyle {
        if isInactive { return AnyShapeStyle(Self.inactiveFill) }
        switch style {
        case .primary, .accent: return AnyShapeStyle(SQColor.label)
        case .secondary, .destructive: return AnyShapeStyle(SQColor.surface)
        case .ghost: return AnyShapeStyle(Color.clear)
        case .destructiveFill: return AnyShapeStyle(SQColor.danger)
        case .glass: return AnyShapeStyle(SQColor.glass)
        case .inverse: return AnyShapeStyle(SQColor.onInk)
        }
    }

    /// Filet des boutons posés sur une surface : `--h-hair`, encre en mode terrain.
    /// Teinte du verre en Liquid Glass : celle de l'aplat plein, rien pour un bouton clair.
    private var glassTint: Color? {
        if isInactive { return nil }
        switch style {
        case .primary, .accent: return SQColor.label
        case .destructiveFill: return SQColor.danger
        case .secondary, .destructive, .ghost, .glass, .inverse: return nil
        }
    }

    private var outline: Color? {
        if isInactive { return Self.inactiveLine }
        switch style {
        case .secondary, .destructive: return SQColor.separator
        case .glass: return SQColor.glassLine
        case .primary, .accent, .ghost, .destructiveFill, .inverse:
            // Les aplats pleins n'ont pas de filet, sauf en « Noir intense ».
            return SQOledPalette.cardStroke
        }
    }
}

/// Retour tactile visuel court, sans réduction sous Reduce Motion.
struct SQPressButtonStyle: ButtonStyle {
    /// 0,985 pour les cartes et les lignes ; les boutons capsules prennent le
    /// 0,97 de DESIGN.md, plus lisible sur une petite surface.
    var scale: CGFloat = 0.985
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}
