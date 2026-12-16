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
    @EnvironmentObject private var services: AppServices
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: SQSpace.sm) {
            SQAccountButton()
            Text(title)
                .font(SQFont.display(30, .bold, relativeTo: .largeTitle))
                .foregroundStyle(SQColor.label)
                // Une ligne qui se réduit plutôt que de pousser les boutons en très grand texte (UI-15).
                // Seulement aux grandes tailles : dans une List (Messages), la réduction jouait à tort.
                .lineLimit(1)
                .minimumScaleFactor(dynamicTypeSize >= .xxLarge ? 0.5 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(titleIdentifier)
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
                    .lineLimit(1)
            }
            .padding(.leading, SQSpace.sm + 2)
            .padding(.trailing, SQSpace.lg)
            .frame(minHeight: 48)
            .sqSurface(SQColor.surface, in: Capsule())
            .sqShadowSoft()
            .contentShape(Capsule())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityIdentifier(identifier)
    }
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
