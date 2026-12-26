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
/// l'indicateur home ; les onglets restent au-dessus. La barre a la même forme sur les cinq
/// onglets (barre A du 22/12) : l'action de Communauté est un rond flottant au-dessus
/// (`SQCommunityComposeButton`), jamais un raccourcissement de la barre.
/// iPhone Duo : iOS range ses barres à la verticale, dans la bande de l'heure. Le dock fait pareil
/// (`sqDockEdge`, choix d'Alexandre du 26/12), mêmes gestes, et la page garde toute sa hauteur.
struct SQDock: View {
    @Binding var selection: AppRouter.AppTab
    /// Conversations non lues sur l’onglet Messages.
    var messagesBadge: Int = 0
    /// Position de masquage, observée par le dock SEUL (voir `SQDockScroll`).
    @ObservedObject var scroll: SQDockScroll
    /// Appui long sur une icône (lot 2 de la refonte, façon Claude) : les récents de l'onglet,
    /// puis ses actions « Nouveau… », dans une carte posée au-dessus de la barre. Le doigt peut
    /// ensuite glisser sur la barre : la carte suit l'icône survolée et change de contenu, ou
    /// monter sur la carte et se relâcher sur une action. Lu au moment de l'appui, jamais au rendu.
    var quickActions: ((AppRouter.AppTab) -> SQDockQuickActions)?
    private enum Touch {
        case idle, waiting(AppRouter.AppTab), scrubbing, menu
    }
    @GestureState private var accessibleDragActive = false
    @State private var touch: Touch = .idle
    @State private var longPressTask: Task<Void, Never>?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Réglage Liquid Glass (lot 4) : la rangée flotte dans une capsule de verre, sans fond papier.
    @Environment(\.sqUsesLiquidGlass) private var usesGlass
    @Environment(\.sqDockEdge) private var edge
    @Namespace private var pillSpace
    /// Onglet sous le doigt pendant un glissé ; nil hors glissé.
    @State private var scrubbedTab: AppRouter.AppTab?
    // Déplacement local au dock. Le reste de l’application ne reçoit que les changements d’onglet.
    @State private var lensContact: CGFloat?
    /// Cadre de la rangée d'icônes, en coordonnées de l'écran : le geste et la carte s'y repèrent.
    @State private var rowFrame: CGRect = .zero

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

    /// Espace gardé en Liquid Glass entre la fin d'une page et la capsule.
    static let glassGap: CGFloat = 44

    /// Barre verticale (iPhone Duo) : la place et la taille de la barre d'onglets d'iOS 27.1 au même
    /// endroit, mesurées le 26/12. 24 pt du bord et du bas de l'écran, centrée sous l'heure.
    static let sideMargin: CGFloat = SQSpace.xxl
    static let sideLength: CGFloat = 262
    /// Longueur que se partagent ses cinq icônes.
    static let sideContentLength: CGFloat = sideLength - 2 * SQSpace.xs

    /// Hauteur de la rangée d'icônes.
    static let rowHeight: CGFloat = 52

    /// Marge entre la rangée d'icônes et le bas de la zone sûre.
    static let rowBottomPadding: CGFloat = SQSpace.xs

    /// Liquid Glass sur un écran sans indicateur d'accueil (iPhone 8, SE, iPad à bouton) : la
    /// capsule de verre remonte à 12 pt du bord, comme sur les côtés, au lieu de 4 (choix
    /// d'Alexandre du 17/12). En Halo, la barre à plat reste posée à ras. Rien tant que le bas
    /// de l'écran n'est pas mesuré (`sqScreenBottomInset`).
    static func bottomLift(usesGlass: Bool, screenBottomInset: CGFloat?) -> CGFloat {
        guard usesGlass, screenBottomInset == 0 else { return 0 }
        return SQSpace.md - rowBottomPadding
    }

    /// Place que gardent les écrans d'un onglet sous leur contenu (`sqDockNavigationReserve`) : le
    /// dock, son fondu, pour que le dernier élément d'une page reste entier au bout du défilement,
    /// et sa remontée éventuelle.
    static func reservedHeight(usesGlass: Bool, screenBottomInset: CGFloat?, edge: HorizontalEdge? = nil) -> CGFloat {
        // Barre sur le côté : rien ne se pose sous la page.
        guard edge == nil else { return SQSpace.xl }
        return clearance + (usesGlass ? glassGap : SQDockScrim.fadeHeight)
            + bottomLift(usesGlass: usesGlass, screenBottomInset: screenBottomInset)
    }

    /// Marge basse d'une rangée de commandes de `controlHeight` posée à côté du dock (le pied de
    /// « ton espace ») : ses commandes se centrent sur les icônes du dock. Le pied avait ses propres
    /// marges et tombait 4 pt plus bas (avis d'un utilisateur sur iPhone 8, 17/12).
    static func alignedBottomPadding(controlHeight: CGFloat, lift: CGFloat) -> CGFloat {
        lift + rowBottomPadding + max(0, rowHeight - controlHeight) / 2
    }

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

    /// L'onglet mis en avant : celui de la carte d'actions, puis celui sous le doigt pendant un
    /// glissé, sinon l'onglet actif.
    private var highlighted: AppRouter.AppTab { scroll.menu?.tab ?? scrubbedTab ?? selection }

    /// L'appui long et le glissé entre onglets utilisent toujours la rangée déployée.
    private var glassProgress: CGFloat {
        guard usesGlass, scroll.menu == nil, !scroll.isScrubbing, scrubbedTab == nil else { return 0 }
        if reduceMotion { return scroll.progress > 0.5 ? 1 : 0 }
        return scroll.progress
    }

    var body: some View {
        let _ = SQRenderProbe.hit("dock")
        if let edge {
            sideBar(edge)
        } else {
            bottomBar
        }
    }

    /// La barre rangée par iOS sur un côté de l'écran, sous l'heure. Elle ne prend rien à la page :
    /// ni voile, ni repli au défilement.
    private func sideBar(_ edge: HorizontalEdge) -> some View {
        // En Halo, la pastille de l'onglet actif est plus large que la capsule de verre ; même centre.
        let width = usesGlass ? SQGlassDockLayout.diameter : 60
        let margin = Self.sideMargin - (width - SQGlassDockLayout.diameter) / 2
        return row(glass: nil)
            .frame(width: width)
            .background(frameReader.frame(height: Self.sideContentLength))
            .background {
                // Halo, sur la Carte : la carte va jusqu'au bord, les icônes gardent un fond à elles.
                if !usesGlass && selection == .map && !scroll.isScrubbing {
                    Capsule().fill(SQColor.surface)
                        .frame(width: SQGlassDockLayout.diameter + SQSpace.sm2)
                        .sqShadowSoft()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Navigation principale")
            .accessibilityIdentifier("main.navigation")
            .padding(edge == .leading ? .leading : .trailing, margin)
            .padding(.bottom, Self.sideMargin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .leading ? .bottomLeading : .bottomTrailing)
            .ignoresSafeArea(.container, edges: [.bottom, .horizontal])
    }

    private var bottomBar: some View {
        let progress = glassProgress
        let fades = selection != .map && !scroll.isScrubbing
        return Group {
            if usesGlass {
                GeometryReader { proxy in
                    let layout = SQGlassDockLayout(containerWidth: proxy.size.width, progress: progress)
                    row(glass: layout)
                        .position(x: layout.centerX, y: proxy.size.height / 2)
                        // Le verre suit le doigt, même si un geste rapide saute plusieurs positions.
                        .animation(reduceMotion ? nil : .interactiveSpring(response: 0.18, dampingFraction: 1),
                                   value: progress)
                        // Mesurer la rangée déployée hors de l’animation garde les gestes stables.
                        .background(frameReader
                            .frame(width: layout.expandedContentWidth, height: SQGlassDockLayout.diameter)
                            .allowsHitTesting(false))
                }
                .frame(height: Self.rowHeight)
            } else {
                row(glass: nil)
                    .background(frameReader)
                    .padding(.horizontal, SQSpace.md)
            }
        }
        .padding(.top, SQSpace.sm)
        .padding(.bottom, Self.rowBottomPadding)
        // Sur iPad, les onglets restent groupés au centre de la barre.
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        // Sur la carte, pas de fondu : il recouvrirait la mention légale « Plans »,
        // qu'Apple impose lisible juste au-dessus du dock.
        // Page effacée (glissé, carte d'actions) : pas de fondu, il estompait le bas de la carte.
        // En Liquid Glass, la page passe sous la capsule et s'éteint doucement vers le bord, comme sous
        // la barre d'iOS 27 (choix d'Alexandre du 26/12 ; le voile plein du 23/12 dessinait une bande unie).
        .background(SQDockScrim(fades: fades, soft: usesGlass)
            .padding(.top, fades && !usesGlass ? -SQDockScrim.fadeHeight : 0)
            .opacity(usesGlass && !fades ? 0 : 1))
        // Halo descend avec le contenu. Le verre se rétracte vers la gauche à hauteur constante.
        .offset(y: usesGlass ? 0 : scroll.offset)
        .opacity(usesGlass ? 1 : 1 - scroll.progress * 0.4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Navigation principale")
        .accessibilityIdentifier("main.navigation")
    }

    /// La rangée conserve sa largeur interne. Les symboles rejoignent le centre mobile du verre.
    private func row(glass: SQGlassDockLayout?) -> some View {
        let items = Self.items
        let folding = (glass?.progress ?? 0) > 0
        let opacity = glass?.inactiveOpacity ?? 1
        // Au repos et pendant les actions rapides, les cinq icônes restent seules.
        let length = edge == nil ? glass?.expandedContentWidth : usesGlass ? Self.sideContentLength : nil
        let lens = length.flatMap { length -> SQDockLens? in
            guard scrubbedTab != nil, !folding, scroll.menu == nil else { return nil }
            return SQDockLens(contentWidth: length, count: items.count,
                       index: items.firstIndex(where: { $0.tab == highlighted }) ?? 0,
                       contact: lensContact, reduceMotion: reduceMotion)
        }
        let stack = edge == nil ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return stack {
            ForEach(Array(items.enumerated()), id: \.element.tab) { index, item in
                let active = item.tab == selection
                dockItem(item, index: index, lens: lens, folding: folding, badgeOpacity: opacity)
                    .transition(.identity)
                    .scaleEffect(active ? 1 : 0.72 + 0.28 * CGFloat(opacity))
                    .opacity(active ? 1 : opacity)
                    .offset(x: glass?.itemOffset(at: index, count: items.count) ?? 0)
            }
        }
        .frame(width: glass?.expandedContentWidth,
               height: edge != nil ? Self.sideContentLength : glass == nil ? Self.rowHeight : SQGlassDockLayout.diameter)
        .background(alignment: edge == nil ? .leading : .top) {
            if let lens {
                let shift = CGPoint(x: lens.center - lens.width / 2, y: lens.lift)
                SQGlassDockSelection(active: lens.active)
                    .frame(width: edge == nil ? lens.width : lens.height, height: edge == nil ? lens.height : lens.width)
                    .offset(offset(along: shift.x, across: shift.y))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    // Même durée de vie que le masque noir. En sombre, un fondu
                    // sur le verre seul laisserait une icône blanche sur fond clair.
                    .transition(.identity)
            }
        }
        // Le suivi du doigt est direct. La variation de taille se fait avec la
        // distance au doigt. La sélection ponctuelle garde son animation.
        .animation(SQMotion.resolve(usesGlass ? SQMotion.fast : SQMotion.snappy, reduceMotion),
                   value: usesGlass && lensContact != nil ? nil : highlighted)
        .frame(width: edge == nil ? glass?.width : SQGlassDockLayout.diameter,
               height: edge == nil ? nil : Self.sideLength)
        .modifier(SQGlassRowCapsule())
        .overlay(alignment: .topLeading) { scrubLabel }
        .contentShape(Rectangle())
        .overlay {
            if !folding && !dynamicTypeSize.isAccessibilitySize {
                SQDockTouchLayer(onEvent: handleTouch)
                    .accessibilityHidden(true)
            }
        }
        .simultaneousGesture(accessibleScrub, including: dynamicTypeSize.isAccessibilitySize ? .all : .subviews)
        .onChangeCompat(of: accessibleDragActive) { _, active in
            if !active {
                Task { @MainActor in
                    if !accessibleDragActive && dynamicTypeSize.isAccessibilitySize && scrubbedTab != nil {
                        handleTouch(.cancelled)
                    }
                }
            }
        }
        .onDisappear { handleTouch(.cancelled) }
        .allowsHitTesting(!folding)
        .overlay {
            if folding {
                // Une seule cible tactile, sans second symbole ni deuxième couche de verre.
                Button {
                    Haptics.light()
                    scroll.revealFromTap(SQMotion.resolve(SQMotion.snappy, reduceMotion))
                } label: {
                    Color.clear.contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(items.first { $0.tab == selection }?.label ?? items[0].label))
                .accessibilityHint(Text("Affiche la barre"))
                .accessibilityIdentifier("dock.collapsed")
            }
        }
    }

    /// Un décalage le long de la barre, et en travers (vers la page), quel que soit son sens.
    private func offset(along: CGFloat, across: CGFloat) -> CGSize {
        switch edge {
        case nil: return CGSize(width: along, height: across)
        case .leading?: return CGSize(width: -across, height: along)
        case .trailing?: return CGSize(width: across, height: along)
        }
    }

    /// La place d'un point de l'écran le long de la barre.
    private func position(of point: CGPoint) -> CGFloat {
        edge == nil ? point.x - rowFrame.minX : point.y - rowFrame.minY
    }

    private var rowLength: CGFloat { edge == nil ? rowFrame.width : rowFrame.height }

    @ViewBuilder
    private func dockItem(_ item: Item, index: Int, lens: SQDockLens?,
                          folding: Bool, badgeOpacity: Double) -> some View {
        let isActive = selection == item.tab
        let isHighlighted = highlighted == item.tab
        let badge = item.tab == .messages ? messagesBadge : 0
        let label = ZStack(alignment: .topTrailing) {
            if let lens {
                lensSymbol(item, index: index, lens: lens).transition(.identity)
            } else {
                Image(systemName: item.icon)
                    .symbolVariant(isHighlighted ? .fill : .none)
                    .font(.system(size: 21, weight: isHighlighted ? .semibold : .regular))
                    .frame(width: 30, height: 30)
                    .transition(.identity)
            }
            if badge > 0 {
                SQCountBadge(count: badge, fill: usesGlass ? SQColor.brandRed : SQColor.label,
                             ink: usesGlass ? SQColor.onAccent : SQColor.bg)
                    .fixedSize(horizontal: usesGlass, vertical: usesGlass)
                    .opacity(badgeOpacity)
                    .offset(x: 12, y: -5)
            }
        }
        // Même un « 99+ » plus large que l’image ne décale pas Messages dans le cercle.
        .frame(width: usesGlass ? 30 : nil, alignment: .trailing)
        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: edge == nil ? nil : .infinity)
        .foregroundStyle(isHighlighted ? SQColor.label : SQColor.dockInactive)
        .background {
            // Le verre a une seule lentille mobile pour la rangée entière.
            if isHighlighted && !usesGlass {
                Capsule()
                    .fill(SQColor.chip)
                    .frame(width: edge == nil ? 60 : 52, height: 44)
                    .matchedGeometryEffect(id: "dock.pill", in: pillSpace)
            }
        }
        .contentShape(Rectangle())

        // Les icônes suivent le verre. La commande de réouverture est alors le seul bouton.
        if folding {
            label.accessibilityHidden(true)
        } else {
            Button { select(item.tab) } label: { label }
                .buttonStyle(SQDockPressStyle())
                // Appui long : la carte des actions rapides (voir `handleTouch`). Aux tailles
                // d'accessibilité, l'appui long reste au Large Content Viewer ; l'action VoiceOver demeure.
                .accessibilityAction(named: Text("Actions rapides")) { _ = openMenu(for: item.tab) }
                // Large Content Viewer : appui long = HUD agrandi de l'onglet, seul moyen
                // de lire le nom des onglets aux grandes tailles Dynamic Type pour les
                // malvoyants non-VoiceOver (A11Y-09) — d'autant que le dock n'a plus de libellé.
                .accessibilityShowsLargeContentViewer {
                    Label(item.label, systemImage: item.icon)
                }
                .accessibilityLabel(badge > 0 ? "\(item.label), \(String(localized: "\(badge) conversation non lue"))" : item.label)
                .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        }
    }

    /// Les deux tracés occupent exactement la même case. La découpe a lieu
    /// après le zoom ; le noir suit le verre, sans bascule au milieu d’un onglet.
    private func lensSymbol(_ item: Item, index: Int, lens: SQDockLens) -> some View {
        let scale = lens.scale(at: index)
        let shift = offset(along: lens.attraction(at: index), across: lens.lift * lens.proximity(at: index))
        let slot = edge == nil ? CGSize(width: lens.slot, height: SQGlassDockLayout.diameter)
            : CGSize(width: SQGlassDockLayout.diameter, height: lens.slot)
        let mask = SQDockLensMask(lens: lens, index: index, edge: edge)
        return ZStack {
            Image(systemName: item.icon)
                .symbolVariant(.none)
                .font(.system(size: 21, weight: .regular))
                .foregroundStyle(SQColor.dockInactive)
                .scaleEffect(scale)
                .offset(shift)
                .frame(width: slot.width, height: slot.height)
                .clipShape(mask.inverse, style: FillStyle(eoFill: true))
            Image(systemName: item.icon)
                .symbolVariant(.fill)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(.black)
                .scaleEffect(scale)
                .offset(shift)
                .frame(width: slot.width, height: slot.height)
                .clipShape(mask)
        }
        .frame(width: 30, height: 30)
        .transaction { $0.animation = nil }
        .accessibilityHidden(true)
    }

    private func select(_ tab: AppRouter.AppTab) {
        Haptics.selection()
        // Carte ouverte : toucher une icône la referme et ouvre l'onglet.
        if scroll.menu != nil {
            withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { scroll.closeMenu() }
        }
        // Sans animation : seule la pastille de la barre glisse, par son animation locale (`row`).
        // Animer `selection` animait toute la nouvelle page et ce qui en dépend, d'où des changements
        // d'onglet peu fluides (retour d'Alexandre du 17/12) ; une barre d'onglets d'iOS ne le fait pas.
        selection = tab
    }

    /// L'onglet sous un point de l'écran, si le point est à hauteur de la barre (ou juste au-dessus,
    /// du côté de la page quand la barre est verticale).
    private func tab(atScreen point: CGPoint, slack: CGFloat = 28) -> AppRouter.AppTab? {
        let isOnBar: Bool
        switch edge {
        case nil: isOnBar = point.y >= rowFrame.minY - slack
        case .leading?: isOnBar = point.x <= rowFrame.maxX + slack
        case .trailing?: isOnBar = point.x >= rowFrame.minX - slack
        }
        guard rowLength > 0, isOnBar else { return nil }
        return Self.itemIndex(at: position(of: point), width: rowLength, count: Self.items.count)
            .map { Self.items[$0].tab }
    }

    /// Centre d'une icône, en coordonnées de l'écran : la carte s'y ancre.
    private func anchor(of tab: AppRouter.AppTab) -> CGPoint {
        let index = Self.items.firstIndex { $0.tab == tab } ?? 0
        let along = rowLength / CGFloat(Self.items.count) * (CGFloat(index) + 0.5)
        return edge == nil ? CGPoint(x: rowFrame.minX + along, y: rowFrame.midY)
            : CGPoint(x: rowFrame.midX, y: rowFrame.minY + along)
    }

    /// Ouvre (ou déplace) la carte sur un onglet. Une ouverture exige des actions ; pendant un
    /// glissé, un onglet sans actions garde la page effacée, sans carte.
    @discardableResult
    private func openMenu(for tab: AppRouter.AppTab, allowEmpty: Bool = false) -> Bool {
        guard let quickActions, let item = Self.items.first(where: { $0.tab == tab }) else { return false }
        let content = quickActions(tab)
        guard allowEmpty || !content.isEmpty else { return false }
        if scroll.menu == nil {
            Haptics.medium()
            withAnimation(SQMotion.resolve(.easeOut(duration: 0.12), reduceMotion)) {
                scroll.setScrubbing(true, icon: item.icon, tab: tab)
            }
        }
        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
            let anchor = anchor(of: tab)
            scroll.showMenu(SQDockScroll.Menu(tab: tab, content: content, anchorX: anchor.x, anchorY: anchor.y))
            scroll.setScrubbing(true, icon: item.icon, tab: tab)
        }
        return true
    }

    /// En très grand texte l’appui long appartient à la loupe système.
    private var accessibleScrub: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .updating($accessibleDragActive) { _, state, _ in state = true }
            .onChanged { scrub(at: $0.location) }
            .onEnded { finishScrub(at: position(of: $0.location)) }
    }

    private func handleTouch(_ event: SQDockTouchLayer.Event) {
        switch event {
        case .began(let point, let elapsed):
            guard let tab = tab(atScreen: point) else { return }
            touch = .waiting(tab)
            if scroll.menu == nil && quickActions != nil {
                longPressTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(max(0, 0.38 - elapsed)))
                    guard !Task.isCancelled, case .waiting(let initial) = touch,
                          openMenu(for: initial) else { return }
                    touch = .menu
                }
            }
        case .moved(let point, let duration):
            resolveHold(duration)
            longPressTask?.cancel()
            if scroll.menu != nil {
                touch = .menu
                trackMenu(at: point, moved: true)
            } else {
                touch = .scrubbing
                scrub(at: point)
            }
        case .ended(let point, let duration):
            defer { endTouch() }
            resolveHold(duration)
            switch touch {
            case .waiting(let tab): select(tab)
            case .scrubbing: finishScrub(at: position(of: point))
            case .menu:
                trackMenu(at: point, moved: true)
                releaseOnMenu()
            case .idle: break
            }
        case .cancelled:
            lensContact = nil
            scrubbedTab = nil
            scroll.closeMenu()
            endTouch()
        }
    }

    // Sur les écrans sans marge basse, iOS peut différer la remise du
    // toucher du bord. L’horodatage physique reste la référence au relâché.
    private func resolveHold(_ duration: TimeInterval) {
        if duration >= 0.38, case .waiting(let tab) = touch,
           scroll.menu == nil, openMenu(for: tab) {
            touch = .menu
        }
    }

    private func endTouch() {
        longPressTask?.cancel()
        longPressTask = nil
        touch = .idle
    }

    /// Glissé simple, sans carte : la pastille suit le doigt et la page s'efface.
    private func scrub(at point: CGPoint) {
        guard let index = Self.itemIndex(at: position(of: point), width: rowLength, count: Self.items.count) else { return }
        let item = Self.items[index]
        if usesGlass && !reduceMotion {
            lensContact = min(rowLength, max(0, position(of: point)))
        }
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

    /// Carte ouverte, doigt posé : une rangée de la carte sous le doigt est mise en avant ; à
    /// hauteur de la barre, la carte passe à l'onglet survolé (pas pour un simple toucher).
    private func trackMenu(at point: CGPoint, moved: Bool) {
        if let id = scroll.menuRowFrames.first(where: { $0.value.contains(point) })?.key {
            if scroll.highlightedItemId != id {
                Haptics.selection()
                scroll.highlightedItemId = id
            }
            return
        }
        if scroll.highlightedItemId != nil { scroll.highlightedItemId = nil }
        guard moved, let tab = tab(atScreen: point), tab != scroll.menu?.tab else { return }
        Haptics.selection()
        openMenu(for: tab, allowEmpty: true)
    }

    /// Relâché, carte ouverte : sur une action, elle part ; après un appui long ou un glissé, la
    /// carte reste ouverte ; un simple toucher d'icône est laissé au bouton.
    private func releaseOnMenu() {
        if let id = scroll.highlightedItemId, let item = scroll.menu?.content.item(id: id) {
            withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { scroll.closeMenu() }
            item.perform()
            return
        }
        if scroll.menu?.content.isEmpty == true {
            withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { scroll.closeMenu() }
        }
    }

    /// Fin d'un glissé, une seule fois : l'onglet sous le doigt au relâché (le
    /// dernier survolé si le geste a été interrompu) devient l'onglet actif, et
    /// sa page apparaît en fondu sous le voile qui se retire.
    private func finishScrub(at x: CGFloat?) {
        guard let hovered = scrubbedTab else { return }
        let released = x.flatMap { Self.itemIndex(at: $0, width: rowLength, count: Self.items.count) }.map { Self.items[$0].tab }
        // Clore le geste avant de changer de pile. Un changement de TabView
        // peut interrompre les transitions SwiftUI en cours sur la page quittée.
        lensContact = nil
        scrubbedTab = nil
        scroll.setScrubbing(false)
        selection = released ?? hovered
    }

    /// Nom de l'onglet survolé, au-dessus du doigt, pendant un glissé seulement.
    @ViewBuilder
    private var scrubLabel: some View {
        if let tab = scrubbedTab,
           let index = Self.items.firstIndex(where: { $0.tab == tab }),
           rowLength > 0 {
            let slot = rowLength / CGFloat(Self.items.count)
            let point = lensContact ?? (slot * (CGFloat(index) + 0.5))
            let label = Text(Self.items[index].label)
                .font(SQFont.body(15, .semibold))
                .foregroundStyle(SQColor.onInk)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, SQSpace.md2)
                .padding(.vertical, SQSpace.sm)
                .background(Capsule().fill(SQColor.label))
            Group {
                if let edge {
                    // À côté du doigt, vers la page : son bord touche la barre, quelle que soit sa longueur.
                    Color.clear.frame(width: 0, height: 0)
                        .overlay(alignment: edge == .leading ? .leading : .trailing) { label }
                        .position(x: edge == .leading ? SQGlassDockLayout.diameter + SQSpace.xl : -SQSpace.xl,
                                  y: point + (usesGlass ? SQSpace.xs : 0))
                } else {
                    // Centre borné : l'étiquette du premier et du dernier onglet ne sort pas de l'écran.
                    let margin: CGFloat = usesGlass ? 66 : 48
                    label.position(x: min(max(point, margin), max(margin, rowLength - margin)), y: usesGlass ? -34 : -24)
                }
            }
            .transition(.opacity)
            .accessibilityHidden(true)
        }
    }

    private var frameReader: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            Color.clear
                .onAppear { rowFrame = frame }
                .onChangeCompat(of: frame) { _, frame in rowFrame = frame }
        }
    }
}

/// Coordonnées dans la rangée déployée, indépendantes des marges de l'écran.
/// La lentille suit le point de contact. En mouvement réduit, elle marque
/// simplement le centre de l’onglet survolé, sans soulèvement ni zoom.
struct SQDockLens: Equatable {
    let center: CGFloat
    let width: CGFloat
    let height: CGFloat
    let slot: CGFloat
    let active: Bool

    init(contentWidth: CGFloat, count: Int, index: Int, contact: CGFloat?, reduceMotion: Bool) {
        let span = max(0, contentWidth)
        let step = span / CGFloat(max(1, count))
        let resting = (CGFloat(index) + 0.5) * step
        let lifted = !reduceMotion && contact != nil
        slot = step
        active = lifted
        let diameter = lifted ? min(86, max(60, step)) : min(80, step - 4)
        width = min(span, max(0, diameter))
        height = lifted ? 60 : 42
        let point = lifted ? (contact ?? resting) : resting
        center = min(span - width / 2, max(width / 2, point))
    }

    var lift: CGFloat { active ? -4 : 0 }

    func proximity(at index: Int) -> CGFloat {
        guard active && slot > 0 else { return 0 }
        let distance = abs((CGFloat(index) + 0.5) * slot - center)
        let t = max(0, 1 - distance / (slot * 0.91))
        return t * t * (3 - 2 * t)
    }

    func scale(at index: Int) -> CGFloat { 1 + proximity(at: index) * 0.38 }

    func attraction(at index: Int) -> CGFloat {
        (center - (CGFloat(index) + 0.5) * slot) * proximity(at: index) * 0.22
    }
}


/// La même capsule que la lentille, exprimée dans le repère de chaque icône.
struct SQDockLensMask: Shape {
    let lens: SQDockLens
    let index: Int
    /// Côté de la barre verticale ; nil quand elle est en bas.
    var edge: HorizontalEdge?
    var inverted = false

    var inverse: Self { Self(lens: lens, index: index, edge: edge, inverted: true) }

    func path(in rect: CGRect) -> Path {
        let start = lens.center - CGFloat(index) * lens.slot - lens.width / 2
        let frame: CGRect
        if let edge {
            frame = CGRect(x: rect.midX + (edge == .leading ? -lens.lift : lens.lift) - lens.height / 2,
                           y: rect.minY + start, width: lens.height, height: lens.width)
        } else {
            frame = CGRect(x: rect.minX + start, y: rect.midY + lens.lift - lens.height / 2,
                           width: lens.width, height: lens.height)
        }
        var shape = Path()
        if inverted { shape.addRect(rect) }
        shape.addPath(Capsule().path(in: frame))
        return shape
    }
}

/// Le bord gauche du verre reste fixe, y compris dans la colonne centrée de l’iPad.
struct SQGlassDockLayout {
    static let diameter: CGFloat = 50
    private let sideInset: CGFloat
    let progress: CGFloat
    let expandedContentWidth: CGFloat
    let width: CGFloat
    var centerX: CGFloat { sideInset + width / 2 }

    init(containerWidth: CGFloat, progress: CGFloat) {
        // Même ancrage sur les cinq onglets : la barre ne change jamais de forme.
        sideInset = 23
        let expanded = max(Self.diameter, containerWidth - 2 * sideInset)
        self.progress = min(1, max(0, progress))
        expandedContentWidth = expanded - 2 * SQSpace.xs
        width = expanded + (Self.diameter - expanded) * self.progress
    }

    /// Les autres icônes s’effacent avant de se superposer à l’onglet actif.
    var inactiveOpacity: Double {
        let t = min(1, max(0, (Double(progress) - 0.12) / 0.51))
        return 1 - t * t * (3 - 2 * t)
    }

    func itemOffset(at index: Int, count: Int) -> CGFloat {
        let center = (CGFloat(index) + 0.5) / CGFloat(count)
        return (0.5 - center) * expandedContentWidth * progress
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

    /// Carte des actions rapides d'un onglet, ancrée au-dessus de son icône.
    struct Menu: Equatable {
        let tab: AppRouter.AppTab
        let content: SQDockQuickActions
        /// Centre de l'icône, en coordonnées de l'écran.
        let anchorX: CGFloat
        var anchorY: CGFloat = 0
    }

    /// Carte ouverte ; nil sinon. La page reste effacée tant qu'elle l'est.
    @Published private(set) var menu: Menu?
    /// Action sous le doigt pendant qu'il glisse sur la carte.
    @Published var highlightedItemId: String?
    /// Cadres des rangées de la carte, en coordonnées de l'écran : lus par le geste du dock,
    /// jamais affichés, donc pas publiés.
    var menuRowFrames: [String: CGRect] = [:]

    func showMenu(_ menu: Menu) {
        if self.menu != menu {
            if self.menu?.tab != menu.tab { highlightedItemId = nil }
            self.menu = menu
        }
    }

    /// Referme la carte et rend la page.
    func closeMenu() {
        menu = nil
        highlightedItemId = nil
        menuRowFrames = [:]
        setScrubbing(false)
    }

    /// 0 = déployé, 1 = masqué.
    var progress: CGFloat { offset / Self.hideDistance }

    // Un toucher pendant la décélération garde la barre ouverte jusqu’au geste suivant.
    private var revealedByTap = false

    func revealFromTap(_ animation: Animation?) {
        revealedByTap = true
        reveal(animation)
    }

    func beginGesture() {
        revealedByTap = false
    }

    /// Suit le doigt : le dock descend de ce que le contenu défile vers le bas et
    /// remonte d'autant vers le haut, borné entre déployé et masqué.
    func follow(_ delta: CGFloat) {
        guard !revealedByTap else { return }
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
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.sqFitsTwoColumns) private var fitsTwoColumns
    @Environment(\.sqDockEdge) private var edge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Pilule d'action de chaque onglet qui en a une : montrée pour l'onglet survolé, à la
    /// place exacte de sa pilule, comme dans l'app Claude (lot 2 de la refonte, 16/12).
    @ObservedObject var registry: SQTabActionRegistry

    @State private var retainForFade = false

    var body: some View {
        // Animer l’opacité d’une vue existante. Une transition de retrait
        // interrompue par TabView pouvait laisser la page derrière le papier.
        // On retire réellement la vue après le fondu, sans cible tactile cachée.
        ZStack {
            if scroll.isScrubbing || retainForFade {
                cover
                    .allowsHitTesting(scroll.menu != nil && scroll.isScrubbing)
                    .opacity(scroll.isScrubbing ? 1 : 0)
                    .animation(SQMotion.resolve(SQMotion.fast, reduceMotion), value: scroll.isScrubbing)
                    .transition(.identity)
            }
        }
        .task(id: scroll.isScrubbing) {
            if scroll.isScrubbing {
                retainForFade = !reduceMotion
            } else if retainForFade {
                do { try await Task.sleep(for: .milliseconds(185)) } catch { return }
                guard !Task.isCancelled, !scroll.isScrubbing else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { retainForFade = false }
            }
        }
    }

    private var cover: some View {
        ZStack {
            // Le papier et l'icône couvrent tout l'écran, barre d'état comprise. Carte ouverte,
            // un toucher sur la page effacée la referme.
            ZStack {
                // Papier plein : la page ne transparaît plus sous l'icône (retour d'Alexandre du 17/12).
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
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { scroll.closeMenu() }
            }
            .allowsHitTesting(scroll.menu != nil)
            .accessibilityHidden(true)
            // Dans la zone sûre : la pilule à la place exacte de celle de la page, ou la carte
            // des actions rapides au-dessus de l'icône pressée.
            GeometryReader { proxy in
                let frame = proxy.frame(in: .global)
                ZStack(alignment: .bottomLeading) {
                    Color.clear
                    if let menu = scroll.menu, let edge {
                        if !menu.content.isEmpty {
                            // Barre verticale : à côté de l'icône, du côté de la page, bas aligné sur elle.
                            SQDockQuickMenu(scroll: scroll, menu: menu)
                                .frame(width: SQDockQuickMenu.width(in: proxy.size.width))
                                .padding(.horizontal, SQSpace.sm)
                                .frame(maxWidth: .infinity, alignment: edge == .leading ? .leading : .trailing)
                                .padding(.bottom, SQDockQuickMenu.bottom(anchorY: menu.anchorY, containerMaxY: frame.maxY))
                                .id(menu.tab)
                                .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: edge == .leading ? .leading : .trailing)))
                        }
                    } else if let menu = scroll.menu {
                        if !menu.content.isEmpty {
                            SQDockQuickMenu(scroll: scroll, menu: menu)
                                .frame(width: SQDockQuickMenu.width(in: proxy.size.width))
                                .offset(x: SQDockQuickMenu.leading(anchorX: menu.anchorX - frame.minX,
                                                                   containerWidth: proxy.size.width))
                                // Juste au-dessus des icônes, comme dans Claude : pas au-dessus du
                                // fondu, où se pose la pilule (elle flottait trop haut, 16/12).
                                .padding(.bottom, SQDock.clearance + SQSpace.xs)
                                .id(menu.tab)
                                .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                        }
                    } else if edge != nil {
                        // L'action de l'onglet survolé est dans la bande, avec la barre (`SQSideAction`).
                        EmptyView()
                    } else if let tab = scroll.scrubTab, tab == .community, let action = registry.previews[tab] {
                        // Communauté : le rond carmin, à sa place au-dessus de la barre.
                        SQComposeFabLabel(systemImage: action.systemImage)
                            .id(tab)
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
                            .padding(.trailing, SQCommunityComposeButton.trailing(regular: horizontalSize == .regular))
                            .frame(maxWidth: SQCommunityComposeButton.maxWidth(regular: horizontalSize == .regular),
                                   alignment: .trailing)
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, SQCommunityComposeButton.bottomInset)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    } else if let tab = scroll.scrubTab, let action = registry.previews[tab] {
                        SQTabActionLabel(title: action.title, systemImage: action.systemImage)
                            .id(tab)
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomLeading)))
                            .padding(.leading, SQSpace.lg)
                            .frame(maxWidth: SQTabActionHost.maxWidth(onList: SQTabActionHost.isOnList(
                                tab: tab, horizontal: horizontalSize, vertical: verticalSize, fitsTwoColumns: fitsTwoColumns)),
                                   alignment: .leading)
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, SQTabActionHost.bottomInset)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
    }
}

/// Le rond carmin de l'action de Communauté (barre A, choix d'Alexandre du 22/12) : 56 pt,
/// en bas à droite, au-dessus de la barre.
struct SQComposeFabLabel: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(SQColor.onAccent)
            .frame(width: SQCommunityComposeButton.size, height: SQCommunityComposeButton.size)
            .sqGlassFill(SQColor.brandRed, tint: SQColor.brandRed, in: Circle(), interactive: false)
            .sqHaloShadowSoft()
            .contentShape(Circle())
    }
}

/// L'action de Communauté, flottante au-dessus de la barre : elle la suit quand la barre se
/// masque au défilement, et s'efface pendant un glissé sur la barre (le voile montre alors son
/// aperçu). Même identifiant et même geste que l'ancien crayon de la barre.
struct SQCommunityComposeButton: View {
    @ObservedObject var registry: SQTabActionRegistry
    @ObservedObject var scroll: SQDockScroll
    @Environment(\.sqUsesLiquidGlass) private var usesGlass
    @Environment(\.horizontalSizeClass) private var horizontalSize

    static let size: CGFloat = 56
    static let trailingInset: CGFloat = SQSpace.xl
    /// iPad : la colonne de lecture du fil (700 pt, 16 pt de marge) ; le rond s'aligne sur son bord droit.
    static let readableColumn: CGFloat = 700
    static func trailing(regular: Bool) -> CGFloat { regular ? SQSpace.lg : trailingInset }
    static func maxWidth(regular: Bool) -> CGFloat { regular ? readableColumn : 560 }
    /// Au-dessus de la réserve du dock : le fondu passe dessous, le rond reste net.
    static let bottomInset: CGFloat = SQDock.clearance + SQSpace.sm

    var body: some View {
        if let entry = registry.entries[.community], !scroll.isScrubbing {
            Button {
                Haptics.light()
                entry.action()
            } label: {
                SQComposeFabLabel(systemImage: entry.systemImage)
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityLabel(Text(entry.title))
            .accessibilityIdentifier(entry.identifier)
            .accessibilityShowsLargeContentViewer { Label(entry.title, systemImage: entry.systemImage) }
            .padding(.trailing, Self.trailing(regular: horizontalSize == .regular))
            .padding(.bottom, Self.bottomInset)
            .frame(maxWidth: Self.maxWidth(regular: horizontalSize == .regular), alignment: .trailing)
            .frame(maxWidth: .infinity)
            // Halo : le rond descend avec la barre, sans quitter l'écran. En Liquid Glass, la barre se
            // réduit sur place : le rond ne bouge pas.
            .offset(y: usesGlass ? 0 : min(scroll.offset, SQDock.clearance))
            .transition(.opacity)
        }
    }
}

/// Barre sur le côté (iPhone Duo) : l'action de l'onglet, dans la même bande, juste au-dessus de la
/// barre (demande d'Alexandre du 26/12). Elle ne cache plus rien de la page. Collée à la barre, et pas
/// en haut de la bande : une activité en direct y descend l'heure jusqu'à 236 pt plié, 192 pt déplié
/// (mesuré le 26/12), la barre commençant à 391 et 383 pt.
struct SQSideAction: View {
    @ObservedObject var registry: SQTabActionRegistry
    @ObservedObject var scroll: SQDockScroll
    let tab: AppRouter.AppTab
    let edge: HorizontalEdge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let size: CGFloat = SQGlassDockLayout.diameter
    /// Du bas de l'écran au bas du bouton.
    static let bottom: CGFloat = SQDock.sideMargin + SQDock.sideLength + SQSpace.md

    /// Pendant un glissé sur la barre, celle de l'onglet survolé, comme la pilule des autres iPhone.
    private var shownTab: AppRouter.AppTab { scroll.isScrubbing ? scroll.scrubTab ?? tab : tab }

    var body: some View {
        Group {
            if let action = registry.previews[shownTab], scroll.isScrubbing || registry.entries[tab] != nil {
                Button {
                    Haptics.light()
                    registry.entries[tab]?.action()
                } label: {
                    label(action.systemImage)
                }
                .buttonStyle(SQPressButtonStyle())
                .allowsHitTesting(!scroll.isScrubbing)
                .accessibilityHidden(scroll.isScrubbing)
                .accessibilityLabel(Text(action.title))
                .accessibilityIdentifier(registry.entries[tab]?.identifier ?? "dock.side.action")
                .accessibilityShowsLargeContentViewer { Label(action.title, systemImage: action.systemImage) }
                .id(shownTab)
                .transition(.opacity)
            }
        }
        .animation(SQMotion.resolve(SQMotion.fast, reduceMotion), value: shownTab)
        .padding(edge == .leading ? .leading : .trailing, SQDock.sideMargin)
        .padding(.bottom, Self.bottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .leading ? .bottomLeading : .bottomTrailing)
        .ignoresSafeArea(.container, edges: [.bottom, .horizontal])
    }

    /// Créer ou démarrer : un aplat, comme la pilule et le rond de Communauté. Le reste (chercher, se
    /// localiser) garde la surface des boutons de la page.
    @ViewBuilder
    private func label(_ systemImage: String) -> some View {
        let symbol = Image(systemName: systemImage)
            .font(.system(size: 20, weight: .semibold))
            .frame(width: Self.size, height: Self.size)
            .contentShape(Circle())
        switch systemImage {
        case "magnifyingglass", "location":
            symbol.foregroundStyle(systemImage == "location" ? SQColor.brandRed : SQColor.label)
                .sqGlassSurface(SQColor.surface, in: Circle(), interactive: true, softShadow: true)
        case _ where shownTab == .community:
            symbol.foregroundStyle(SQColor.onAccent)
                .sqGlassFill(SQColor.brandRed, tint: SQColor.brandRed, in: Circle(), interactive: false)
                .sqHaloShadowSoft()
        default:
            symbol.foregroundStyle(SQColor.onInk)
                .sqGlassFill(SQColor.label, tint: SQColor.label, in: Circle())
                .sqHaloShadowSoft()
        }
    }
}

/// Garde, sous la page de Communauté, la place du rond flottant : la dernière publication
/// remonte au-dessus de lui au bout du défilement. Posé sur la racine, dans la pile.
private struct SQComposeClearance: ViewModifier {
    @ObservedObject var registry: SQTabActionRegistry
    let active: Bool
    @Environment(\.sqDockEdge) private var edge

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: active && edge == nil && registry.entries[.community] != nil ? SQCommunityComposeButton.size : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    func sqComposeClearance(_ registry: SQTabActionRegistry, active: Bool) -> some View {
        modifier(SQComposeClearance(registry: registry, active: active))
    }
}

/// La carte des actions rapides (lot 2 de la refonte, façon Claude) : les récents de l'onglet,
/// un filet, puis ses actions. Une rangée se touche, ou s'atteint en glissant depuis la barre
/// (elle se met alors en avant et part au relâché).
struct SQDockQuickMenu: View {
    @ObservedObject var scroll: SQDockScroll
    let menu: SQDockScroll.Menu
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func width(in containerWidth: CGFloat) -> CGFloat {
        min(290, containerWidth - 2 * SQSpace.lg)
    }

    /// Barre verticale : le bas de la carte s'aligne sur celui de l'icône, sans sortir de la page.
    static func bottom(anchorY: CGFloat, containerMaxY: CGFloat) -> CGFloat {
        let slot = SQDock.sideContentLength / CGFloat(SQDock.items.count)
        return max(SQSpace.sm, containerMaxY - anchorY - slot / 2)
    }

    /// Bord gauche de la carte : centrée sur l'icône, gardée dans l'écran.
    static func leading(anchorX: CGFloat, containerWidth: CGFloat) -> CGFloat {
        let width = width(in: containerWidth)
        return min(max(anchorX - width / 2, SQSpace.lg), containerWidth - SQSpace.lg - width)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(menu.content.recents) { item in row(item) }
            if !menu.content.recents.isEmpty, !menu.content.actions.isEmpty {
                Rectangle()
                    .fill(SQColor.separator)
                    .frame(height: 1)
                    .padding(.vertical, SQSpace.xs)
                    .padding(.horizontal, SQSpace.md)
                    .accessibilityHidden(true)
            }
            ForEach(menu.content.actions) { item in row(item) }
        }
        .padding(SQSpace.xs2)
        .sqGlassSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous),
                        softShadow: true)
        .onPreferenceChange(SQDockQuickMenuRowFrames.self) { scroll.menuRowFrames = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Actions rapides"))
        .accessibilityAction(.escape) {
            withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { scroll.closeMenu() }
        }
        .accessibilityIdentifier("dock.quick.menu")
    }

    private func row(_ item: SQDockQuickActions.Item) -> some View {
        let isHighlighted = scroll.highlightedItemId == item.id
        return Button {
            Haptics.light()
            withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { scroll.closeMenu() }
            item.perform()
        } label: {
            HStack(spacing: SQSpace.md) {
                Image(systemName: item.systemImage)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(SQColor.label)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.title)
                        .font(SQType.callout(.semibold))
                        .foregroundStyle(SQColor.label)
                        .lineLimit(1)
                    if let subtitle = item.subtitle {
                        Text(verbatim: subtitle)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SQSpace.md)
            .frame(minHeight: 44)
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: SQRadius.sm, style: .continuous).fill(SQColor.chip)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: SQDockQuickMenuRowFrames.self,
                                       value: [item.id: proxy.frame(in: .global)])
            }
        }
        .accessibilityIdentifier("dock.quick.\(item.id)")
    }
}

private struct SQDockQuickMenuRowFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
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
                if newPhase == .tracking || newPhase == .interacting {
                    router.dockScroll.beginGesture()
                }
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
    /// plein écran (légende, notice, contrôles) — pas pour un contenu scrollable
    /// d'onglet, dont la pile garde la place du dock (`sqDockNavigationReserve`).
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

    /// Variantes pour un écran qui peut s'ouvrir depuis « ton espace » (`sqHasDock` faux) : là,
    /// aucun dock ne se pose sous l'écran, il ne faut pas lui garder sa place.
    static func floatingContentInset(hasDock: Bool) -> CGFloat {
        hasDock ? floatingContentInset : SQSpace.lg
    }

    static func floatingContentInset(subtracting existingPadding: CGFloat, hasDock: Bool) -> CGFloat {
        max(0, floatingContentInset(hasDock: hasDock) - existingPadding)
    }

    static func floatingOverlayInset(_ spacing: CGFloat, hasDock: Bool) -> CGFloat {
        hasDock ? floatingOverlayInset(spacing) : spacing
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
    /// Réserve la place du dock sous un contenu SwiftUI SANS pile de navigation (l'invitation des
    /// invités). Posée autour d'un `NavigationStack`, elle n'atteint pas son contenu (17/12) : une pile
    /// passe par `sqDockNavigationReserve`. `active = false` retire la réserve (dock masqué).
    func sqDockSafeArea(_ active: Bool = true) -> some View {
        modifier(SQDockSafeArea(active: active))
    }

    /// Le dock suit le défilement (voir `SQDockAutoMinimize`).
    func sqDockAutoMinimize() -> some View {
        modifier(SQDockAutoMinimize())
    }

    /// Garde la place du dock dans tout le `NavigationStack` d'un onglet, racine ET écrans poussés.
    /// À poser sur la RACINE, à l'intérieur de la pile (voir `SQDockNavigationReserve`).
    func sqDockNavigationReserve(_ active: Bool = true) -> some View {
        modifier(SQDockNavigationReserve(active: active))
    }

    /// À poser AUTOUR de la pile d'un onglet qui garde elle-même la place du dock : ses écrans ne
    /// l'ajoutent pas, et une page ouverte avant sa racine la garde quand même.
    func sqStackKeepsDockSpace(_ active: Bool) -> some View {
        environment(\.sqHasDock, false).environment(\.sqStackDockReserve, active)
    }
}

private struct SQDockSafeArea: ViewModifier {
    let active: Bool
    @Environment(\.sqDockEdge) private var edge

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if active && edge == nil {
                Color.clear.frame(height: SQDock.clearance)
            }
        }
    }
}

/// La place du dock, gardée par la pile de navigation de l'onglet. Un `safeAreaInset` posé AUTOUR
/// d'un `NavigationStack` ou de la `TabView` n'atteint pas leur contenu (mesuré sous iOS 27 le
/// 17/12 : la fin de l'Accueil restait sous la barre, « Modifier l'accueil » caché, sur toutes les
/// pages) ; la marge sûre additionnelle du `UINavigationController`, elle, descend dans chaque
/// écran de la pile, sur toutes les versions d'iOS.
private struct SQDockNavigationReserve: ViewModifier {
    let active: Bool
    @Environment(\.sqUsesLiquidGlass) private var usesGlass
    @Environment(\.sqDockEdge) private var edge
    @Environment(\.sqScreenBottomInset) private var screenBottomInset

    func body(content: Content) -> some View {
        // Avec la barre native d'iOS 26+ (`glassTabView`), la zone sûre la compte déjà.
        let reserve = active && SQDock.isInUse
            ? SQDock.reservedHeight(usesGlass: usesGlass, screenBottomInset: screenBottomInset, edge: edge) : 0
        content.background(
            SQNavigationInset(edge: \.bottom, value: reserve)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        )
    }
}

/// À poser sur la racine de la pile du tiroir : lui retire la marge de l'heure de l'iPhone Duo. Le contrôleur
/// de navigation la donne à ses pages même quand la pile s'arrête avant (mesuré le 25/12, iOS 27.1 : 0 sur la
/// pile, 84 pt sur la page), et `ignoresSafeArea` ne l'atteint pas.
struct SQDropsStrayTrailingInset: ViewModifier {
    @Environment(\.sqStrayTrailingInset) private var trailing

    func body(content: Content) -> some View {
        content.background(
            SQNavigationInset(edge: \.right, value: -trailing, onPageOnly: true)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        )
    }
}

/// La même place, gardée par une page poussée. Ouverte avant la racine de son onglet (menu de l'appui
/// long sur la barre, notification), elle s'affiche seule : la racine n'est pas encore rattachée à la
/// pile, sa réserve non plus, et « Démarrer le Drive Test » passait sous la barre.
struct SQPushedDockReserve: ViewModifier {
    @Environment(\.sqStackDockReserve) private var active
    /// Une feuille ouverte depuis l'onglet a sa propre pile, sans dock dessous.
    @Environment(\.sqPresentation) private var presentation

    func body(content: Content) -> some View {
        if let active, presentation == .page {
            content.sqDockNavigationReserve(active)
        } else {
            content
        }
    }
}

/// Ce que fait un nouveau toucher sur l'onglet déjà affiché (Accueil, Carte, Tester, Messages ;
/// Communauté a son propre geste). Ne perd jamais ce qui est en cours : un test, un texte en
/// train d'être écrit, une feuille ouverte.
enum SQTabReselectionAction: Equatable {
    case nothing
    case popToRoot
    case scrollToTop

    static func resolve(
        tab: AppRouter.AppTab,
        stackDepth: Int,
        hasModal: Bool,
        hasTextInProgress: Bool,
        hasWorkInProgress: Bool
    ) -> SQTabReselectionAction {
        guard tab != .community, !hasModal else { return .nothing }
        if stackDepth > 1 {
            // Retour à la racine : les écrans empilés se ferment, donc rien d'en cours ne doit s'y perdre.
            return hasTextInProgress || hasWorkInProgress ? .nothing : .popToRoot
        }
        // À la racine, la carte ne bouge pas.
        return tab == .map ? .nothing : .scrollToTop
    }
}

extension View {
    /// Toucher l'onglet déjà ouvert : retour à la racine de sa pile, ou remontée en haut.
    /// À poser sur la RACINE, à l'intérieur de la pile. `isBusy` dit si un test, un trajet ou une
    /// note vocale est en cours.
    func sqTabReselection(_ tab: AppRouter.AppTab, isBusy: @escaping () -> Bool) -> some View {
        modifier(SQTabReselectionModifier(tab: tab, isBusy: isBusy))
    }
}

@MainActor
final class SQTabReselectionHandle {
    weak var controller: SQTabReselectionAnchor.Controller?
}

private struct SQTabReselectionModifier: ViewModifier {
    let tab: AppRouter.AppTab
    let isBusy: () -> Bool
    @EnvironmentObject private var router: AppRouter
    @State private var handle = SQTabReselectionHandle()

    func body(content: Content) -> some View {
        content
            .background(
                SQTabReselectionAnchor(handle: handle)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            )
            .onChangeCompat(of: router.tabReselection) { _, reselection in
                guard reselection?.tab == tab else { return }
                handle.controller?.perform(tab: tab, hasWorkInProgress: isBusy())
            }
    }
}

struct SQTabReselectionAnchor: UIViewControllerRepresentable {
    let handle: SQTabReselectionHandle

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        handle.controller = controller
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        handle.controller = controller
    }

    final class Controller: UIViewController {
        func perform(tab: AppRouter.AppTab, hasWorkInProgress: Bool) {
            guard let navigation = navigationController else { return }
            let top = navigation.topViewController?.view
            let action = SQTabReselectionAction.resolve(
                tab: tab,
                stackDepth: navigation.viewControllers.count,
                hasModal: hasModal,
                hasTextInProgress: top.map(Self.hasTextInProgress) ?? false,
                hasWorkInProgress: hasWorkInProgress
            )
            let animated = !UIAccessibility.isReduceMotionEnabled
            switch action {
            case .nothing:
                break
            case .popToRoot:
                navigation.popToRootViewController(animated: animated)
            case .scrollToTop:
                guard let top, let scroll = Self.primaryScrollView(in: top, leading: tab == .messages) else { return }
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top),
                                        animated: animated)
            }
        }

        /// Une feuille, un plein écran ou une alerte est par-dessus la pile.
        private var hasModal: Bool {
            guard let root = view.window?.rootViewController else { return false }
            return root.presentedViewController != nil
        }

        /// Un champ de saisie du reste de l'écran contient du texte.
        private static func hasTextInProgress(in root: UIView) -> Bool {
            if let field = root as? UITextField, field.text?.isEmpty == false { return true }
            if let editor = root as? UITextView, editor.isEditable, editor.text?.isEmpty == false { return true }
            return root.subviews.contains { hasTextInProgress(in: $0) }
        }

        /// Le défilement vertical de la page : le plus grand, hors carrousels horizontaux et champs.
        /// `leading` : sur iPad, Messages a deux colonnes ; c'est la liste, à gauche, qui remonte,
        /// jamais la conversation ouverte.
        static func primaryScrollView(in root: UIView, leading: Bool = false) -> UIScrollView? {
            var found: [UIScrollView] = []
            func visit(_ view: UIView) {
                if let scroll = view as? UIScrollView, !(scroll is UITextView), scroll.isScrollEnabled,
                   scroll.bounds.height > 0, scroll.contentSize.width <= scroll.bounds.width + 1 {
                    found.append(scroll)
                }
                view.subviews.forEach(visit)
            }
            visit(root)
            let area = { (scroll: UIScrollView) in scroll.bounds.width * scroll.bounds.height }
            guard leading, let edge = found.map({ $0.convert($0.bounds, to: root).minX }).min() else {
                return found.max { area($0) < area($1) }
            }
            return found.filter { $0.convert($0.bounds, to: root).minX < edge + 1 }.max { area($0) < area($1) }
        }
    }
}

/// Pose `bottom` dans la marge sûre additionnelle de la pile de navigation qui l'héberge.
private struct SQNavigationInset: UIViewControllerRepresentable {
    let edge: WritableKeyPath<UIEdgeInsets, CGFloat>
    let value: CGFloat
    /// Sur la page qui porte cette vue, et non sur toute la pile.
    var onPageOnly = false

    func makeUIViewController(context: Context) -> Controller { Controller(edge: edge, onPageOnly: onPageOnly) }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.value = value
        controller.apply()
    }

    final class Controller: UIViewController {
        let edge: WritableKeyPath<UIEdgeInsets, CGFloat>
        let onPageOnly: Bool
        var value: CGFloat = 0

        init(edge: WritableKeyPath<UIEdgeInsets, CGFloat>, onPageOnly: Bool) {
            self.edge = edge
            self.onPageOnly = onPageOnly
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            apply()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }

        func apply() {
            guard let navigation = navigationController else { return }
            let target = onPageOnly ? navigation.viewControllers.first { view.isDescendant(of: $0.view) } : navigation
            guard let target, target.additionalSafeAreaInsets[keyPath: edge] != value else { return }
            target.additionalSafeAreaInsets[keyPath: edge] = value
        }
    }
}

/// Fond du dock : le papier plein sous les icônes, jusqu'au bord de l'écran, et
/// un fondu au-dessus de la rangée. Le contenu s'efface avant d'atteindre les
/// icônes au lieu d'être coupé net par un filet, et rien ne transparaît dessous.
private struct SQDockScrim: View {
    /// Hauteur du fondu, posé au-dessus du dock.
    static let fadeHeight: CGFloat = 28
    var fades = true
    /// Liquid Glass : jamais plein. L'effet de bord d'iOS (`scrollEdgeEffect`) n'atteint pas une barre
    /// posée hors de la page, même par `UIScrollEdgeElementContainerInteraction` (essayé le 26/12).
    var soft = false

    var body: some View {
        VStack(spacing: 0) {
            if soft {
                LinearGradient(stops: [
                    .init(color: SQColor.bg.opacity(0), location: 0),
                    .init(color: SQColor.bg.opacity(0.35), location: 0.45),
                    .init(color: SQColor.bg.opacity(0.8), location: 1)
                ], startPoint: .top, endPoint: .bottom)
            } else {
                if fades {
                    LinearGradient(colors: [SQColor.bg.opacity(0), SQColor.bg], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.fadeHeight)
                }
                SQColor.bg
            }
        }
        // iPhone Duo : l'heure prend une marge sur le côté ; sans `.horizontal`, la carte restait visible
        // dans cette bande, à droite de la barre.
        .ignoresSafeArea(edges: [.bottom, .horizontal])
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

    func item(id: String) -> Item? {
        (recents + actions).first { $0.id == id }
    }
}

extension EnvironmentValues {
    /// Côté où iOS range ses barres à la verticale : la bande de l'heure de l'iPhone Duo, plié ou
    /// déplié. nil partout ailleurs, où le dock est en bas. Le système le dit lui-même : ne pas le
    /// déduire d'un modèle d'appareil, d'une taille ou d'une marge.
    var sqDockEdge: HorizontalEdge? {
        #if DEBUG
        if AppEnvironment.forcesBottomDock { return nil }
        #endif
        if #available(iOS 27.1, *) { return toolbarVerticalEdge }
        return nil
    }
}

private struct SQHasDockKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Vrai quand un dock se pose sous l'écran SANS que sa pile lui garde la place : l'onglet Carte,
    /// dont la carte ignore la zone sûre. Faux dans « ton espace » (le tiroir de l'avatar), sans dock,
    /// et dans les onglets dont la pile garde la place du dock (`sqDockNavigationReserve`) : leurs
    /// écrans n'ajoutent alors que leur marge habituelle.
    var sqHasDock: Bool {
        get { self[SQHasDockKey.self] }
        set { self[SQHasDockKey.self] = newValue }
    }
}

private struct SQStackDockReserveKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    /// Pile d'onglet qui garde la place du dock (faux quand il est masqué) ; nil ailleurs.
    var sqStackDockReserve: Bool? {
        get { self[SQStackDockReserveKey.self] }
        set { self[SQStackDockReserveKey.self] = newValue }
    }
}

private struct SQScreenBottomInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    /// Zone sûre du bas de l'écran, clavier exclu : 0 sur un iPhone à bouton d'accueil. Mesurée
    /// par `AccountSpaceDrawer`, à la racine ; nil avant la mesure.
    var sqScreenBottomInset: CGFloat? {
        get { self[SQScreenBottomInsetKey.self] }
        set { self[SQScreenBottomInsetKey.self] = newValue }
    }
}

/// Remonte d'un bloc le dock, la réserve des pages, la pilule d'action et les calques posés
/// au-dessus du dock (voir `SQDock.bottomLift`) : la marge s'ajoute à la zone sûre du conteneur
/// des onglets, que tous ces éléments respectent déjà. Les fonds, qui ignorent la zone sûre,
/// descendent toujours jusqu'au bord.
private struct SQDockBottomLift: ViewModifier {
    let active: Bool
    @Environment(\.sqUsesLiquidGlass) private var usesGlass
    @Environment(\.sqDockEdge) private var edge
    @Environment(\.sqScreenBottomInset) private var screenBottomInset

    func body(content: Content) -> some View {
        let lift = active && edge == nil ? SQDock.bottomLift(usesGlass: usesGlass, screenBottomInset: screenBottomInset) : 0
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: lift)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// À poser sur le conteneur des onglets, AVANT qu'il ignore le clavier ; `active` à faux quand
    /// le dock est masqué (une conversation garde alors son champ au ras de l'écran).
    func sqDockBottomLift(_ active: Bool) -> some View {
        modifier(SQDockBottomLift(active: active))
    }
}

/// Un seul destinataire des événements tactiles sur les cinq icônes.
/// Le clavier et VoiceOver continuent d’activer les boutons SwiftUI.
private struct SQDockTouchLayer: UIViewRepresentable {
    enum Event {
        case began(CGPoint, TimeInterval)
        case moved(CGPoint, TimeInterval)
        case ended(CGPoint, TimeInterval)
        case cancelled
    }

    let onEvent: (Event) -> Void

    func makeUIView(context: Context) -> Surface { Surface() }

    func updateUIView(_ view: Surface, context: Context) { view.onEvent = onEvent }

    final class Surface: UIView {
        var onEvent: ((Event) -> Void)?
        private var start: CGPoint = .zero
        private var began: TimeInterval = 0
        private var moving = false

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = touches.first else { return }
            start = touch.location(in: window)
            began = touch.timestamp
            moving = false
            onEvent?(.began(start, max(0, ProcessInfo.processInfo.systemUptime - began)))
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = touches.first else { return }
            let point = touch.location(in: window)
            guard moving || hypot(point.x - start.x, point.y - start.y) >= 10 else { return }
            moving = true
            onEvent?(.moved(point, touch.timestamp - began))
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = touches.first else { return }
            onEvent?(.ended(touch.location(in: window), touch.timestamp - began))
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            onEvent?(.cancelled)
        }
    }
}
