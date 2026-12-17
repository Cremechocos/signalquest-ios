import SwiftUI
import UIKit
import UserNotifications

/// Shims de rétro-compatibilité iOS 16 : on garde les APIs iOS 17/18/26 derrière
/// `#available` (sans perdre les rendus récents) et on fournit un repli iOS 16.
/// Même idiome que `SQMotion`/`SQGlass`.
extension View {
    /// `onChange(of:)` rétro-compatible : signature `(ancienne, nouvelle)` sur
    /// iOS 17+, repli sur la signature mono-argument iOS 16 (l'ancienne valeur est
    /// suivie via un `@State` interne). Tous les appels de l'app utilisent déjà la
    /// forme à deux paramètres `{ _, new in }`.
    func onChangeCompat<V: Equatable>(of value: V, perform action: @escaping (_ oldValue: V, _ newValue: V) -> Void) -> some View {
        modifier(OnChangeCompatModifier(value: value, action: action))
    }

    /// `.symbolEffect(.bounce, value:)` (iOS 17+), sinon no-op.
    @ViewBuilder
    func symbolEffectBounceCompat<V: Equatable>(value: V) -> some View {
        if #available(iOS 17.0, *) {
            self.symbolEffect(.bounce, value: value)
        } else {
            self
        }
    }

    /// Limite la largeur de lecture et centre le contenu sur les classes de taille
    /// « regular » (iPad, Split View large) pour éviter des lignes de texte et des
    /// cartes étirées sur ~1024 pt (« iPhone étiré »). AUCUN effet sur iPhone
    /// (compact) : sûr à appliquer sur les écrans à contenu texte (UI-01/UXP-04/F-04).
    func sqReadableWidth(_ maxWidth: CGFloat = 700) -> some View {
        modifier(SQReadableWidthModifier(maxWidth: maxWidth))
    }

    /// Feuille Halo : 26 pt de coins en haut, poignée visible, fond carte (ou
    /// papier quand la feuille contient des cartes). Coins et fond sont iOS 16.4+ ;
    /// avant, la feuille système garde les siens.
    func sqSheet(background: Color = SQColor.surface) -> some View {
        modifier(SQSheetModifier(background: background))
    }

    /// `.presentationBackground(_:)` est iOS 16.4+ ; sur 16.0–16.3, fond de sheet par défaut.
    @ViewBuilder
    func presentationBackgroundCompat<S: ShapeStyle>(_ style: S) -> some View {
        modifier(SQPresentationBackground(style: style))
    }

    /// `.toolbarTitleDisplayMode(.inline)` (iOS 17+) → repli `navigationBarTitleDisplayMode`.
    @ViewBuilder
    func toolbarTitleInlineCompat() -> some View {
        if #available(iOS 17.0, *) {
            self.toolbarTitleDisplayMode(.inline)
        } else {
            self.navigationBarTitleDisplayMode(.inline)
        }
    }

    /// `.toolbarTitleDisplayMode(.large)` (iOS 17+) → repli `navigationBarTitleDisplayMode`.
    @ViewBuilder
    func toolbarTitleLargeCompat() -> some View {
        if #available(iOS 17.0, *) {
            self.toolbarTitleDisplayMode(.large)
        } else {
            self.navigationBarTitleDisplayMode(.large)
        }
    }

    /// `.navigationDestination(item:)` (iOS 17+) → repli iOS 16 via `isPresented`.
    @ViewBuilder
    func navigationDestinationItemCompat<Item: Hashable, Destination: View>(
        _ item: Binding<Item?>,
        @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        // `.id(value)` : si la cible change pendant que l'écran est affiché (ex.
        // notification pour la conversation B pendant qu'on lit A), SwiftUI doit
        // recréer la destination. Sans identité, iOS 16 gardait la vue de A et
        // son état sous l'en-tête de B (SOC-11).
        if #available(iOS 17.0, *) {
            self.navigationDestination(item: item) { destination($0).id($0) }
        } else {
            self.navigationDestination(isPresented: Binding(
                get: { item.wrappedValue != nil },
                set: { if !$0 { item.wrappedValue = nil } }
            )) {
                if let value = item.wrappedValue { destination(value).id(value) }
            }
        }
    }
}

private struct OnChangeCompatModifier<V: Equatable>: ViewModifier {
    let value: V
    let action: (V, V) -> Void
    @State private var previous: V?

    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.onChange(of: value) { oldValue, newValue in action(oldValue, newValue) }
        } else {
            content.onChange(of: value) { newValue in
                action(previous ?? newValue, newValue)
                previous = newValue
            }
        }
    }
}

extension UNUserNotificationCenter {
    /// `setBadgeCount` (iOS 17+) sinon repli sur `applicationIconBadgeNumber`.
    func setBadgeCountCompat(_ count: Int) {
        if #available(iOS 17.0, *) {
            setBadgeCount(count)
        } else {
            Task { @MainActor in UIApplication.shared.applicationIconBadgeNumber = count }
        }
    }
}

/// Cf. `View.sqReadableWidth(_:)` : cape la largeur de lecture et centre le contenu
/// sur iPad / Split View large, sans effet sur iPhone (compact).
private struct SQReadableWidthModifier: ViewModifier {
    let maxWidth: CGFloat
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        if horizontalSizeClass == .regular {
            content
                .frame(maxWidth: maxWidth)
                .frame(maxWidth: .infinity)
        } else {
            content
        }
    }
}


/// Fond de feuille, sensible à « Réduire la transparence ».
///
/// Le réglage système impose une surface opaque : les matériaux translucides
/// sont donc remplacés par `SQColor.surface`. Passer par cette primitive
/// (comme `sqDockChrome` pour le dock) fait que le réglage est honoré partout
/// où l'app présente une feuille, sans avoir à le rappeler sur chaque site.
private struct SQSheetModifier: ViewModifier {
    let background: Color
    @Environment(\.sqUsesLiquidGlass) private var usesGlass

    @ViewBuilder
    func body(content: Content) -> some View {
        if usesGlass {
            // Liquid Glass (lot 4) : la feuille en verre d'iOS, ses coins et son fond.
            content.presentationDragIndicator(.visible)
                .environment(\.sqPresentation, .sheet)
        } else if #available(iOS 16.4, *) {
            content
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(SQRadius.xxl)
                .presentationBackgroundCompat(background)
        } else {
            content.presentationDragIndicator(.visible)
        }
    }
}

private struct SQPresentationBackground<S: ShapeStyle>: ViewModifier {
    let style: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.sqUsesLiquidGlass) private var usesGlass

    @ViewBuilder
    func body(content: Content) -> some View {
        if usesGlass {
            // Liquid Glass (lot 4) : le fond de verre de la feuille système.
            content
        } else if #available(iOS 16.4, *) {
            if reduceTransparency {
                content.presentationBackground(SQColor.surface)
            } else {
                content.presentationBackground(style)
            }
        } else {
            content
        }
    }
}

/// « Tirer pour actualiser » dont l'action tourne dans sa propre tâche. SwiftUI annule la tâche
/// du geste quand l'écran se redessine pendant le rafraîchissement ; `APIClient` lève alors
/// `cancelled`, même après un 200, et l'écran gardait ses anciennes données sans rien dire
/// (IOS-090, fil Communauté, 29/11 : les requêtes finissaient en -999 en 9 à 18 ms).
enum SQRefresh {
    /// Lance `action` hors de la tâche appelante, que son annulation n'atteint donc pas, et
    /// attend sa fin : l'indicateur du geste reste jusqu'au bout du chargement.
    static func run(_ action: @escaping @MainActor @Sendable () async -> Void) async {
        await Task { await action() }.value
    }
}

extension View {
    /// `.refreshable` protégé de l'annulation du geste (voir `SQRefresh`).
    func sqRefreshable(_ action: @escaping @MainActor @Sendable () async -> Void) -> some View {
        refreshable { await SQRefresh.run(action) }
    }

    /// Garde le balayage retour d'un écran poussé dont la barre de navigation
    /// est masquée (en-tête maison) : UIKit coupe ce geste avec la barre, et la
    /// messagerie ne se quittait plus que par le chevron (SOC-30).
    func sqKeepsSwipeBack() -> some View {
        background(SQSwipeBackEnabler().frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

/// Se substitue au délégué du geste de retour tant que l'écran est affiché,
/// puis rend la main au délégué d'origine : les autres écrans gardent le
/// comportement système.
private struct SQSwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var recognizer: UIGestureRecognizer?
        private weak var previousDelegate: UIGestureRecognizerDelegate?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let recognizer = navigationController?.interactivePopGestureRecognizer,
                  recognizer.delegate !== self else { return }
            previousDelegate = recognizer.delegate
            self.recognizer = recognizer
            recognizer.delegate = self
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard let recognizer, recognizer.delegate === self else { return }
            recognizer.delegate = previousDelegate
            self.recognizer = nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1
        }
    }
}

// Le contexte appartient au contenu présenté, indépendamment de la présence
// d’une barre personnalisée, du nombre de détentes ou de la pile de navigation.
extension View {
    func sqPresent<Presented: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                    @ViewBuilder content: @escaping () -> Presented) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) {
            content().environment(\.sqPresentation, .sheet)
        }
    }

    func sqPresent<Item: Identifiable, Presented: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
                                                        @ViewBuilder content: @escaping (Item) -> Presented) -> some View {
        sheet(item: item, onDismiss: onDismiss) { value in
            content(value).environment(\.sqPresentation, .sheet)
        }
    }

    func sqCover<Presented: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                  @ViewBuilder content: @escaping () -> Presented) -> some View {
        fullScreenCover(isPresented: isPresented, onDismiss: onDismiss) {
            content().environment(\.sqPresentation, .fullScreen)
        }
    }

    func sqCover<Item: Identifiable, Presented: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
                                                      @ViewBuilder content: @escaping (Item) -> Presented) -> some View {
        fullScreenCover(item: item, onDismiss: onDismiss) { value in
            content(value).environment(\.sqPresentation, .fullScreen)
        }
    }
}
