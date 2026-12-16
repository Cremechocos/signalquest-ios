import SwiftUI

/// Dock de navigation SignalQuest (piste E, choix du 14/12) : cinq icônes sans
/// libellé posées sur le papier, l'onglet actif à l'encre sur une pastille grise
/// douce — neutre comme la barre de Claude, sans carmin (choix du même jour).
/// Glisser le doigt sur la rangée promène la pastille et montre le nom de
/// l'onglet dans une étiquette au-dessus du doigt, avec un retour haptique à
/// chaque onglet franchi ; l'onglet est choisi au relâché. Le dock suit le
/// défilement : il descend de ce que le doigt fait défiler, remonte dès qu'on
/// remonte et se cale ouvert ou masqué au relâché (`SQDockScroll`, piloté par
/// `sqDockAutoMinimize`). Le fond est un dégradé du papier qui descend sous
/// l'indicateur home ; les onglets restent au-dessus.
struct SQDock: View {
    @Binding var selection: AppRouter.AppTab
    /// Conversations non lues — badge sur l'onglet Communauté.
    var messagesBadge: Int = 0
    /// Position de masquage, observée par le dock SEUL (voir `SQDockScroll`).
    @ObservedObject var scroll: SQDockScroll
    /// Appui long sur une icône (lot 2 de la refonte, façon Claude) : les récents de l'onglet,
    /// puis ses actions « Nouveau… ». Lu au moment de l'appui, jamais au rendu.
    var quickActions: ((AppRouter.AppTab) -> SQDockQuickActions)?
    /// Onglet dont la feuille d'actions rapides est ouverte.
    @State private var quickActionsTab: AppRouter.AppTab?
    @State private var shownQuickActions = SQDockQuickActions()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pillSpace
    /// Onglet sous le doigt pendant un glissé ; nil hors glissé.
    @State private var scrubbedTab: AppRouter.AppTab?
    /// Vrai tant que le doigt glisse sur la rangée. Revient seul à faux si le geste
    /// est interrompu (appel, geste système), cas où `onEnded` n'est pas appelé.
    @GestureState private var isScrubGestureActive = false
    /// Au relâché d'un glissé, le bouton sous le premier toucher valide aussi son
    /// tap (iOS tolère qu'un doigt sorte un peu d'un bouton) : il ramenait l'onglet
    /// de départ. Ses taps sont ignorés jusqu'à cette heure.
    @State private var tapsSuppressedUntil = Date.distantPast
    @State private var rowWidth: CGFloat = 0

    /// Écart entre le bas du dock et la safe area : la barre y est posée à ras.
    static let bottomGap: CGFloat = 0

    /// Hauteur réservée AU-DESSUS de la safe area pour que le contenu ne se
    /// cache pas derrière la barre. Sert au `safeAreaInset` des contenus.
    static let clearance: CGFloat = 64

    /// Hauteur du fondu posé au-dessus du dock (hors Carte), DANS la réserve du contenu :
    /// un bouton flottant se pose au-dessus, sinon le fondu l'efface en partie.
    static var fadeHeight: CGFloat { SQDockScrim.fadeHeight }

    /// Marge basse d'un élément flottant (bouton, message passager) posé en calque sur une
    /// page d'onglet : la réserve du dock n'atteint pas ces calques, qui se calent sur le bas
    /// de la zone sûre. On ajoute le dock et son fondu ; avec la barre native, `spacing` seul.
    static func floatingOverlayInset(_ spacing: CGFloat) -> CGFloat {
        isInUse ? clearance + fadeHeight + SQSpace.sm : spacing
    }

    /// Hauteur de la rangée d'icônes.
    static let rowHeight: CGFloat = 52

    struct Item {
        let tab: AppRouter.AppTab
        let label: String
        let icon: String
    }

    /// Recalculée à chaque lecture : les noms suivent la langue de l'app.
    static var items: [Item] {
        [
        Item(tab: .home, label: String(localized: "Accueil"), icon: "house"),
        Item(tab: .map, label: String(localized: "Carte"), icon: "map"),
        Item(tab: .speed, label: String(localized: "Tester"), icon: "speedometer"),
        Item(tab: .community, label: String(localized: "Communauté"), icon: "person.2"),
        // Refonte du 16/12 : Messages prend la place du Profil, passé dans le tiroir de l'avatar.
        Item(tab: .messages, label: String(localized: "Messages"), icon: "bubble.left.and.bubble.right")
        ]
    }

    /// Onglet sous l'abscisse `x` d'une rangée de `width` points partagée en
    /// parts égales ; bornée aux deux bouts (le doigt peut déborder).
    static func itemIndex(at x: CGFloat, width: CGFloat, count: Int) -> Int? {
        guard width > 0, count > 0 else { return nil }
        let index = Int((x / (width / CGFloat(count))).rounded(.down))
        return min(count - 1, max(0, index))
    }

    /// L'onglet mis en avant : celui sous le doigt pendant un glissé, sinon l'onglet actif.
    private var highlighted: AppRouter.AppTab { scrubbedTab ?? selection }

    var body: some View {
        let _ = SQRenderProbe.hit("dock")
        HStack(spacing: 0) {
            ForEach(Self.items, id: \.tab) { item in
                dockItem(item)
            }
        }
        .frame(height: Self.rowHeight)
        .background(widthReader)
        .overlay(alignment: .topLeading) { scrubLabel }
        .simultaneousGesture(scrubGesture)
        .onChangeCompat(of: isScrubGestureActive) { _, active in
            // Geste interrompu (appel, geste système), ou fin vue avant `onEnded` :
            // au tour suivant, un glissé encore ouvert finit sur l'onglet survolé.
            // Jamais avant `onEnded`, qui sinon trouvait le glissé déjà effacé et
            // laissait l'onglet de départ.
            guard !active else { return }
            Task { @MainActor in finishScrub(at: nil) }
        }
        .padding(.horizontal, SQSpace.md)
        .padding(.top, SQSpace.sm)
        .padding(.bottom, SQSpace.xs)
        // Sur iPad, les onglets restent groupés au centre de la barre.
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        // Sur la carte, pas de fondu : il recouvrirait la mention légale « Plans »,
        // qu'Apple impose lisible juste au-dessus du dock.
        .background(SQDockScrim(fades: selection != .map).padding(.top, selection == .map ? 0 : -SQDockScrim.fadeHeight))
        .offset(y: scroll.offset)
        .opacity(1 - scroll.progress * 0.4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Navigation principale")
        .accessibilityIdentifier("main.navigation")
        .sqActionSheet(Text(verbatim: quickActionsTitle), isPresented: Binding(
            get: { quickActionsTab != nil },
            set: { if !$0 { quickActionsTab = nil } }
        )) {
            quickActionsSheet
        }
    }

    private var quickActionsTitle: String {
        Self.items.first { $0.tab == quickActionsTab }?.label ?? ""
    }

    /// Les récents de l'onglet, puis ses actions « Nouveau… ».
    @ViewBuilder
    private var quickActionsSheet: some View {
        if !shownQuickActions.recents.isEmpty {
            SQActionSection("Récents") {
                ForEach(shownQuickActions.recents) { item in
                    SQAction(item.title, subtitle: item.subtitle.map { Text(verbatim: $0) },
                             systemImage: item.systemImage, action: item.perform)
                        .accessibilityIdentifier("dock.quick.\(item.id)")
                }
            }
        }
        if !shownQuickActions.actions.isEmpty {
            SQActionSection {
                ForEach(shownQuickActions.actions) { item in
                    SQAction(item.title, systemImage: item.systemImage, action: item.perform)
                        .accessibilityIdentifier("dock.quick.\(item.id)")
                }
            }
        }
    }

    /// Appui long sur une icône, ou action VoiceOver « Actions rapides » : la feuille ne s'ouvre
    /// que si l'onglet a quelque chose à proposer.
    private func openQuickActions(for tab: AppRouter.AppTab) {
        guard let quickActions, scrubbedTab == nil else { return }
        let content = quickActions(tab)
        guard !content.isEmpty else { return }
        Haptics.medium()
        // Le relâché de l'appui long ne doit pas choisir l'onglet en plus.
        tapsSuppressedUntil = Date().addingTimeInterval(0.6)
        shownQuickActions = content
        quickActionsTab = tab
    }

    private func dockItem(_ item: Item) -> some View {
        let isActive = selection == item.tab
        let isHighlighted = highlighted == item.tab
        let badge = item.tab == .messages ? messagesBadge : 0
        return Button {
            select(item.tab)
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: item.icon)
                    .symbolVariant(isHighlighted ? .fill : .none)
                    .font(.system(size: 21, weight: isHighlighted ? .semibold : .regular))
                    .frame(width: 30, height: 30)
                if badge > 0 {
                    SQCountBadge(count: badge)
                        .offset(x: 12, y: -5)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(isHighlighted ? SQColor.label : SQColor.dockInactive)
            .background {
                if isHighlighted {
                    Capsule()
                        .fill(SQColor.chip)
                        .frame(width: 60, height: 44)
                        .matchedGeometryEffect(id: "dock.pill", in: pillSpace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SQDockPressStyle())
        // Appui long : les actions rapides de l'onglet (lot 2). Aux tailles d'accessibilité,
        // l'appui long reste au Large Content Viewer ; l'action VoiceOver ci-dessous demeure.
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in
                    guard !dynamicTypeSize.isAccessibilitySize else { return }
                    openQuickActions(for: item.tab)
                }
        )
        .accessibilityAction(named: Text("Actions rapides")) { openQuickActions(for: item.tab) }
        // Large Content Viewer : appui long = HUD agrandi de l'onglet, seul moyen
        // de lire le nom des onglets aux grandes tailles Dynamic Type pour les
        // malvoyants non-VoiceOver (A11Y-09) — d'autant que le dock n'a plus de libellé.
        .accessibilityShowsLargeContentViewer {
            Label(item.label, systemImage: item.icon)
        }
        .accessibilityLabel(badge > 0 ? "\(item.label), \(String(localized: "\(badge) conversation non lue"))" : item.label)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }

    private func select(_ tab: AppRouter.AppTab) {
        // Un glissé en cours ou tout juste fini a déjà choisi son onglet.
        guard scrubbedTab == nil, Date() >= tapsSuppressedUntil else { return }
        Haptics.selection()
        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
            selection = tab
        }
    }

    /// Glisser sur la rangée : la pastille et l'étiquette suivent le doigt, un
    /// retour haptique marque chaque onglet franchi, l'onglet est choisi au
    /// relâché (changer d'écran à chaque onglet survolé chargerait la carte
    /// pour rien). Comme dans l'app Claude, la page s'efface pendant le glissé
    /// (`SQDockScrubVeil`) et la nouvelle apparaît en fondu au relâché.
    /// Simultané : un simple toucher reste celui du bouton.
    private var scrubGesture: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .local)
            .updating($isScrubGestureActive) { _, active, _ in active = true }
            .onChanged { value in
                guard let index = Self.itemIndex(at: value.location.x, width: rowWidth, count: Self.items.count) else { return }
                let item = Self.items[index]
                guard scrubbedTab != item.tab else { return }
                if scrubbedTab != nil || item.tab != selection { Haptics.selection() }
                if scrubbedTab == nil {
                    // La page s'efface aussitôt : jamais l'étiquette d'un onglet
                    // posée sur la page d'un autre.
                    withAnimation(SQMotion.resolve(.easeOut(duration: 0.12), reduceMotion)) {
                        scroll.setScrubbing(true, icon: item.icon, tab: item.tab)
                    }
                }
                withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
                    scrubbedTab = item.tab
                    scroll.setScrubbing(true, icon: item.icon, tab: item.tab)
                }
            }
            .onEnded { value in finishScrub(at: value.location.x) }
    }

    /// Fin d'un glissé, une seule fois : l'onglet sous le doigt au relâché (le
    /// dernier survolé si le geste a été interrompu) devient l'onglet actif, et
    /// sa page apparaît en fondu sous le voile qui se retire.
    private func finishScrub(at x: CGFloat?) {
        guard let hovered = scrubbedTab else { return }
        let released = x.flatMap { Self.itemIndex(at: $0, width: rowWidth, count: Self.items.count) }.map { Self.items[$0].tab }
        tapsSuppressedUntil = Date().addingTimeInterval(0.5)
        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
            scrubbedTab = nil
            selection = released ?? hovered
        }
        withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) {
            scroll.setScrubbing(false)
        }
    }

    /// Nom de l'onglet survolé, au-dessus du doigt, pendant un glissé seulement.
    @ViewBuilder
    private var scrubLabel: some View {
        if let tab = scrubbedTab,
           let index = Self.items.firstIndex(where: { $0.tab == tab }),
           rowWidth > 0 {
            let slot = rowWidth / CGFloat(Self.items.count)
            // Centre borné : l'étiquette du premier et du dernier onglet ne sort pas de l'écran.
            let x = min(max(slot * (CGFloat(index) + 0.5), 48), rowWidth - 48)
            Text(Self.items[index].label)
                .font(SQFont.body(15, .semibold))
                .foregroundStyle(SQColor.onInk)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, SQSpace.md2)
                .padding(.vertical, SQSpace.sm)
                .background(Capsule().fill(SQColor.label))
                .position(x: x, y: -24)
                .transition(.opacity)
                .accessibilityHidden(true)
        }
    }

    private var widthReader: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { rowWidth = proxy.size.width }
                .onChangeCompat(of: proxy.size.width) { _, width in rowWidth = width }
        }
    }
}

/// Masquage du dock au défilement, en points (0 = déployé). Objet À PART, que
/// seul le dock observe : le routeur le porte sans le publier. Publier cette
/// position sur le routeur ferait recalculer toute l'interface à chaque image
/// du défilement (IOS-062).
@MainActor
final class SQDockScroll: ObservableObject {
    /// Course complète : la rangée, ses marges et l'indicateur home sortent de l'écran.
    static let hideDistance: CGFloat = 120

    @Published private(set) var offset: CGFloat = 0
    /// Vrai pendant un glissé sur la rangée : la page s'efface sous le dock.
    @Published private(set) var isScrubbing = false
    /// Symbole de l'onglet survolé, montré en grand et pâle sur la page effacée.
    @Published private(set) var scrubIcon: String?
    /// L'onglet survolé : le voile montre sa pilule d'action (lot 2 de la refonte).
    @Published private(set) var scrubTab: AppRouter.AppTab?

    /// 0 = déployé, 1 = masqué.
    var progress: CGFloat { offset / Self.hideDistance }

    /// Suit le doigt : le dock descend de ce que le contenu défile vers le bas et
    /// remonte d'autant vers le haut, borné entre déployé et masqué.
    func follow(_ delta: CGFloat) {
        let next = min(max(offset + delta, 0), Self.hideDistance)
        if next != offset { offset = next }
    }

    /// Au relâché : calé ouvert ou masqué, du côté le plus proche.
    func settle(_ animation: Animation?) {
        let target: CGFloat = offset > Self.hideDistance / 2 ? Self.hideDistance : 0
        guard target != offset else { return }
        withAnimation(animation) { offset = target }
    }

    func setScrubbing(_ scrubbing: Bool, icon: String? = nil, tab: AppRouter.AppTab? = nil) {
        if isScrubbing != scrubbing { isScrubbing = scrubbing }
        // L'icône reste le temps du fondu de sortie, puis change au glissé suivant.
        if scrubbing, let icon, scrubIcon != icon { scrubIcon = icon }
        if scrubbing, let tab, scrubTab != tab { scrubTab = tab }
    }

    /// Redéploie le dock (haut du contenu, changement d'onglet, écran poussé).
    func reveal(_ animation: Animation?) {
        guard offset != 0 else { return }
        withAnimation(animation) { offset = 0 }
    }
}

/// Voile posé entre les onglets et le dock : pendant un glissé sur la rangée,
/// la page s'efface sous le papier, l'icône de l'onglet survolé s'y pose en
/// grand et pâle (seuls le dock et l'étiquette restent), puis la nouvelle page
/// apparaît en fondu au relâché, comme dans l'app Claude.
/// N'observe que `SQDockScroll` : rien d'autre ne se recalcule.
struct SQDockScrubVeil: View {
    @ObservedObject var scroll: SQDockScroll
    /// Pilule d'action de chaque onglet qui en a une : montrée pour l'onglet survolé, à la
    /// place exacte de sa pilule, comme dans l'app Claude (lot 2 de la refonte, 16/12).
    var actions: [AppRouter.AppTab: SQTabQuickAction] = [:]

    var body: some View {
        // Présent pendant le glissé seulement. Posé en permanence avec une opacité nulle, ce
        // calque plein écran restait dans la hiérarchie : malgré allowsHitTesting(false) et
        // accessibilityHidden, les tests d'interface ne pouvaient plus toucher les éléments des
        // pages (isHittable faux) et l'audit d'accessibilité y voyait un nœud sans description.
        // Les fondus d'entrée et de sortie viennent des withAnimation du geste.
        if scroll.isScrubbing {
            ZStack {
                // Le papier et l'icône couvrent tout l'écran, barre d'état comprise.
                ZStack {
                    SQColor.bg
                    if let icon = scroll.scrubIcon {
                        Image(systemName: icon)
                            .symbolVariant(.fill)
                            .font(.system(size: 44, weight: .regular))
                            .foregroundStyle(SQColor.label.opacity(0.14))
                            .id(icon)
                            .transition(.opacity.combined(with: .scale(scale: 0.92)))
                            // Un peu au-dessus du centre, comme la page qu'elle annonce.
                            .padding(.bottom, SQDock.clearance)
                    }
                }
                .ignoresSafeArea()
                // La pilule reste dans la zone sûre, à la place exacte de celle de la page.
                Color.clear
                    .overlay(alignment: .bottomLeading) {
                        if let tab = scroll.scrubTab, let action = actions[tab] {
                            SQTabActionLabel(title: action.title, systemImage: action.systemImage)
                                .id(tab)
                                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomLeading)))
                                .padding(.leading, SQSpace.lg)
                                .padding(.bottom, SQDock.floatingOverlayInset(SQSpace.sm))
                        }
                    }
            }
            .transition(.opacity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Press = scale 0.94 (léger, comme le prototype).
private struct SQDockPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Fait suivre le défilement au dock SignalQuest : il descend avec le contenu,
/// remonte dès qu'on remonte, et se cale ouvert ou masqué quand le défilement
/// s'arrête. À appliquer sur le `ScrollView` racine de chaque onglet. iOS 18+
/// (API scroll geometry) ; avant, le dock reste déployé. Le dock se redéploie
/// en haut du contenu et dès que la racine quitte l'écran (push, onglet).
private struct SQDockAutoMinimize: ViewModifier {
    @EnvironmentObject private var router: AppRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// VoiceOver : le dock reste en place, un élément qui sort de l'écran au
    /// défilement serait introuvable.
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    /// Vrai pendant que le doigt pilote le défilement ou que son élan le
    /// prolonge. Un défilement programmé (retour en haut animé, restauration)
    /// ne déplace pas le dock.
    @State private var followsFinger = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), !SQDock.minimizesOnScroll {
            // Barre native (iOS 26+) : elle se rétracte seule. Seule la sonde de
            // présence reste : la barre native reste déployée sur un écran poussé.
            content.background(rootPresence)
        } else if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, newPhase in
                followsFinger = newPhase == .interacting || newPhase == .tracking || newPhase == .decelerating
                if newPhase == .idle {
                    router.dockScroll.settle(SQMotion.resolve(SQMotion.snappy, reduceMotion))
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                // Offset CLAMPÉ aux bornes du contenu : les rebonds élastiques
                // (haut comme bas) ne produisent ainsi aucun delta.
                let raw = geometry.contentOffset.y + geometry.contentInsets.top
                let maxOffset = max(
                    0,
                    geometry.contentSize.height + geometry.contentInsets.top
                        + geometry.contentInsets.bottom - geometry.containerSize.height
                )
                return min(max(raw, 0), maxOffset)
            } action: { oldOffset, newOffset in
                let delta = newOffset - oldOffset
                // Saut de layout (refresh, resize), pas un geste : ignorer.
                guard abs(delta) < 300 else { return }
                if newOffset <= 12 {
                    router.dockScroll.reveal(SQMotion.resolve(SQMotion.snappy, reduceMotion))
                    return
                }
                guard followsFinger, !voiceOverEnabled else { return }
                router.dockScroll.follow(delta)
            }
            .background(rootPresence)
        } else {
            content
        }
    }

    /// Écran poussé par-dessus la racine : il ne suit pas le défilement, le dock
    /// y reste donc déployé. Le signal : la racine quitte la fenêtre à la fin du push.
    private var rootPresence: some View {
        SQDockRootPresence { id, visible in
            router.setDockRoot(id, visible: visible)
            guard !visible else { return }
            router.dockScroll.reveal(nil)
        }
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// Prévient quand l'écran racine d'un onglet entre dans la fenêtre ou la
/// quitte (push d'un écran par-dessus, changement d'onglet).
private struct SQDockRootPresence: UIViewRepresentable {
    let onChange: (ObjectIdentifier, Bool) -> Void

    func makeUIView(context: Context) -> Probe { Probe(onChange: onChange) }
    func updateUIView(_ probe: Probe, context: Context) {
        probe.onChange = onChange
    }

    final class Probe: UIView {
        var onChange: (ObjectIdentifier, Bool) -> Void

        init(onChange: @escaping (ObjectIdentifier, Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // UIKit appelle ceci pendant une mise à jour SwiftUI (changement d'onglet,
            // push) : publier là sur le routeur déclenchait « Publishing changes from
            // within view updates ». Le signal part au tour suivant, dans l'ordre.
            let id = ObjectIdentifier(self)
            let visible = window != nil
            let onChange = onChange
            Task { @MainActor in onChange(id, visible) }
        }
    }
}

extension SQDock {
    /// Dégagement bas à réserver pour un contenu FLOTTANT posé sur une carte
    /// plein écran (légende, notice, contrôles) — pas pour un contenu scrollable,
    /// qui passe par `sqDockSafeArea()`.
    ///
    /// Avec la barre NATIVE Liquid Glass (iOS 26+), la safe area est DÉJÀ décalée
    /// par la barre : un petit dégagement suffit. Le dock SignalQuest est une
    /// simple superposition qui ne décale PAS la safe area — il faut réserver
    /// toute sa hauteur, sinon le contenu passe dessous et devient illisible.
    static var floatingContentInset: CGFloat {
        isInUse ? SQSpace.cardPadding + clearance : SQSpace.lg
    }

    /// Dégagement RESTANT à ajouter quand le contenu porte déjà une marge.
    ///
    /// Les vues concernées ont un `.padding(SQSpace.md/lg)` d'habillage : sans
    /// cette soustraction on cumulerait deux marges. Bornée à zéro, car avec la
    /// barre native l'inset vaut exactement `SQSpace.lg` — une soustraction nue
    /// donnerait alors un padding NÉGATIF, qui retire de l'espace au lieu d'en
    /// ajouter.
    static func floatingContentInset(subtracting existingPadding: CGFloat) -> CGFloat {
        max(0, floatingContentInset - existingPadding)
    }

    /// Le QA peut forcer le dock SignalQuest sur un OS qui aurait la barre native.
    static var usesLegacyDock: Bool {
        #if DEBUG
        AppEnvironment.usesLegacyDock
        #else
        false
        #endif
    }

    /// Vrai quand le dock SignalQuest remplace la barre système : toujours avant
    /// iOS 26 ; dès iOS 26, selon `SQFeatures.signalQuestDockEverywhere` ou le forçage QA.
    static var isInUse: Bool {
        if #available(iOS 26.0, *) {
            return usesLegacyDock || SQFeatures.signalQuestDockEverywhere
        }
        return true
    }

    /// Seul le dock SignalQuest suit le défilement (`sqDockAutoMinimize`) :
    /// la barre native d'iOS 26+ se rétracte d'elle-même (`tabBarMinimizeBehavior`).
    static var minimizesOnScroll: Bool { isInUse }
}

extension View {
    /// Réserve la place du dock flottant en bas des contenus scrollables.
    /// À appliquer autour de chaque `NavigationStack` d'onglet : tout l'arbre
    /// (racine + pushes) hérite du safe area étendu. `active = false` retire
    /// la réserve (dock masqué, ex. conversation).
    func sqDockSafeArea(_ active: Bool = true) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if active {
                Color.clear.frame(height: SQDock.clearance)
            }
        }
    }

    /// Le dock suit le défilement (voir `SQDockAutoMinimize`).
    func sqDockAutoMinimize() -> some View {
        modifier(SQDockAutoMinimize())
    }
}

/// Fond du dock : le papier plein sous les icônes, jusqu'au bord de l'écran, et
/// un fondu au-dessus de la rangée. Le contenu s'efface avant d'atteindre les
/// icônes au lieu d'être coupé net par un filet, et rien ne transparaît dessous.
private struct SQDockScrim: View {
    /// Hauteur du fondu, posé au-dessus du dock.
    static let fadeHeight: CGFloat = 28
    var fades = true

    var body: some View {
        VStack(spacing: 0) {
            if fades {
                LinearGradient(colors: [SQColor.bg.opacity(0), SQColor.bg], startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.fadeHeight)
            }
            SQColor.bg
        }
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Ce que propose l'appui long sur une icône de la barre : les récents de l'onglet (conversations,
/// sites consultés), puis ses actions « Nouveau… ». Construit au moment de l'appui.
struct SQDockQuickActions: Equatable {
    struct Item: Identifiable, Equatable {
        /// Suffixe de l'identifiant de test (`dock.quick.<id>`).
        let id: String
        /// Libellé déjà traduit, ou nom propre (une conversation, un site).
        let title: String
        var subtitle: String?
        let systemImage: String
        let perform: @MainActor () -> Void

        static func == (lhs: Item, rhs: Item) -> Bool {
            lhs.id == rhs.id && lhs.title == rhs.title && lhs.subtitle == rhs.subtitle && lhs.systemImage == rhs.systemImage
        }
    }

    var recents: [Item] = []
    var actions: [Item] = []

    var isEmpty: Bool { recents.isEmpty && actions.isEmpty }
}
