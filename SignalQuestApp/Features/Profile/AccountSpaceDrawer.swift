import SwiftUI

/// Le tiroir signale quand il montre un écran poussé : il couvre alors toute la largeur.
private struct SQAccountSpaceExpandedKey: EnvironmentKey {
    static let defaultValue: Binding<Bool>? = nil
}

extension EnvironmentValues {
    /// Posé par `AccountSpaceDrawer` ; nil hors du tiroir (le Profil poussé ailleurs l'ignore).
    var sqAccountSpaceExpanded: Binding<Bool>? {
        get { self[SQAccountSpaceExpandedKey.self] }
        set { self[SQAccountSpaceExpandedKey.self] = newValue }
    }
}

/// « Ton espace » : le tiroir ouvert par l'avatar de l'en-tête (refonte de la navigation,
/// choix d'Alexandre du 16/12), à la façon de l'app Claude. La page glisse vers la droite et
/// laisse voir son bord, qu'on touche ou qu'on balaie vers la gauche pour refermer. Un écran
/// ouvert depuis le tiroir prend toute la largeur ; revenir au tiroir le rétrécit.
struct AccountSpaceDrawer<Page: View, Drawer: View>: View {
    @Binding var isPresented: Bool
    /// Glissé depuis le bord gauche d'une page racine (`sqAccountSpaceEdgeSwipe`) : le tiroir suit
    /// le doigt avant de s'ouvrir, comme dans Claude (retour d'Alexandre du 17/12).
    @ObservedObject var swipe: SQAccountSpaceSwipe
    @ViewBuilder let page: () -> Page
    @ViewBuilder let drawer: () -> Drawer
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @State private var isExpanded = false
    @GestureState private var dragTranslation: CGFloat = 0

    /// Largeur du tiroir à sa racine : la page garde une bande visible à droite.
    nonisolated static func drawerWidth(for width: CGFloat) -> CGFloat {
        max(0, min(width - 64, 420))
    }

    /// Décalage de la page : la largeur montrée, moins ce que le doigt a ramené vers la gauche.
    nonisolated static func pageOffset(shown: CGFloat, drag: CGFloat) -> CGFloat {
        max(0, shown + min(0, drag))
    }

    var body: some View {
        GeometryReader { geo in
            let full = textSize.isAccessibilitySize || geo.size.width < 370
            let sidePanel = horizontalSize == .regular && !full
            let width = full ? geo.size.width : Self.drawerWidth(for: geo.size.width)
            let shown = isExpanded ? geo.size.width : width
            // Pendant un glissé d'ouverture, la page et le tiroir suivent le doigt.
            let opening = isPresented ? 0 : min(max(0, swipe.translation), width)
            let showsDrawer = isPresented || opening > 0
            ZStack(alignment: .topLeading) {
                if showsDrawer {
                    VStack(spacing: 0) {
                        if !isExpanded && (full || sidePanel) {
                            HStack {
                                SQIconButton("xmark", label: "Fermer ton espace", identifier: "account.close", action: close)
                                Spacer()
                            }
                            .padding(.horizontal, SQSpace.lg)
                        }
                        drawer()
                            .accessibilityIdentifier("account.drawer")
                    }
                    .environment(\.sqAccountSpaceExpanded, $isExpanded)
                    .frame(width: shown)
                    .frame(maxHeight: .infinity)
                    .background { SQDrawerSurface(floatsOverPage: sidePanel).ignoresSafeArea() }
                    // Sur iPhone, le contenu du tiroir est une page (son papier, ou le dégradé du verre) : rendu
                    // transparent, il laissait voir le fond système de sa pile, blanc ou noir (vérification du
                    // 17/12). Transparent seulement dans le panneau de verre de l'iPad.
                    .environment(\.sqPresentation, isExpanded || !sidePanel ? .page : .drawer)
                    .offset(x: isPresented ? (sidePanel ? min(0, dragTranslation) : 0) : opening - shown)
                    .transition(.move(edge: .leading))
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { close() }
                    .zIndex(sidePanel ? 1 : 0)
                }
                page()
                    .frame(width: geo.size.width, height: geo.size.height)
                    // Fermé, rien n'est découpé : le papier des pages déborde sous l'heure et sous la
                    // barre (un arrondi de 0 posé en permanence le coupait au bord de la zone sûre :
                    // bandes blanches en haut et en bas, retour d'Alexandre du 17/12). Ouvert, la
                    // carte de page prend toute la hauteur de l'écran, coins arrondis.
                    .clipShape(SQDrawerPageShape(radius: showsDrawer && !sidePanel ? 32 : 0,
                                                 top: geo.safeAreaInsets.top, bottom: geo.safeAreaInsets.bottom))
                    // Pas d'ombre tiroir déplié : la page est alors hors de l'écran et son ombre assombrissait
                    // le bord droit de l'écran ouvert depuis le tiroir (constat de la session UI, 17/12).
                    .shadow(color: .black.opacity(showsDrawer && !isExpanded ? 0.16 : 0), radius: 24, x: -6)
                    .offset(x: sidePanel ? 0 : (isPresented ? Self.pageOffset(shown: shown, drag: dragTranslation) : opening))
                    .overlay {
                        if sidePanel && showsDrawer {
                            SQColor.scrim.ignoresSafeArea().allowsHitTesting(false)
                        }
                    }
                    .allowsHitTesting(!isPresented)
                    .accessibilityHidden(isPresented)
                    .overlay(alignment: .topLeading) {
                        if isPresented && !isExpanded && !full {
                            // Le bord de la page referme le tiroir, au toucher comme au glissé.
                            Color.clear
                                .contentShape(Rectangle())
                                .frame(width: max(0, geo.size.width - shown), height: geo.size.height)
                                .offset(x: shown)
                                .onTapGesture { close() }
                                .accessibilityElement()
                                .accessibilityHidden(sidePanel)
                                .accessibilityLabel(Text("Fermer ton espace"))
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAction { close() }
                                .accessibilityIdentifier("account.close")
                        }
                    }
            }
            .simultaneousGesture(closeGesture, including: isPresented && !isExpanded ? .all : .subviews)
        }
        .ignoresSafeArea(.container, edges: .horizontal)
        .sqAnimation(SQMotion.snappy, value: isPresented)
        .sqAnimation(SQMotion.snappy, value: isExpanded)
        .onChangeCompat(of: isPresented) { _, presented in
            if !presented { isExpanded = false }
        }
    }

    /// La découpe de la page : aucune tant que le tiroir est fermé (rayon 0), sinon un rectangle
    /// arrondi étendu sous l'heure et sous la barre.
    nonisolated static func pageClip(in rect: CGRect, radius: CGFloat, top: CGFloat, bottom: CGFloat) -> CGRect {
        guard radius > 0 else { return rect.insetBy(dx: -10_000, dy: -10_000) }
        return CGRect(x: rect.minX, y: rect.minY - top, width: rect.width, height: rect.height + top + bottom)
    }

    /// Balayer vers la gauche referme le tiroir ; un défilement vertical ne compte pas.
    private var closeGesture: some Gesture {
        DragGesture(minimumDistance: 24)
            .updating($dragTranslation) { value, state, _ in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                state = value.translation.width
            }
            .onEnded { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                if value.translation.width < -80 || value.predictedEndTranslation.width < -160 { close() }
            }
    }

    private func close() {
        Haptics.light()
        isPresented = false
    }
}

/// Forme de découpe de la page (voir `AccountSpaceDrawer.pageClip`) ; son rayon s'anime.
struct SQDrawerPageShape: Shape {
    var radius: CGFloat
    var top: CGFloat
    var bottom: CGFloat

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let clip = AccountSpaceDrawer<EmptyView, EmptyView>.pageClip(in: rect, radius: radius, top: top, bottom: bottom)
        return Path(roundedRect: clip, cornerRadius: radius, style: .continuous)
    }
}

/// Le doigt qui ouvre « ton espace » depuis le bord gauche, observé par le tiroir seul : le porter
/// sur le routeur ferait recalculer toute l'interface à chaque image du glissé (comme `SQDockScroll`).
@MainActor
final class SQAccountSpaceSwipe: ObservableObject {
    /// Distance parcourue vers la droite ; 0 hors glissé.
    @Published var translation: CGFloat = 0

    /// Au relâché : assez loin, ou lancé assez vite, le tiroir s'ouvre.
    nonisolated static func opens(translation: CGFloat, predicted: CGFloat) -> Bool {
        translation > 90 || predicted > 220
    }
}

/// Glisser vers la droite depuis le bord gauche d'une page racine ouvre « ton espace », comme
/// dans Claude (17/12). Seulement sur les racines des onglets : sur un écran poussé, ce geste
/// reste le retour d'iOS. Pas sur la Carte, où un glissé depuis le bord déplace la carte (l'avatar
/// y ouvre le tiroir). Une bande de 16 pt, qui s'arrête au bord de l'avatar et des cartes.
private struct SQAccountSpaceEdgeSwipe: ViewModifier {
    @EnvironmentObject private var router: AppRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var isSwiping = false

    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            Color.clear
                .frame(width: 16)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 10, coordinateSpace: .global)
                        .updating($isSwiping) { _, state, _ in state = true }
                        .onChanged { value in
                            guard !router.showsAccountSpace, value.translation.width > 0,
                                  value.translation.width > abs(value.translation.height) else { return }
                            router.accountSpaceSwipe.translation = value.translation.width
                        }
                        .onEnded { value in
                            let opens = SQAccountSpaceSwipe.opens(translation: value.translation.width,
                                                                  predicted: value.predictedEndTranslation.width)
                                && router.accountSpaceSwipe.translation > 0
                            if opens { Haptics.light() }
                            withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
                                if opens { router.showsAccountSpace = true }
                                router.accountSpaceSwipe.translation = 0
                            }
                        }
                )
                // Geste interrompu (appel, geste système) : le tiroir entrouvert se referme.
                .onChangeCompat(of: isSwiping) { _, swiping in
                    guard !swiping, !router.showsAccountSpace, router.accountSpaceSwipe.translation > 0 else { return }
                    withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
                        router.accountSpaceSwipe.translation = 0
                    }
                }
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// Ouvre « ton espace » au glissé depuis le bord gauche ; à poser sur la racine d'un onglet.
    func sqAccountSpaceEdgeSwipe() -> some View {
        modifier(SQAccountSpaceEdgeSwipe())
    }
}
