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
    @ViewBuilder let page: () -> Page
    @ViewBuilder let drawer: () -> Drawer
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
            let shown = isExpanded ? geo.size.width : Self.drawerWidth(for: geo.size.width)
            ZStack(alignment: .topLeading) {
                if isPresented {
                    drawer()
                        .environment(\.sqAccountSpaceExpanded, $isExpanded)
                        .frame(width: shown)
                        .frame(maxHeight: .infinity)
                        .background(SQColor.bg.ignoresSafeArea())
                        .transition(.move(edge: .leading))
                        .accessibilityAddTraits(.isModal)
                        .accessibilityAction(.escape) { close() }
                        .accessibilityIdentifier("account.drawer")
                }
                page()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: isPresented ? 32 : 0, style: .continuous))
                    .shadow(color: .black.opacity(isPresented ? 0.16 : 0), radius: 24, x: -6)
                    .offset(x: isPresented ? Self.pageOffset(shown: shown, drag: dragTranslation) : 0)
                    .allowsHitTesting(!isPresented)
                    .accessibilityHidden(isPresented)
                    .overlay(alignment: .topLeading) {
                        if isPresented && !isExpanded {
                            // Le bord de la page referme le tiroir, au toucher comme au glissé.
                            Color.clear
                                .contentShape(Rectangle())
                                .frame(width: max(0, geo.size.width - shown), height: geo.size.height)
                                .offset(x: shown)
                                .onTapGesture { close() }
                                .accessibilityElement()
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
