import SwiftUI

/// Personne connectée, posée par `MainTabView` pour l'avatar des en-têtes ; nil pour un invité.
private struct SQSignedInUserKey: EnvironmentKey {
    static let defaultValue: AuthUser? = nil
}

extension EnvironmentValues {
    var sqSignedInUser: AuthUser? {
        get { self[SQSignedInUserKey.self] }
        set { self[SQSignedInUserKey.self] = newValue }
    }
}

/// En-tête commun des racines d'onglet (refonte de la navigation, choix d'Alexandre du 16/12) :
/// l'avatar à gauche ouvre « ton espace », puis le titre, la recherche et la cloche. Plus de
/// menu ⋯ : ce qui vivait dans les menus a rejoint son onglet ou le tiroir de l'avatar.
struct SQTabHeader: View {
    let title: LocalizedStringKey
    var titleIdentifier = "header.title"
    var searchLabel: LocalizedStringKey = "Rechercher"
    var searchIdentifier = "header.search"
    var onSearch: (() -> Void)?
    var onNotifications: (() -> Void)?
    var onCustomize: (() -> Void)? = nil
    /// Le mode de l'onglet sous le titre (« Débit ⌄ », « Pour toi ⌄ »), qui ouvre sa feuille
    /// (choix d'Alexandre du 16/12, à la place des segments et des onglets soulignés).
    var mode: AnyView? = nil
    @EnvironmentObject private var services: AppServices
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.sqWindowCornerInset) private var windowCornerInset
    /// Hauteur d'une ligne du mode (Figtree 16 pt, comme `SQTabModeLabel`), à la taille du texte.
    @ScaledMetric(relativeTo: .subheadline) private var modeLineHeight: CGFloat = 21

    /// Taille du titre des pages racines, la même partout.
    static let titleSize: CGFloat = 24

    private func heading(_ size: CGFloat) -> some View {
        Text(title)
            .font(SQFont.display(size, .bold, relativeTo: .largeTitle))
            .foregroundStyle(SQColor.label)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(titleIdentifier)
    }

    private var sharesLineWithWindowButtons: Bool { windowCornerInset > 0 && dynamicTypeSize < .xxLarge }

    private var headingAndMode: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 24 pt sur toutes les pages (choix d'Alexandre du 17/12) : il trouvait le titre trop
            // gros, et la cascade 30 → 26 → 22 pt changeait la taille d'une page à l'autre
            // (« Communauté » plus petit qu'« Accueil »). « Communauté » tient à 24 pt à côté de
            // l'avatar et des deux boutons, même sur iPhone SE ; aux grandes tailles, il passe à la ligne.
            heading(Self.titleSize)
                // Petite fenêtre d'iPad : ses boutons prennent la place d'une lettre ou deux (« Communa-uté »).
                .lineLimit(sharesLineWithWindowButtons ? 1 : nil)
                .minimumScaleFactor(sharesLineWithWindowButtons ? 0.75 : 1)
                .fixedSize(horizontal: false, vertical: true)
            // L'avatar et les boutons se calent sur la ligne du titre, pas sur le bloc titre + mode
            // (ils tombaient entre les deux, retour d'Alexandre du 17/12).
            .alignmentGuide(.sqTabTitle) { $0[VerticalAlignment.center] }
            if let mode {
                // Le bouton garde ses 44 pt au doigt, mais sa marge invisible ne pousse plus la mise
                // en page : le mode se colle au titre (« Tester » trop haut au-dessus de « Débit »,
                // retour d'Alexandre du 17/12). La marge suit la taille du texte.
                mode.padding(.vertical, -max(0, (SQTabModeLabel.touchHeight - modeLineHeight) / 2))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tools: some View {
        HStack(spacing: SQSpace.sm) {
            if let onCustomize {
                SQIconButton("slider.horizontal.3", label: "Modifier l’accueil", identifier: "home.customize", action: onCustomize)
            }
            if let onSearch {
                SQIconButton("magnifyingglass", label: searchLabel, identifier: searchIdentifier, action: onSearch)
            }
            if let onNotifications {
                SQIconButton("bell", label: "Notifications", identifier: "header.notifications", action: onNotifications)
                    // Comme la cloche de l'Accueil : le nombre en valeur, le libellé reste « Notifications ».
                    .accessibilityValue(services.unreadNotifications > 0
                                        ? Text(services.unreadNotifications, format: .number) : Text(""))
            }
        }
        .modifier(SQGlassGroup())
        // Le compteur de la cloche, posé PAR-DESSUS le groupe : dedans, le verre du bouton le
        // recouvrait en Liquid Glass (flou, à moitié caché, retour d'Alexandre du 17/12). La cloche
        // est le dernier bouton, le coin haut droit du groupe est donc le sien.
        .overlay(alignment: .topTrailing) {
            if onNotifications != nil, services.unreadNotifications > 0 {
                SQCountBadge(count: services.unreadNotifications)
                    .offset(x: 4, y: -2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    var body: some View {
        Group {
            if dynamicTypeSize >= .xxLarge {
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    HStack { SQAccountButton(); Spacer(); tools }
                    headingAndMode
                }
            } else {
                HStack(alignment: .sqTabTitle, spacing: SQSpace.sm) {
                    SQAccountButton()
                    headingAndMode
                    tools
                }
            }
        }
        .padding(.top, SQSpace.xs)
        .sqClearsWindowCorner()
        .accessibilityElement(children: .contain)
    }
}

/// L'avatar des en-têtes : il ouvre « ton espace » (profil, relevés, réglages). Un invité y
/// trouve la connexion. Son nom pour VoiceOver reste « Profil », l'ancien onglet.
struct SQAccountButton: View {
    @EnvironmentObject private var router: AppRouter
    @Environment(\.sqSignedInUser) private var user

    var body: some View {
        Button {
            Haptics.light()
            router.openAccountSpace()
        } label: {
            Group {
                if let user {
                    SQAvatar(url: user.avatarUrl, name: user.displayName, size: 44)
                } else {
                    Image(systemName: "person.crop.circle")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(SQColor.label)
                        .frame(width: 44, height: 44)
                        .sqGlassSurface(SQColor.chip, in: Circle(), interactive: true)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel(user == nil ? Text("Se connecter") : Text("Profil"))
        .accessibilityHint(Text("Ouvre ton espace : profil, relevés et réglages"))
        .accessibilityIdentifier("header.account")
    }
}

/// Action de l'onglet, juste au-dessus de la barre (refonte du 16/12, façon Claude) :
/// « Nouveau message », « Lancer un test »… Visible en permanence sur la racine de l'onglet.
struct SQTabActionButton: View {
    let title: LocalizedStringKey
    var systemImage = "plus"
    var compact = false
    let identifier: String
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    /// Aux tailles d'accessibilité, le rond grandit avec le texte ; ailleurs, sa taille ne change pas.
    private var roundScale: CGFloat { dynamicTypeSize.isAccessibilitySize ? min(max(scale, 1), 1.35) : 1 }

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            if compact {
                Image(systemName: systemImage)
                    .font(.system(size: 19 * roundScale, weight: .semibold))
                    .foregroundStyle(SQColor.onInk)
                    .frame(width: 48 * roundScale, height: 48 * roundScale)
                    .sqGlassFill(SQColor.label, tint: SQColor.label, in: Circle())
            } else {
                SQTabActionLabel(title: title, systemImage: systemImage)
                    .contentShape(Capsule())
            }
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(identifier)
        .accessibilityShowsLargeContentViewer { Label(title, systemImage: systemImage) }
    }
}

/// Le dessin de la pilule d'action : pastille d'encre et libellé sur une capsule de surface.
/// Partagé par la pilule de l'onglet et par son aperçu pendant un glissé sur la barre.
struct SQTabActionLabel: View {
    let title: LocalizedStringKey
    var systemImage = "plus"

    var body: some View {
        HStack(spacing: SQSpace.sm) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(SQColor.onInk)
                .frame(width: 26, height: 26)
                // Fond plein : posé sur la capsule de verre de la pilule, pas de verre dans le verre.
                .background(SQColor.label, in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(SQFont.body(15, .semibold, relativeTo: .body))
                .foregroundStyle(SQColor.label)
                // Passe à la ligne en très grand texte plutôt que d'être coupée.
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, SQSpace.sm + 2)
        .padding(.trailing, SQSpace.lg)
        .frame(minHeight: 48)
        .sqGlassSurface(SQColor.surface, in: Capsule(), interactive: true, softShadow: true)
    }
}

/// L'action d'un onglet telle que la montrent sa pilule et l'aperçu du glissé.
struct SQTabQuickAction: Equatable {
    let title: LocalizedStringKey
    let systemImage: String
}

extension View {
    /// L'action de l'onglet, en bas à gauche, juste au-dessus de la barre (choix d'Alexandre du
    /// 16/12, comme dans Claude). La page la déclare ; la barre la dessine au-dessus de son fondu,
    /// qui sinon en estompait le bas (`SQTabActionHost`). Sans la barre maison, elle reste posée
    /// sur la page, au-dessus de la barre système.
    /// `version` : ce qui change le libellé ou l'action sans changer `isShown`.
    func sqTabAction(
        _ title: LocalizedStringKey,
        systemImage: String = "plus",
        identifier: String,
        tab: AppRouter.AppTab,
        isShown: Bool = true,
        version: AnyHashable = 0,
        action: @escaping () -> Void
    ) -> some View {
        modifier(SQTabActionRegistrar(entry: SQTabActionRegistry.Entry(
            title: title, systemImage: systemImage, identifier: identifier, action: action),
            tab: tab, isShown: isShown, version: version))
    }
}

/// Les pilules d'action déclarées par les pages racines des onglets, une par onglet au plus.
@MainActor
final class SQTabActionRegistry: ObservableObject {
    struct Entry {
        let title: LocalizedStringKey
        let systemImage: String
        let identifier: String
        /// La page qui l'a déclarée : en pliant l'écran, la nouvelle page déclare sa pilule avant que
        /// l'ancienne ne retire la sienne.
        var owner = UUID()
        let action: () -> Void
    }

    @Published private(set) var entries: [AppRouter.AppTab: Entry] = [:]

    // Un aperçu ne conserve jamais la fermeture qui ouvre le compositeur, ni les données du compte.
    @Published private(set) var previews: [AppRouter.AppTab: SQTabQuickAction] = [:]
    @Published var height: CGFloat = 48

    func show(_ entry: Entry, for tab: AppRouter.AppTab) {
        entries[tab] = entry
        previews[tab] = SQTabQuickAction(title: entry.title, systemImage: entry.systemImage)
    }

    func reset() {
        entries.removeAll()
        previews.removeAll()
    }

    func hide(_ owner: UUID, for tab: AppRouter.AppTab, leaving: Bool = false) {
        if let shown = entries[tab], shown.owner != owner { return }
        if !leaving { previews[tab] = nil }
        entries[tab] = nil
    }
}

private struct SQTabActionRegistrar: ViewModifier {
    let entry: SQTabActionRegistry.Entry
    let tab: AppRouter.AppTab
    let isShown: Bool
    let version: AnyHashable
    @EnvironmentObject private var router: AppRouter
    @State private var owner = UUID()

    @ViewBuilder
    func body(content: Content) -> some View {
        if SQDock.isInUse {
            content
                .modifier(SQActionClearance(registry: router.tabActions, active: tab != .community && isShown && !router.isDockHidden))
                .onAppear(perform: update)
                // Page quittée (autre onglet, écran poussé) : sa pilule part avec elle.
                .onDisappear { router.tabActions.hide(owner, for: tab, leaving: router.selectedTab != tab) }
                .onChangeCompat(of: isShown) { _, _ in update() }
                .onChangeCompat(of: version) { _, _ in update() }
        } else {
            content.overlay(alignment: .bottomLeading) {
                if isShown {
                    SQTabActionButton(title: entry.title, systemImage: entry.systemImage,
                                      identifier: entry.identifier, action: entry.action)
                        .padding(.leading, SQSpace.lg)
                        .padding(.bottom, SQDock.floatingOverlayInset(SQSpace.sm))
                }
            }
        }
    }

    private func update() {
        if isShown {
            var entry = entry
            entry.owner = owner
            router.tabActions.show(entry, for: tab)
        } else {
            router.tabActions.hide(owner, for: tab)
        }
    }
}

/// Le bouton d'action ne coupe pas la page : la liste défile dessous, comme sous la barre, et
/// une réserve en bas de défilement laisse remonter la dernière ligne au-dessus de lui. Une page
/// arrêtée net au-dessus du bouton tranchait les cartes à plat et empêchait leurs textes de grandir
/// (audits Dynamic Type de la PR #36, vérification du 17/12).
private struct SQActionClearance: ViewModifier {
    @ObservedObject var registry: SQTabActionRegistry
    let active: Bool
    @Environment(\.sqDockEdge) private var edge

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            // Barre sur le côté : l'action y est aussi (`SQSideAction`).
            Color.clear.frame(height: active && edge == nil ? registry.height + SQSpace.sm : 0)
        }
    }
}

/// La pilule de l'onglet affiché, dessinée avec la barre : juste au-dessus des icônes, à la place
/// de la carte des actions rapides. Elle descend avec la barre quand celle-ci se masque, sans
/// quitter l'écran ; elle s'efface pendant un glissé, où le voile montre celle de l'onglet survolé.
struct SQTabActionHost: View {
    @ObservedObject var registry: SQTabActionRegistry
    @ObservedObject var scroll: SQDockScroll
    let tab: AppRouter.AppTab
    @Environment(\.sqUsesLiquidGlass) private var usesGlass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.sqFitsTwoColumns) private var fitsTwoColumns

    /// Sur iPad, dans la colonne centrée du dock (560 pt), et non au bord de l'écran. Messages en deux
    /// colonnes : au bord, donc sur la liste, sinon la pilule est à cheval sur la conversation.
    static func maxWidth(onList: Bool) -> CGFloat { onList ? .infinity : 560 }

    /// Messages montre sa liste et la conversation côte à côte (même condition que `MessagesView`).
    static func isOnList(tab: AppRouter.AppTab, horizontal: UserInterfaceSizeClass?, vertical: UserInterfaceSizeClass?, fitsTwoColumns: Bool) -> Bool {
        tab == .messages && horizontal == .regular && vertical == .regular && fitsTwoColumns
    }

    /// Hauteur de la pilule au-dessus du bas de la zone sûre : 4 pt au-dessus de la barre.
    static let bottomInset: CGFloat = SQDock.clearance + SQSpace.xs

    var body: some View {
        Group { pill }
            // Le fondu d'une pilule à l'autre au changement d'onglet, qui n'est plus animé (fluidité).
            .animation(SQMotion.resolve(SQMotion.snappy, reduceMotion), value: tab)
    }

    @ViewBuilder
    private var pill: some View {
        // Communauté n'y passe pas : son rond flottant est `SQCommunityComposeButton`.
        if let entry = registry.entries[tab], !scroll.isScrubbing {
            // Rond quand on fait défiler vers le bas, et toujours aux tailles d'accessibilité : sur deux
            // lignes, le libellé recouvrait la liste (UI-20). Un appui prolongé le montre en grand.
            let compact = scroll.progress > 0.5 || dynamicTypeSize.isAccessibilitySize
            let onList = Self.isOnList(tab: tab, horizontal: horizontalSize, vertical: verticalSize, fitsTwoColumns: fitsTwoColumns)
            SQTabActionButton(title: entry.title, systemImage: entry.systemImage,
                              compact: compact, identifier: entry.identifier, action: entry.action)
                .background(SQHeightReader(height: $registry.height))
                .animation(SQMotion.resolve(SQMotion.snappy, reduceMotion), value: compact)
                // En très grand texte, à droite : à gauche, le rond cachait le début des noms. Pas en deux
                // colonnes, où la droite est le bouton d'envoi de la conversation.
                .padding(.horizontal, SQSpace.lg)
                .frame(maxWidth: Self.maxWidth(onList: onList),
                       alignment: dynamicTypeSize.isAccessibilitySize && !onList ? .trailing : .leading)
                .frame(maxWidth: .infinity)
                .padding(.bottom, Self.bottomInset)
                // En Liquid Glass, la barre se réduit sur place : la pilule ne bouge pas.
                .offset(y: usesGlass ? 0 : min(scroll.offset, SQDock.clearance))
                .transition(.opacity)
        }
    }
}

/// « Débit ⌄ » : le mode de l'onglet, sous son titre, à l'encre de l'accent. Compact à l'œil,
/// la zone tactile conserve au moins 44 pt de hauteur.
struct SQTabModeLabel: View {
    let text: String
    var showsChevron = true

    var body: some View {
        HStack(spacing: 5) {
            Text(verbatim: text)
                .font(SQFont.body(16, .semibold, relativeTo: .subheadline))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(showsChevron ? SQColor.accentInk : SQColor.labelSecondary)
        // Le menu reste à portée sous le titre.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        // 44 pt au doigt ; l'en-tête annule la marge invisible pour le coller au titre.
        .frame(minHeight: SQTabModeLabel.touchHeight)
        .contentShape(Rectangle())
    }

    static let touchHeight: CGFloat = 44
}

// MARK: - Feuille ajustée

/// Feuille à la hauteur de son contenu (retour d'Alexandre du 16/12 : une demi-page pour trois
/// choix paraissait vide). L'en-tête et le contenu sont mesurés ; au-delà, la feuille s'arrête
/// au grand format et le contenu défile (très grand texte).
struct SQFittedSheet<Content: View>: View {
    let title: LocalizedStringKey
    let closeIdentifier: String
    @ViewBuilder let content: Content
    @State private var headerHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0

    init(_ title: LocalizedStringKey, closeIdentifier: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.closeIdentifier = closeIdentifier
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            SQSheetHeader(Text(title), closeIdentifier: closeIdentifier) { EmptyView() }
                .background(SQHeightReader(height: $headerHeight))
            ScrollView {
                content
                    .padding(.horizontal, SQSpace.lg)
                    .padding(.top, SQSpace.xs)
                    .padding(.bottom, SQSpace.lg)
                    .background(SQHeightReader(height: $contentHeight))
            }
        }
        .signalQuestBackground()
        .environment(\.sqPresentation, .sheet)
        .presentationDetents(detents)
        .sqFittedSizingCompat()
    }

    private var detents: Set<PresentationDetent> {
        let total = (headerHeight + contentHeight).rounded(.up)
        return total > 0 ? [.height(total), .large] : [.medium, .large]
    }
}

/// Hauteur rendue d'une vue, pour régler une feuille sur son contenu.
private struct SQHeightReader: View {
    @Binding var height: CGFloat

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { height = proxy.size.height }
                .onChangeCompat(of: proxy.size.height) { _, value in height = value }
        }
    }
}

/// Carte blanche des rangées d'une feuille, séparées d'un filet comme les listes Halo.
struct SQSheetCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }
}

/// Une rangée de choix : icône, libellé, coche à l'encre sur le choix en cours.
struct SQSheetChoiceRow: View {
    let title: Text
    let systemImage: String
    let isSelected: Bool
    let identifier: String
    var showsSeparator = true
    let action: () -> Void

    init(title: LocalizedStringKey, systemImage: String, isSelected: Bool, identifier: String,
         showsSeparator: Bool = true, action: @escaping () -> Void) {
        self.init(title: Text(title), systemImage: systemImage, isSelected: isSelected, identifier: identifier,
                  showsSeparator: showsSeparator, action: action)
    }

    /// Libellé déjà prêt : un nom choisi par le membre (un dossier) se lit tel quel, jamais traduit.
    init(title: Text, systemImage: String, isSelected: Bool, identifier: String,
         showsSeparator: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.identifier = identifier
        self.showsSeparator = showsSeparator
        self.action = action
    }

    var body: some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            SQSheetRowLabel(title: title, systemImage: systemImage, showsSeparator: showsSeparator) {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(SQColor.label)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(identifier)
    }
}

/// Une rangée qui ouvre un écran : icône, libellé, chevron.
struct SQSheetLinkRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    let identifier: String
    var showsSeparator = true
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            SQSheetRowLabel(title: title, systemImage: systemImage, showsSeparator: showsSeparator) {
                SQChoiceChevron()
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

/// Dessin commun des rangées de feuille : 52 pt, filet aligné sur le texte.
struct SQSheetRowLabel<Trailing: View>: View {
    let title: Text
    let systemImage: String
    var showsSeparator = true
    let trailing: Trailing

    init(title: LocalizedStringKey, systemImage: String, showsSeparator: Bool = true,
         @ViewBuilder trailing: () -> Trailing) {
        self.init(title: Text(title), systemImage: systemImage, showsSeparator: showsSeparator, trailing: trailing)
    }

    init(title: Text, systemImage: String, showsSeparator: Bool = true, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.systemImage = systemImage
        self.showsSeparator = showsSeparator
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: SQSpace.md) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(SQColor.label)
                .frame(width: 26)
                .accessibilityHidden(true)
            title
                .font(SQType.callout(.semibold))
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, SQSpace.cardPadding)
        .frame(minHeight: 52)
        .overlay(alignment: .top) {
            if showsSeparator {
                Rectangle()
                    .fill(SQColor.separator)
                    .frame(height: 1)
                    .padding(.leading, SQSpace.cardPadding + 26 + SQSpace.md)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }
}

extension VerticalAlignment {
    private enum SQTabTitle: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }

    /// Ligne du titre d'un onglet : l'avatar et les boutons de l'en-tête s'y alignent.
    static let sqTabTitle = VerticalAlignment(SQTabTitle.self)
}
