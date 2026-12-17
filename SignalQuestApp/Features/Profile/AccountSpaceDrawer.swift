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
    /// Glissé vers la droite sur une page racine (`sqAccountSpaceSwipe`) : le tiroir suit le doigt
    /// avant de s'ouvrir, comme dans Claude (retours d'Alexandre du 17/12).
    @ObservedObject var swipe: SQAccountSpaceSwipe
    @ViewBuilder let page: () -> Page
    @ViewBuilder let drawer: () -> Drawer
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @State private var isExpanded = false
    /// Zone sûre du bas de l'écran, clavier exclu, partagée avec la page et le tiroir
    /// (`sqScreenBottomInset`) : le dock et le pied du tiroir en tirent la même marge.
    @State private var screenBottomInset: CGFloat?
    @GestureState private var dragTranslation: CGFloat = 0

    /// Largeur du tiroir à sa racine : la page garde une bande visible à droite.
    nonisolated static func drawerWidth(for width: CGFloat) -> CGFloat {
        max(0, min(width - 64, 420))
    }

    /// Décalage de la page : la largeur montrée, moins ce que le doigt a ramené vers la gauche.
    nonisolated static func pageOffset(shown: CGFloat, drag: CGFloat) -> CGFloat {
        max(0, shown + min(0, drag))
    }

    /// Zone sûre du bas de la fenêtre active (0 sur un iPhone à bouton d'accueil), clavier exclu.
    @MainActor static func windowBottomInset() -> CGFloat? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        return (windows.first(where: \.isKeyWindow) ?? windows.first)?.safeAreaInsets.bottom
    }

    /// Part du voile de la page : 0 fermé, 1 quand la page s'est décalée de toute la largeur du tiroir.
    nonisolated static func veilProgress(pageOffset: CGFloat, drawerWidth: CGFloat) -> CGFloat {
        drawerWidth > 0 ? min(1, max(0, pageOffset / drawerWidth)) : 0
    }

    /// Le voile plein de `SQColor.scrim` (45 % en clair, 55 % en sombre) ramené à environ 20 et 25 %.
    nonisolated static var veilStrength: Double { 0.45 }

    var body: some View {
        GeometryReader { geo in
            let full = textSize.isAccessibilitySize || geo.size.width < 370
            let sidePanel = horizontalSize == .regular && !full
            let width = full ? geo.size.width : Self.drawerWidth(for: geo.size.width)
            let shown = isExpanded ? geo.size.width : width
            // Pendant un glissé d'ouverture, la page et le tiroir suivent le doigt.
            let opening = isPresented ? 0 : min(max(0, swipe.translation), width)
            let showsDrawer = isPresented || opening > 0
            let pageX = sidePanel ? 0 : (isPresented ? Self.pageOffset(shown: shown, drag: dragTranslation) : opening)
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
                    // La page passe au second plan sous un voile léger qui suit le doigt, comme dans
                    // Claude (choix d'Alexandre du 17/12). Sur iPad, le panneau garde son voile plein.
                    // Inséré seulement quand il se voit : même invisible et caché, un calque posé en
                    // permanence rend les éléments intouchables pour XCUITest.
                    .overlay {
                        let veil = Self.veilProgress(pageOffset: isExpanded ? 0 : pageX, drawerWidth: width)
                        if veil > 0 {
                            SQColor.scrim
                                .opacity(Self.veilStrength * veil)
                                .ignoresSafeArea()
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    // Fermé, rien n'est découpé : le papier des pages déborde sous l'heure et sous la
                    // barre (un arrondi de 0 posé en permanence le coupait au bord de la zone sûre :
                    // bandes blanches en haut et en bas, retour d'Alexandre du 17/12). Ouvert, la
                    // carte de page prend toute la hauteur de l'écran, coins arrondis.
                    .clipShape(SQDrawerPageShape(radius: showsDrawer && !sidePanel ? 32 : 0,
                                                 top: geo.safeAreaInsets.top, bottom: geo.safeAreaInsets.bottom))
                    // Pas d'ombre tiroir déplié : la page est alors hors de l'écran et son ombre assombrissait
                    // le bord droit de l'écran ouvert depuis le tiroir (constat de la session UI, 17/12).
                    .shadow(color: .black.opacity(showsDrawer && !isExpanded ? 0.16 : 0), radius: 24, x: -6)
                    .offset(x: pageX)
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
            // Rotation, Split View : la zone sûre du bas peut changer avec la largeur.
            .onChangeCompat(of: geo.size.width) { _, _ in screenBottomInset = Self.windowBottomInset() }
        }
        .ignoresSafeArea(.container, edges: .horizontal)
        // Lu sur la fenêtre, qui ne compte pas le clavier : il ne doit ni lever ni baisser la barre.
        // Pas de `GeometryReader` plein écran pour le mesurer : même caché, XCUITest y voyait un
        // calque devant tout l'écran et plus rien n'était touchable (relevé du 17/12).
        .onAppear { screenBottomInset = Self.windowBottomInset() }
        .environment(\.sqScreenBottomInset, screenBottomInset)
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

/// Glisser vers la droite depuis n'importe où sur une page racine ouvre « ton espace », comme dans
/// Claude (choix d'Alexandre du 17/12 ; il fallait partir d'une bande de 16 pt au bord). Seulement
/// sur les racines des onglets : sur un écran poussé, ce geste reste le retour d'iOS. Pas sur la
/// Carte, où un glissé déplace la carte (l'avatar y ouvre le tiroir). Ce qui glisse déjà à
/// l'horizontale passe d'abord : un carrousel qui n'est pas revenu à son début, et les rangées à
/// actions de glissement (`rowsHaveSwipeActions`) ; depuis le bord gauche, le tiroir l'emporte.
///
/// Un geste UIKit posé sur la vue de la page : un `DragGesture` SwiftUI sur une page qui défile
/// bloque son défilement sous iOS 18, et ne sait pas céder la main à un carrousel.
private struct SQAccountSpacePageSwipe: ViewModifier {
    let rowsHaveSwipeActions: Bool
    @EnvironmentObject private var router: AppRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.background(
            SQAccountSpacePanInstaller(
                rowsHaveSwipeActions: rowsHaveSwipeActions,
                canBegin: { !router.showsAccountSpace },
                onChange: { router.accountSpaceSwipe.translation = $0 },
                onEnd: { translation, predicted in
                    let opens = SQAccountSpaceSwipe.opens(translation: translation, predicted: predicted)
                        && router.accountSpaceSwipe.translation > 0
                    if opens { Haptics.light() }
                    withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
                        if opens { router.showsAccountSpace = true }
                        router.accountSpaceSwipe.translation = 0
                    }
                }
            )
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        )
    }
}

/// Pose le geste sur la vue du contrôleur qui héberge la page : elle couvre toute la page, et
/// quitte la fenêtre (donc ne reçoit plus rien) quand un écran est poussé par-dessus.
private struct SQAccountSpacePanInstaller: UIViewRepresentable {
    let rowsHaveSwipeActions: Bool
    let canBegin: () -> Bool
    let onChange: (CGFloat) -> Void
    let onEnd: (_ translation: CGFloat, _ predicted: CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        anchor.coordinator = context.coordinator
        return anchor
    }

    func updateUIView(_ anchor: Anchor, context: Context) {
        let coordinator = context.coordinator
        coordinator.rowsHaveSwipeActions = rowsHaveSwipeActions
        coordinator.canBegin = canBegin
        coordinator.onChange = onChange
        coordinator.onEnd = onEnd
    }

    static func dismantleUIView(_ anchor: Anchor, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Anchor: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var responder: UIResponder? = next
            while let current = responder, !(current is UIViewController) { responder = current.next }
            coordinator?.attach(to: (responder as? UIViewController)?.view)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var rowsHaveSwipeActions = false
        var canBegin: () -> Bool = { false }
        var onChange: (CGFloat) -> Void = { _ in }
        var onEnd: (CGFloat, CGFloat) -> Void = { _, _ in }
        /// Bande du bord gauche où le tiroir l'emporte toujours.
        static let edgeWidth: CGFloat = 20
        private weak var host: UIView?
        private lazy var pan: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
            pan.delegate = self
            return pan
        }()
        /// Défilements partis avec le même doigt : arrêtés dès que le tiroir suit le doigt.
        private var scrollPans: [WeakRecognizer] = []

        func attach(to view: UIView?) {
            guard let view, view !== host else { return }
            detach()
            view.addGestureRecognizer(pan)
            host = view
        }

        func detach() {
            host?.removeGestureRecognizer(pan)
            host = nil
        }

        @objc private func handle(_ pan: UIPanGestureRecognizer) {
            let translation = pan.translation(in: pan.view).x
            switch pan.state {
            case .began:
                for scroll in scrollPans.compactMap(\.recognizer) {
                    scroll.isEnabled = false
                    scroll.isEnabled = true
                }
                scrollPans = []
                onChange(max(0, translation))
            case .changed:
                onChange(max(0, translation))
            case .ended:
                scrollPans = []
                onEnd(translation, translation + pan.velocity(in: pan.view).x * 0.25)
            case .cancelled, .failed:
                scrollPans = []
                onEnd(0, 0)
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard gesture === pan, let view = pan.view, canBegin() else { return false }
            let velocity = pan.velocity(in: view)
            // Vers la droite, et surtout à l'horizontale : un défilement vertical reste au défilement.
            guard velocity.x > 0, velocity.x > abs(velocity.y) * 1.2 else { return false }
            let moved = pan.translation(in: view)
            let location = pan.location(in: view)
            let start = CGPoint(x: location.x - moved.x, y: location.y - moved.y)
            if start.x <= Self.edgeWidth { return true }
            var candidate = view.hitTest(start, with: nil)
            while let current = candidate, current !== view {
                if let scroll = current as? UIScrollView, scroll.isScrollEnabled,
                   scroll.contentSize.width > scroll.bounds.width + 1,
                   scroll.contentOffset.x > -scroll.adjustedContentInset.left + 1 {
                    return false
                }
                if rowsHaveSwipeActions, current is UICollectionViewCell || current is UITableViewCell {
                    return false
                }
                candidate = current.superview
            }
            return true
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            guard gesture === pan, other.view is UIScrollView else { return false }
            if !scrollPans.contains(where: { $0.recognizer === other }) {
                scrollPans.append(WeakRecognizer(recognizer: other))
            }
            return true
        }
    }

    struct WeakRecognizer {
        weak var recognizer: UIGestureRecognizer?
    }
}

extension View {
    /// Ouvre « ton espace » au glissé vers la droite sur la page ; à poser sur la racine d'un onglet.
    /// `rowsHaveSwipeActions` : les rangées de la page ont des actions de glissement vers la droite.
    func sqAccountSpaceSwipe(rowsHaveSwipeActions: Bool = false) -> some View {
        modifier(SQAccountSpacePageSwipe(rowsHaveSwipeActions: rowsHaveSwipeActions))
    }
}
