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
    /// Le doigt qui ouvre (glissé vers la droite sur une page racine, `sqAccountSpaceSwipe`) ou
    /// referme le tiroir (vers la gauche, tiroir ouvert). Le tiroir entier ne l'observe PAS : à chaque
    /// image du glissé, il recalculait la page et le tiroir (manque de fluidité relevé par Alexandre
    /// le 17/12). Seules les petites vues qui suivent le doigt (`SQDrawerFollow`) l'observent.
    let swipe: SQAccountSpaceSwipe
    @ViewBuilder let page: () -> Page
    @ViewBuilder let drawer: () -> Drawer
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false
    /// Zone sûre du bas de l'écran, clavier exclu, partagée avec la page et le tiroir
    /// (`sqScreenBottomInset`) : le dock et le pied du tiroir en tirent la même marge.
    @State private var screenBottomInset: CGFloat?
    /// Vrai pendant qu'un doigt tire le tiroir : le seul changement du glissé qui recalcule cette vue.
    @State private var isDragging = false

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

    /// Opacité du voile de la page, de la couleur du papier : clair en clair, sombre en sombre, et
    /// fort une fois le tiroir ouvert (option « C » choisie par Alexandre le 17/12 sur une planche de
    /// cinq voiles : 60 % et 70 % ; le premier voile, 20-25 % de noir, ne se voyait pas).
    nonisolated static func veilOpacity(progress: CGFloat, dark: Bool) -> Double {
        Double(progress) * (dark ? 0.7 : 0.6)
    }

    /// Tiroir ouvert : il se referme au-delà de 80 pt vers la gauche, ou sur un geste rapide.
    nonisolated static func closes(translation: CGFloat, predicted: CGFloat) -> Bool {
        translation < -80 || predicted < -160
    }

    var body: some View {
        GeometryReader { geo in
            let full = textSize.isAccessibilitySize || geo.size.width < 370
            let sidePanel = horizontalSize == .regular && !full
            let width = full ? geo.size.width : Self.drawerWidth(for: geo.size.width)
            let shown = isExpanded ? geo.size.width : width
            let showsDrawer = isPresented || isDragging
            // Tiroir en plein : la page sort de l'écran, marge de l'heure sur le côté comprise.
            let follow = SQDrawerFollow.Geometry(isPresented: isPresented, sidePanel: sidePanel, isExpanded: isExpanded,
                                                 width: width, shown: shown,
                                                 pageShift: isExpanded ? shown + geo.safeAreaInsets.trailing : shown)
            ZStack(alignment: .topLeading) {
                if showsDrawer {
                    VStack(spacing: 0) {
                        if !isExpanded && (full || sidePanel) {
                            HStack {
                                SQIconButton("xmark", label: "Fermer ton espace", identifier: "account.close", action: close)
                                Spacer()
                            }
                            .padding(.horizontal, SQSpace.lg)
                            .sqClearsWindowCorner()
                        } else if !isExpanded && SQWindowCornerClearance.inset(geo) > 0 {
                            // Petite fenêtre d'iPad : ses boutons recouvraient le haut de l'avatar.
                            Color.clear.frame(height: SQSpace.xl)
                        }
                        drawer()
                            // iPhone Duo : la marge de l'heure, à droite de l'écran, réduisait aussi le tiroir,
                            // qui n'y touche pas (« Recher-cher »). En plein, il va jusqu'à elle.
                            .environment(\.sqStrayTrailingInset, isExpanded ? 0 : geo.safeAreaInsets.trailing)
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
                    // Pendant un glissé, le tiroir et la page suivent le doigt.
                    .modifier(SQDrawerFollow(part: .drawer, swipe: swipe, geometry: follow))
                    .transition(.move(edge: .leading))
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { close() }
                    .zIndex(sidePanel ? 1 : 0)
                }
                page()
                    .environment(\.sqFitsTwoColumns, SQTwoColumns.fit(in: geo.size.width))
                    // Hauteur de la fenêtre : le clavier passe de la page à la marge du bas, la somme ne bouge pas.
                    .environment(\.sqIsWideAndShort, SQTwoColumns.isShort(CGSize(
                        width: geo.size.width,
                        height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom)))
                    .frame(width: geo.size.width, height: geo.size.height)
                    // La page passe au second plan sous un voile qui suit le doigt, comme dans Claude.
                    .modifier(SQDrawerFollow(part: .pageVeil, swipe: swipe, geometry: follow))
                    // Fermé, rien n'est découpé : le papier des pages déborde sous l'heure et sous la
                    // barre (un arrondi de 0 posé en permanence le coupait au bord de la zone sûre :
                    // bandes blanches en haut et en bas, retour d'Alexandre du 17/12). Ouvert, la
                    // carte de page prend toute la hauteur de l'écran, coins arrondis.
                    .clipShape(SQDrawerPageShape(radius: showsDrawer && !sidePanel ? 32 : 0, insets: geo.safeAreaInsets))
                    // Pas d'ombre tiroir déplié : la page est alors hors de l'écran et son ombre assombrissait
                    // le bord droit de l'écran ouvert depuis le tiroir (constat de la session UI, 17/12).
                    .shadow(color: .black.opacity(showsDrawer && !isExpanded ? 0.16 : 0), radius: 24, x: -6)
                    .modifier(SQDrawerFollow(part: .pageOffset, swipe: swipe, geometry: follow))
                    .overlay {
                        if sidePanel && showsDrawer {
                            SQColor.scrim.ignoresSafeArea().allowsHitTesting(false)
                        }
                    }
                    .allowsHitTesting(!isPresented)
                    .accessibilityHidden(isPresented)
                    .overlay(alignment: .topLeading) {
                        if isPresented && !isExpanded && !full {
                            // Le bord de la page referme le tiroir au toucher ; le glissé passe par
                            // `SQDrawerPanInstaller`, posé sous le tiroir.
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
            .environment(\.sqWindowCornerInset, SQWindowCornerClearance.inset(geo))
            .environment(\.sqRoundedCornerDrop, SQWindowCornerClearance.drop(geo))
            // Balayer vers la gauche referme le tiroir. Un geste UIKit, comme l'ouverture : il annule
            // le toucher de la rangée sous le doigt. Le DragGesture simultané d'avant laissait la
            // rangée s'ouvrir au relâché : le tiroir se refermait sur un écran poussé, puis se
            // rouvrait en pleine largeur ou sur une page au hasard (bug d'Alexandre du 17/12).
            .background(
                SQDrawerPanInstaller(
                    direction: .close,
                    canBegin: { isPresented && !isExpanded },
                    onChange: { swipe.translation = $0 },
                    onEnd: { translation, predicted in
                        let closes = Self.closes(translation: translation, predicted: predicted)
                        if closes { Haptics.light() }
                        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
                            if closes { isPresented = false }
                            swipe.translation = 0
                        }
                    }
                )
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            )
            // Rotation, Split View : la zone sûre du bas peut changer avec la largeur.
            .onChangeCompat(of: geo.size.width) { _, _ in screenBottomInset = Self.windowBottomInset() }
        }
        // Marges de côté respectées : l'iPhone Duo met l'heure sur un côté, et les boutons d'en-tête
        // passaient dessous. Le papier des pages, lui, va toujours jusqu'aux bords.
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
        // Un seul recalcul quand le doigt prend ou lâche le tiroir, aucun pendant le glissé.
        .onReceive(swipe.$translation.map { $0 != 0 }.removeDuplicates()) { isDragging = $0 }
    }

    /// La découpe de la page : aucune tant que le tiroir est fermé (rayon 0), sinon un rectangle
    /// arrondi étendu sous l'heure et sous la barre, et du côté droit sous l'heure de l'iPhone Duo. Le
    /// bord gauche reste celui de la page : c'est lui qui se décale à côté du tiroir.
    nonisolated static func pageClip(in rect: CGRect, radius: CGFloat, insets: EdgeInsets) -> CGRect {
        guard radius > 0 else { return rect.insetBy(dx: -10_000, dy: -10_000) }
        return CGRect(x: rect.minX, y: rect.minY - insets.top, width: rect.width + insets.trailing,
                      height: rect.height + insets.top + insets.bottom)
    }

    private func close() {
        Haptics.light()
        isPresented = false
    }
}

/// Place pour une liste et son détail côte à côte, d'après la largeur de la fenêtre.
enum SQTwoColumns {
    static let listMinimum: CGFloat = 340
    static let detailMinimum: CGFloat = 360

    static func fit(in width: CGFloat) -> Bool { width >= listMinimum + detailMinimum }

    /// Large mais basse, comme l'iPhone Duo déplié (951 × 669) : une carte dimensionnée sur sa largeur
    /// y dépasse la hauteur visible.
    static func isShort(_ size: CGSize) -> Bool { fit(in: size.width) && size.height < 700 }
}

struct SQWindowCornerClearance: ViewModifier {
    /// Marge que l'en-tête a déjà depuis le bord de la fenêtre, ou de sa colonne.
    let margin: CGFloat
    /// Faux pour une ligne qui n'est pas en haut de l'écran, mais dans un panneau.
    var lowersHeader = true
    @Environment(\.sqWindowCornerInset) private var inset
    @Environment(\.sqRoundedCornerDrop) private var drop
    /// Une feuille a ses propres coins.
    @Environment(\.sqInSheet) private var inSheet

    func body(content: Content) -> some View {
        content
            .padding(.leading, inSheet ? 0 : max(0, inset - margin))
            .padding(.top, inSheet || !lowersHeader ? 0 : drop)
    }

    /// Largeur occupée au coin haut gauche. À lire à la racine de la fenêtre : plus bas, la découpe de la
    /// page fait perdre ses coins. Zéro pour l'arrondi ordinaire d'une fenêtre, qui ne touche pas les en-têtes.
    static func inset(_ geo: GeometryProxy) -> CGFloat {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return 0 }
        return corner(geo)
    }

    /// iPhone Duo déplié : aucune marge en haut, et de grands arrondis. L'en-tête descend un peu au lieu de
    /// partir à droite : il reste aligné sur les cartes de la page.
    static func drop(_ geo: GeometryProxy) -> CGFloat {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return 0 }
        return corner(geo) > 0 ? SQSpace.sm2 : 0
    }

    private static func corner(_ geo: GeometryProxy) -> CGFloat {
        guard #available(iOS 26.0, *) else { return 0 }
        let width = geo.containerCornerInsets.topLeading.width
        return width > SQSpace.lg + SQSpace.sm ? width : 0
    }

    /// Ce qu'il en reste dans une colonne centrée, déjà écartée du bord par ses marges.
    static func inset(_ inset: CGFloat, inColumn maxWidth: CGFloat, of width: CGFloat) -> CGFloat {
        max(0, inset - max(0, (width - maxWidth) / 2)).rounded(.up)
    }
}

/// Même écart pour un écran présenté hors du tiroir (l'appel).
struct SQWindowCornerScope: ViewModifier {
    func body(content: Content) -> some View {
        GeometryReader { geo in
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.sqWindowCornerInset, SQWindowCornerClearance.inset(geo))
                .environment(\.sqRoundedCornerDrop, SQWindowCornerClearance.drop(geo))
        }
    }
}

private struct SQRoundedCornerDropKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct SQWindowCornerInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct SQStrayTrailingInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct SQIsWideAndShortKey: EnvironmentKey {
    static let defaultValue = false
}

private struct SQFitsTwoColumnsKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// La fenêtre a la largeur de deux colonnes. Un oui ou un non, pas la largeur : elle change à chaque
    /// image quand on redimensionne, et recalculerait les pages qui la lisent.
    var sqFitsTwoColumns: Bool {
        get { self[SQFitsTwoColumnsKey.self] }
        set { self[SQFitsTwoColumnsKey.self] = newValue }
    }

    /// Largeur occupée au coin haut gauche de la fenêtre (les boutons d'une fenêtre d'iPad) ; zéro sinon.
    var sqWindowCornerInset: CGFloat {
        get { self[SQWindowCornerInsetKey.self] }
        set { self[SQWindowCornerInsetKey.self] = newValue }
    }

    /// De combien l'en-tête descend sous un grand arrondi d'écran sans marge en haut (iPhone Duo déplié).
    var sqRoundedCornerDrop: CGFloat {
        get { self[SQRoundedCornerDropKey.self] }
        set { self[SQRoundedCornerDropKey.self] = newValue }
    }

    /// Marge de droite de l'écran que la pile du tiroir reçoit sans y toucher (`sqDropsStrayTrailingInset`).
    var sqStrayTrailingInset: CGFloat {
        get { self[SQStrayTrailingInsetKey.self] }
        set { self[SQStrayTrailingInsetKey.self] = newValue }
    }

    /// Fenêtre large et basse (`SQTwoColumns.isShort`).
    var sqIsWideAndShort: Bool {
        get { self[SQIsWideAndShortKey.self] }
        set { self[SQIsWideAndShortKey.self] = newValue }
    }
}

/// Forme de découpe de la page (voir `AccountSpaceDrawer.pageClip`) ; son rayon s'anime.
struct SQDrawerPageShape: Shape {
    var radius: CGFloat
    var insets: EdgeInsets

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let clip = AccountSpaceDrawer<EmptyView, EmptyView>.pageClip(in: rect, radius: radius, insets: insets)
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

/// Le tiroir et la page qui suivent le doigt (`SQAccountSpaceSwipe.translation`). Seules ces petites
/// vues observent le glissé : leur contenu, déjà construit, n'est pas recalculé à chaque image.
private struct SQDrawerFollow: ViewModifier {
    enum Part { case drawer, pageVeil, pageOffset }

    struct Geometry {
        let isPresented: Bool
        let sidePanel: Bool
        let isExpanded: Bool
        let width: CGFloat
        let shown: CGFloat
        let pageShift: CGFloat
    }

    let part: Part
    @ObservedObject var swipe: SQAccountSpaceSwipe
    let geometry: Geometry
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        let g = geometry
        // Fermé : ce que le doigt a tiré vers la droite. Ouvert : ce qu'il a ramené vers la gauche.
        let opening = g.isPresented ? 0 : min(max(0, swipe.translation), g.width)
        let closing = g.isPresented ? min(0, swipe.translation) : 0
        let pageX = g.sidePanel ? 0
            : (g.isPresented ? AccountSpaceDrawer<EmptyView, EmptyView>.pageOffset(shown: g.pageShift, drag: closing) : opening)
        switch part {
        case .drawer:
            content.offset(x: g.isPresented ? (g.sidePanel ? closing : 0) : opening - g.shown)
        case .pageOffset:
            content.offset(x: pageX)
        case .pageVeil:
            // Inséré seulement quand il se voit : même invisible et caché, un calque posé en permanence
            // rend les éléments intouchables pour XCUITest. Sur iPad, le panneau garde son voile plein.
            let progress = AccountSpaceDrawer<EmptyView, EmptyView>.veilProgress(
                pageOffset: g.isExpanded ? 0 : pageX, drawerWidth: g.width)
            content.overlay {
                if progress > 0 {
                    SQColor.bg
                        .opacity(AccountSpaceDrawer<EmptyView, EmptyView>.veilOpacity(progress: progress,
                                                                                      dark: colorScheme == .dark))
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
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
            SQDrawerPanInstaller(
                direction: .open,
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

/// Pose un glissé horizontal UIKit sur la vue du contrôleur qui héberge la vue : une page racine
/// (ouverture, `.open`), ou toute l'app sous le tiroir (fermeture, `.close`). La vue d'une page
/// quitte la fenêtre, donc ne reçoit plus rien, quand un écran est poussé par-dessus.
struct SQDrawerPanInstaller: UIViewRepresentable {
    enum Direction { case open, close }

    let direction: Direction
    var rowsHaveSwipeActions = false
    let canBegin: () -> Bool
    let onChange: (CGFloat) -> Void
    let onEnd: (_ translation: CGFloat, _ predicted: CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(direction: direction) }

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
        let direction: Direction
        var rowsHaveSwipeActions = false
        var canBegin: () -> Bool = { false }
        var onChange: (CGFloat) -> Void = { _ in }
        var onEnd: (CGFloat, CGFloat) -> Void = { _, _ in }
        /// Bande du bord gauche où l'ouverture l'emporte toujours.
        static let edgeWidth: CGFloat = 20
        private weak var host: UIView?
        private lazy var pan: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
            pan.delegate = self
            return pan
        }()
        /// Défilements partis avec le même doigt : arrêtés dès que le tiroir suit le doigt.
        private var scrollPans: [WeakRecognizer] = []

        init(direction: Direction) {
            self.direction = direction
        }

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

        /// Dans le repère de la fenêtre : la page se déplace avec le doigt, mesurer dans son propre
        /// repère faussait le glissé (à-coups, ouverture ratée).
        private func translation(of pan: UIPanGestureRecognizer) -> CGFloat {
            let x = pan.translation(in: pan.view?.window).x
            return direction == .open ? max(0, x) : min(0, x)
        }

        @objc private func handle(_ pan: UIPanGestureRecognizer) {
            switch pan.state {
            case .began:
                for scroll in scrollPans.compactMap(\.recognizer) {
                    scroll.isEnabled = false
                    scroll.isEnabled = true
                }
                scrollPans = []
                onChange(translation(of: pan))
            case .changed:
                onChange(translation(of: pan))
            case .ended:
                scrollPans = []
                let x = pan.translation(in: pan.view?.window).x
                onEnd(x, x + pan.velocity(in: pan.view?.window).x * 0.25)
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
            // Dans le bon sens, et surtout à l'horizontale : un défilement vertical reste au défilement.
            let along = direction == .open ? velocity.x : -velocity.x
            guard along > 0, along > abs(velocity.y) * 1.2 else { return false }
            guard direction == .open else { return true }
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
