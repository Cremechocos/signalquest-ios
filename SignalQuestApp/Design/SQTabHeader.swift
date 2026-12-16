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
    /// Le mode de l'onglet sous le titre (« Débit ⌄ », « Pour toi ⌄ »), qui ouvre sa feuille
    /// (choix d'Alexandre du 16/12, à la place des segments et des onglets soulignés).
    var mode: AnyView? = nil
    @EnvironmentObject private var services: AppServices
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: SQSpace.sm) {
            SQAccountButton()
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(SQFont.display(30, .bold, relativeTo: .largeTitle))
                    .foregroundStyle(SQColor.label)
                    // Une ligne qui se réduit plutôt que de pousser les boutons en très grand texte (UI-15).
                    // Seulement aux grandes tailles : dans une List (Messages), la réduction jouait à tort.
                    .lineLimit(1)
                    .minimumScaleFactor(dynamicTypeSize >= .xxLarge ? 0.5 : 1)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(titleIdentifier)
                if let mode { mode }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let onSearch {
                SQIconButton("magnifyingglass", label: searchLabel, identifier: searchIdentifier, action: onSearch)
            }
            if let onNotifications {
                SQIconButton("bell", label: "Notifications", identifier: "header.notifications", action: onNotifications)
                    .overlay(alignment: .topTrailing) {
                        if services.unreadNotifications > 0 {
                            SQCountBadge(count: services.unreadNotifications)
                                .offset(x: 4, y: -2)
                                .allowsHitTesting(false)
                        }
                    }
                    // Comme la cloche de l'Accueil : le nombre en valeur, le libellé reste « Notifications ».
                    .accessibilityValue(services.unreadNotifications > 0
                                        ? Text(services.unreadNotifications, format: .number) : Text(""))
            }
        }
        .padding(.top, SQSpace.xs)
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
                        .sqSurface(SQColor.chip, in: Circle())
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
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            SQTabActionLabel(title: title, systemImage: systemImage)
                .contentShape(Capsule())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityIdentifier(identifier)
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
        .sqSurface(SQColor.surface, in: Capsule())
        .sqShadowSoft()
    }
}

/// L'action d'un onglet telle que la montrent sa pilule et l'aperçu du glissé.
struct SQTabQuickAction: Equatable {
    let title: LocalizedStringKey
    let systemImage: String
}

extension View {
    /// Pose l'action de l'onglet en bas à gauche, au-dessus de la barre et de son fondu.
    func sqTabAction(
        _ title: LocalizedStringKey,
        systemImage: String = "plus",
        identifier: String,
        isShown: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        overlay(alignment: .bottomLeading) {
            if isShown {
                SQTabActionButton(title: title, systemImage: systemImage, identifier: identifier, action: action)
                    .padding(.leading, SQSpace.lg)
                    // La réserve du dock n'atteint pas ce calque : la marge ajoute le dock et son
                    // fondu (même règle que l'ancien crayon du fil), sinon il le recouvre.
                    .padding(.bottom, SQDock.floatingOverlayInset(SQSpace.sm))
            }
        }
    }
}

/// « Débit ⌄ » : le mode de l'onglet, sous son titre, à l'encre de l'accent. Compact à l'œil,
/// 44 pt au doigt : la zone de toucher déborde de 7 pt au-dessus et au-dessous sans pousser
/// la mise en page.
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
        // Sous un titre qui se réduit en très grand texte, le mode ne doit pas le dépasser.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .padding(.vertical, -7)
    }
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
        .presentationDetents(detents)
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
