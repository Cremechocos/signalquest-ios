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

    /// Écarte un en-tête maison de ce qui occupe le coin haut gauche de la fenêtre : les boutons rouge,
    /// jaune et vert d'une fenêtre d'iPad, qui recouvraient l'avatar et le retour, ou le grand arrondi de
    /// l'iPhone Duo déplié. `margin` : celle qu'il a déjà depuis le bord.
    func sqClearsWindowCorner(margin: CGFloat = SQSpace.lg, lowersHeader: Bool = true) -> some View {
        modifier(SQWindowCornerClearance(margin: margin, lowersHeader: lowersHeader))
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
            self.navigationDestination(item: item) { destination($0).id($0).modifier(SQPushedDockReserve()) }
        } else {
            self.navigationDestination(isPresented: Binding(
                get: { item.wrappedValue != nil },
                set: { if !$0 { item.wrappedValue = nil } }
            )) {
                if let value = item.wrappedValue { destination(value).id(value).modifier(SQPushedDockReserve()) }
            }
        }
    }
}

/// Une page qu'une vue peut pousser : un drapeau, ou une valeur à montrer.
///
/// Plusieurs `navigationDestination` posées sur une même vue se redéposent leur demande l'une après
/// l'autre à chaque ouverture. Dès que le processeur est chargé, la boucle ne se referme plus et
/// l'app reste figée (15 à 35 s mesurées le 22/12, iOS 27). `sqPushes` les réunit derrière une seule.
@MainActor
struct SQPush {
    /// La page ouverte : son nom et, pour une page de détail, la valeur montrée.
    struct Key: Hashable, Identifiable {
        let name: String
        let value: AnyHashable
        var id: Key { self }
    }

    let name: String
    let key: () -> Key?
    let close: () -> Void
    let content: (Key) -> AnyView

    static func page(
        _ name: String,
        isPresented: Binding<Bool>,
        @ViewBuilder content: @escaping () -> some View
    ) -> SQPush {
        SQPush(
            name: name,
            key: { isPresented.wrappedValue ? Key(name: name, value: true) : nil },
            close: { isPresented.wrappedValue = false },
            content: { _ in AnyView(content()) }
        )
    }

    static func item<Item: Hashable>(
        _ name: String,
        _ item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item) -> some View
    ) -> SQPush {
        SQPush(
            name: name,
            key: { item.wrappedValue.map { Key(name: name, value: AnyHashable($0)) } },
            close: { item.wrappedValue = nil },
            // La valeur vient de la clé : pendant le retour, `item` est déjà vide.
            content: { key in
                guard let value = key.value.base as? Item else { return AnyView(EmptyView()) }
                return AnyView(content(value))
            }
        )
    }

    /// La page à montrer. Deux pages ouvertes à la fois (une notification touchée dans la cloche
    /// ouvre une conversation) : la dernière demandée, celle qui n'était pas déjà montrée.
    static func top(of open: [Key], shown: Key?) -> Key? {
        guard open.count > 1 else { return open.first }
        return open.first { $0.name != shown?.name } ?? open.first
    }

    /// Ce que la pile montre tant que la relève n'est pas décidée : la page déjà affichée.
    static func displayed(of open: [Key], shown: Key?) -> Key? {
        open.first { $0.name == shown?.name } ?? open.first
    }

    static func open(_ pushes: [SQPush]) -> [Key] { pushes.compactMap { $0.key() } }

    /// Referme toutes les pages ouvertes, sauf `kept`.
    static func close(_ pushes: [SQPush], except kept: Key? = nil) {
        for push in pushes where push.key() != nil && push.name != kept?.name { push.close() }
    }

    static func view(for key: Key, in pushes: [SQPush]) -> AnyView {
        pushes.first { $0.name == key.name }?.content(key) ?? AnyView(EmptyView())
    }
}

extension View {
    /// Toutes les pages que cette vue peut pousser, derrière une seule destination de navigation.
    func sqPushes(_ pushes: [SQPush]) -> some View {
        modifier(SQPushesModifier(pushes: pushes))
    }

    /// Les mêmes pages en feuille, là où rien ne peut être poussé : les deux colonnes de Messages sur
    /// iPad, où une page demandée ne s'ouvrait nulle part, même avec sa propre pile (22/12).
    func sqPushesInSheet(_ pushes: [SQPush], in tab: AppRouter.AppTab) -> some View {
        modifier(SQPushesInSheetModifier(pushes: pushes, tab: tab))
    }
}

private struct SQPushesInSheetModifier: ViewModifier {
    let pushes: [SQPush]
    let tab: AppRouter.AppTab
    @EnvironmentObject private var router: AppRouter

    func body(content: Content) -> some View {
        content
            .sqPresent(item: Binding<SQPush.Key?>(
                get: { SQPush.open(pushes).first },
                set: { if $0 == nil { SQPush.close(pushes) } }
            )) { key in
                NavigationStack { SQPush.view(for: key, in: pushes) }
            }
            // Une ligne touchée dans la page mène ailleurs : la feuille ne reste pas par-dessus.
            .onChangeCompat(of: router.selectedTab) { _, selected in
                if selected != tab { SQPush.close(pushes) }
            }
            .onChangeCompat(of: router.openConversationId) { _, id in
                if id != nil { SQPush.close(pushes) }
            }
    }
}

private struct SQPushesModifier: ViewModifier {
    let pushes: [SQPush]
    @State private var shown: SQPush.Key?
    /// Une page remplacée peut en porter d'autres : la pile revient d'abord à cette vue, le temps
    /// du retour, puis la nouvelle page s'ouvre (comme `popRoutedDestination` du fil).
    @State private var isReplacing = false

    func body(content: Content) -> some View {
        let open = SQPush.open(pushes)
        content
            .navigationDestinationItemCompat(Binding<SQPush.Key?>(
                get: { isReplacing ? nil : SQPush.displayed(of: SQPush.open(pushes), shown: shown) },
                set: { if $0 == nil, !isReplacing { SQPush.close(pushes) } }
            )) { key in SQPush.view(for: key, in: pushes) }
            .onChangeCompat(of: open) { _, open in
                let top = SQPush.top(of: open, shown: shown)
                // Page ouverte clavier sorti : il revenait avec le retour, mais par-dessus le champ (24/12).
                if shown == nil, top != nil {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
                if let shown, let top, shown.name != top.name { isReplacing = true }
                shown = top
                if open.count > 1 { SQPush.close(pushes, except: top) }
            }
            .task(id: isReplacing) {
                guard isReplacing else { return }
                try? await Task.sleep(nanoseconds: 450_000_000)
                isReplacing = false
            }
    }
}

/// Suit la valeur d'avant pour le repli iOS 16 : elle part de la valeur à la création,
/// comme `onChange(of:initial: false)` sous iOS 17.
struct SQPreviousValue<V> {
    private(set) var previous: V

    init(startingAt value: V) { previous = value }

    /// Rend l'ancienne valeur et retient la nouvelle.
    mutating func advance(to newValue: V) -> V {
        defer { previous = newValue }
        return previous
    }
}

private struct OnChangeCompatModifier<V: Equatable>: ViewModifier {
    let value: V
    let action: (V, V) -> Void
    @State private var tracker: SQPreviousValue<V>

    init(value: V, action: @escaping (V, V) -> Void) {
        self.value = value
        self.action = action
        _tracker = State(initialValue: SQPreviousValue(startingAt: value))
    }

    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.onChange(of: value) { oldValue, newValue in action(oldValue, newValue) }
        } else {
            content.onChange(of: value) { newValue in
                action(tracker.advance(to: newValue), newValue)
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
    @Environment(\.sqWindowCornerInset) private var cornerInset
    @State private var columnCornerInset: CGFloat?

    /// Toujours la même structure, bornée ou non : avec un `if`, plier ou déplier un iPhone Duo
    /// (ou réduire la fenêtre sur iPad) recréait la page, qui perdait défilement et saisie.
    func body(content: Content) -> some View {
        let isWide = horizontalSizeClass == .regular
        content
            .environment(\.sqWindowCornerInset, isWide && cornerInset > 0 ? columnCornerInset ?? cornerInset : cornerInset)
            .frame(maxWidth: isWide ? maxWidth : nil)
            .frame(maxWidth: isWide ? .infinity : nil)
            .background {
                // Fenêtre d'iPad seulement. La position à l'écran ne sert pas : lue pendant l'ouverture de la
                // fenêtre, elle restait fausse et envoyait l'en-tête au milieu.
                if cornerInset > 0 {
                    GeometryReader { geo in
                        let left = SQWindowCornerClearance.inset(cornerInset, inColumn: maxWidth, of: geo.size.width)
                        Color.clear
                            .onAppear { columnCornerInset = left }
                            .onChangeCompat(of: left) { _, left in columnCornerInset = left }
                    }
                }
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
    ///
    /// `onBlocked` : l'écran ne se quitte pas sans une réponse ; le geste la demande au lieu de fermer.
    func sqKeepsSwipeBack(onBlocked: (() -> Void)? = nil) -> some View {
        background(SQSwipeBackEnabler(onBlocked: onBlocked).frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

/// Se substitue au délégué du geste de retour tant que l'écran est affiché,
/// puis rend la main au délégué d'origine : les autres écrans gardent le
/// comportement système.
private struct SQSwipeBackEnabler: UIViewControllerRepresentable {
    let onBlocked: (() -> Void)?

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.onBlocked = onBlocked }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var recognizer: UIGestureRecognizer?
        private weak var previousDelegate: UIGestureRecognizerDelegate?
        var onBlocked: (() -> Void)?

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
            guard (navigationController?.viewControllers.count ?? 0) > 1 else { return false }
            guard let onBlocked else { return true }
            DispatchQueue.main.async(execute: onBlocked)
            return false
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
