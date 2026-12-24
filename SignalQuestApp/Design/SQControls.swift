import SwiftUI

// MARK: - Interrupteur

/// Interrupteur Halo, le même que celui du Web (`components/ui/Switch.tsx`) :
/// piste pleine de 44 × 26 pt, `controlTrack` éteinte et carmin allumée, pouce rond
/// de 20 pt. Posé à la racine de l'app, chaque `Toggle` le prend sans changer son
/// code. L'accessibilité reste celle d'un interrupteur système : SwiftUI la garde
/// déjà à un `Toggle` stylé (vérifié par les tests d'interface sans
/// `accessibilityRepresentation`), qui la rend ici explicite. VoiceOver, le
/// Contrôle de sélection et les tests y voient le même élément qu'avant. Toute la rangée bascule,
/// libellé compris, comme un `Toggle` hors liste et comme le libellé du Web.
struct SQToggleStyle: ToggleStyle {
    /// `false` pour un interrupteur seul dans une rangée qui porte déjà son titre
    /// (à la place de `.labelsHidden()`, qu'un style maison ne voit pas).
    var showsLabel = true

    func makeBody(configuration: Configuration) -> some View {
        SQToggleBody(configuration: configuration, showsLabel: showsLabel)
    }
}

private struct SQToggleBody: View {
    let configuration: ToggleStyleConfiguration
    let showsLabel: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Réglage Liquid Glass (lot 4, 16/12) : l'interrupteur d'iOS 26, en verre ; jamais sans le réglage.
    @Environment(\.sqUsesLiquidGlass) private var usesGlass

    var body: some View {
        if usesGlass {
            // Le dessin natif de la MÊME configuration : un Toggle imbriqué devenait un second
            // élément, sans l'identifiant ni le libellé posés sur le premier.
            if showsLabel {
                SwitchToggleStyle(tint: SQColor.brandRed).makeBody(configuration: configuration)
            } else {
                SwitchToggleStyle(tint: SQColor.brandRed).makeBody(configuration: configuration)
                    .labelsHidden()
            }
        } else {
            haloBody
        }
    }

    private var haloBody: some View {
        HStack(spacing: SQSpace.md) {
            if showsLabel {
                configuration.label
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            SQSwitchTrack(isOn: configuration.isOn)
                .opacity(isEnabled ? 1 : 0.46)
        }
        // Cible de 44 pt de haut autour de la piste de 26, sans grandir la rangée : la
        // zone de toucher déborde de 9 pt en haut et en bas, jamais sur les côtés.
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .padding(.vertical, -9)
        .onTapGesture {
            guard isEnabled else { return }
            withAnimation(reduceMotion ? nil : SQMotion.fast) { configuration.isOn.toggle() }
        }
        .accessibilityRepresentation {
            if showsLabel {
                Toggle(isOn: configuration.$isOn) { configuration.label }
            } else {
                Toggle(isOn: configuration.$isOn) { configuration.label }.labelsHidden()
            }
        }
    }
}

/// Dessin de l'interrupteur : piste de 44 × 26, pouce de 20 posé à 3 pt du bord.
struct SQSwitchTrack: View {
    let isOn: Bool

    var body: some View {
        Capsule(style: .continuous)
            .fill(isOn ? SQColor.brandRed : SQColor.controlTrack)
            .frame(width: 44, height: 26)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(SQColor.switchThumb)
                    .frame(width: 20, height: 20)
                    .shadow(color: SQColor.shadowThumb, radius: 2.5, x: 0, y: 1)
                    .padding(3)
            }
    }
}

// MARK: - Curseur

/// Curseur Halo : rail de 6 pt sur `controlTrack`, rempli de carmin jusqu'au pouce,
/// pouce carmin de 28 pt cerclé du blanc du pouce des interrupteurs, comme les
/// curseurs du Web. 44 pt de haut au doigt. L'accessibilité est celle d'un
/// `Slider` système (`accessibilityRepresentation`, indispensable ici : sans elle
/// ce ne serait qu'une forme), et les libellé, valeur et identifiant posés par
/// l'appelant s'y appliquent comme avant.
struct SQSlider: View {
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    var step: Double = 0
    var onEditingChanged: (Bool) -> Void = { _ in }

    @Environment(\.isEnabled) private var isEnabled
    @State private var isDragging = false

    private static let thumb: CGFloat = 28
    private static let rail: CGFloat = 6

    init(value: Binding<Double>, in bounds: ClosedRange<Double>, step: Double = 0,
         onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        _value = value
        self.bounds = bounds
        self.step = step
        self.onEditingChanged = onEditingChanged
    }

    /// Réglage Liquid Glass (lot 4, 16/12) : le curseur d'iOS 26, en verre ; jamais sans le réglage.
    @Environment(\.sqUsesLiquidGlass) private var usesGlass

    var body: some View {
        if usesGlass {
            Group {
                if step > 0 {
                    Slider(value: $value, in: bounds, step: step, onEditingChanged: onEditingChanged)
                } else {
                    Slider(value: $value, in: bounds, onEditingChanged: onEditingChanged)
                }
            }
            .tint(SQColor.brandRed)
            // La hauteur du curseur Halo : basculer le réglage ne change pas la hauteur des rangées.
            .frame(height: 44)
        } else {
            haloBody
        }
    }

    private var haloBody: some View {
        GeometryReader { proxy in
            let usable = max(proxy.size.width - Self.thumb, 1)
            let x = Self.thumb / 2 + usable * fraction
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(SQColor.controlTrack)
                    .frame(height: Self.rail)
                Capsule(style: .continuous)
                    .fill(SQColor.brandRed)
                    .frame(width: x, height: Self.rail)
                Circle()
                    .fill(SQColor.brandRed)
                    .overlay { Circle().strokeBorder(SQColor.switchThumb, lineWidth: 3) }
                    .frame(width: Self.thumb, height: Self.thumb)
                    .shadow(color: SQColor.shadowThumb, radius: 3, x: 0, y: 2)
                    .scaleEffect(isDragging ? 1.08 : 1)
                    .offset(x: x - Self.thumb / 2)
            }
            .frame(height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        update(to: (drag.location.x - Self.thumb / 2) / usable)
                    }
                    .onEnded { _ in
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
            .animation(SQMotion.fast, value: isDragging)
        }
        .frame(height: 44)
        .opacity(isEnabled ? 1 : 0.46)
        .accessibilityRepresentation {
            if step > 0 {
                Slider(value: $value, in: bounds, step: step, onEditingChanged: onEditingChanged)
            } else {
                Slider(value: $value, in: bounds, onEditingChanged: onEditingChanged)
            }
        }
    }

    private var fraction: CGFloat {
        let span = bounds.upperBound - bounds.lowerBound
        guard span > 0 else { return 0 }
        return CGFloat(min(max((value - bounds.lowerBound) / span, 0), 1))
    }

    private func update(to proportion: CGFloat) {
        let next = Self.value(at: Double(proportion), in: bounds, step: step)
        if next != value { value = next }
    }

    /// Valeur sous le doigt : la proportion du rail, bornée, arrondie au pas.
    static func value(at proportion: Double, in bounds: ClosedRange<Double>, step: Double) -> Double {
        let clamped = min(max(proportion, 0), 1)
        var next = bounds.lowerBound + clamped * (bounds.upperBound - bounds.lowerBound)
        if step > 0 {
            next = bounds.lowerBound + ((next - bounds.lowerBound) / step).rounded() * step
        }
        return min(max(next, bounds.lowerBound), bounds.upperBound)
    }
}


// MARK: - Choix en feuille

/// Liste d'un seul choix présentée en feuille, à la place d'un menu système (choix
/// d'Alexandre du 15/12, « sélecteur en feuille », confirmé sur maquette le 16/12) :
/// les options d'un `Picker` en style inline, coche à l'encre comme les listes des
/// feuilles de la carte, et la feuille se referme dès qu'on choisit.
struct SQChoiceSheet<Value: Hashable, Options: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let identifier: String
    @ViewBuilder let options: Options
    @Environment(\.dismiss) private var dismiss
    @State private var headerHeight: CGFloat = 0
    @State private var listHeight: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            SQSheetHeader(title, closeIdentifier: "\(identifier).close")
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: SQActionSheetHeightKey.self, value: proxy.size.height)
                })
            List {
                Picker(selection: $selection) { options } label: { Text(title) }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .font(SQType.callout(.semibold))
                    .foregroundStyle(SQColor.label)
                    .listRowBackground(SQColor.surface)
            }
            .tint(SQColor.label)
            .scrollContentBackground(.hidden)
            .sqListContentHeight($listHeight)
        }
        .signalQuestBackground()
        .onPreferenceChange(SQActionSheetHeightKey.self) { value in
            if value > 0, headerHeight != value { headerHeight = value }
        }
        // Hauteur des options (remarque d'Alexandre du 16/12, « trop grande ou vide ») :
        // trois choix ne prennent plus une demi-page. Avant iOS 18, demi-page et grande.
        .presentationDetents(fittedDetents)
        // Une seule hauteur : iOS masquerait la poignée ; la feuille Halo la garde, avec ses coins.
        .sqSheet(background: SQColor.bg)
        .sqFittedSizingCompat()
        .onChangeCompat(of: selection) { _, _ in dismiss() }
    }

    private var fittedDetents: Set<PresentationDetent> {
        guard let listHeight, headerHeight > 0 else { return [.medium, .large] }
        return [.height(headerHeight + listHeight)]
    }
}

/// N'importe quelle rangée qui ouvre la feuille de choix : l'appelant garde son
/// dessin (icône, valeur, chevron), le choix passe par `SQChoiceSheet`. Sans
/// identifiant, la rangée garde ceux de son libellé (un identifiant sur le bouton
/// écraserait ceux de ses enfants).
struct SQChoiceButton<Value: Hashable, Options: View, Label: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let identifier: String?
    @ViewBuilder let options: Options
    @ViewBuilder let label: Label
    @State private var showsChoices = false

    init(_ title: LocalizedStringKey, selection: Binding<Value>, identifier: String?,
         @ViewBuilder options: () -> Options, @ViewBuilder label: () -> Label) {
        self.title = title
        _selection = selection
        self.identifier = identifier
        self.options = options()
        self.label = label()
    }

    var body: some View {
        identified(Button { showsChoices = true } label: { label }.buttonStyle(.plain))
            .sqPresent(isPresented: $showsChoices) {
                SQChoiceSheet(title: title, selection: $selection, identifier: identifier ?? "choice") { options }
            }
    }

    @ViewBuilder
    private func identified<Content: View>(_ content: Content) -> some View {
        if let identifier { content.accessibilityIdentifier(identifier) } else { content }
    }
}

/// Rangée de liste « titre … valeur › » qui ouvre la feuille de choix : remplace un
/// `Picker` posé dans un `Form` ou une `List`, qu'iOS dessinait en menu « ⌃⌄ ».
struct SQChoiceRow<Value: Hashable, Options: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let valueLabel: String
    let identifier: String
    @ViewBuilder let options: Options

    init(_ title: LocalizedStringKey, selection: Binding<Value>, value: String, identifier: String,
         @ViewBuilder options: () -> Options) {
        self.title = title
        _selection = selection
        self.valueLabel = value
        self.identifier = identifier
        self.options = options()
    }

    var body: some View {
        SQChoiceButton(title, selection: $selection, identifier: identifier) { options } label: {
            HStack(spacing: SQSpace.sm) {
                Text(title).foregroundStyle(SQColor.label)
                Spacer(minLength: SQSpace.sm)
                Text(verbatim: valueLabel)
                    .foregroundStyle(SQColor.labelSecondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                SQChoiceChevron()
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityValue(Text(verbatim: valueLabel))
    }
}

/// Chevron d'une rangée qui ouvre une liste.
struct SQChoiceChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(SQColor.labelTertiary)
            .accessibilityHidden(true)
    }
}

// MARK: - Compteur

/// Compteur Halo (choix d'Alexandre du 16/12) : le libellé, puis « − » et « + » en
/// boutons ronds pastille grise, à la place du `Stepper` d'iOS 26. Pour VoiceOver,
/// c'est un `Stepper` système (`accessibilityRepresentation`).
struct SQStepper<Label: View>: View {
    @Binding var value: Int
    let bounds: ClosedRange<Int>
    let identifier: String
    @ViewBuilder let label: Label

    init(value: Binding<Int>, in bounds: ClosedRange<Int>, identifier: String, @ViewBuilder label: () -> Label) {
        _value = value
        self.bounds = bounds
        self.identifier = identifier
        self.label = label()
    }

    var body: some View {
        HStack(spacing: SQSpace.sm) {
            label.frame(maxWidth: .infinity, alignment: .leading)
            SQIconButton("minus", label: "Diminuer", identifier: "\(identifier).decrement") {
                if value > bounds.lowerBound { value -= 1 }
            }
            .disabled(value <= bounds.lowerBound)
            .opacity(value <= bounds.lowerBound ? 0.46 : 1)
            SQIconButton("plus", label: "Augmenter", identifier: "\(identifier).increment") {
                if value < bounds.upperBound { value += 1 }
            }
            .disabled(value >= bounds.upperBound)
            .opacity(value >= bounds.upperBound ? 0.46 : 1)
        }
        .accessibilityRepresentation {
            Stepper(value: $value, in: bounds) { label }
        }
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Feuille d'actions

/// Une action d'une feuille d'actions Halo (lot UI 4, choix d'Alexandre du 15/12 :
/// les menus « ⋯ » et les feuilles de confirmation système deviennent nos feuilles).
/// Remplace un `Button` de `Menu` ou de `confirmationDialog`. Dans une feuille,
/// l'action ne part qu'une fois la feuille refermée : elle peut en ouvrir une autre
/// (signaler, confirmer) sans que SwiftUI refuse la seconde présentation.
struct SQAction: View {
    let title: Text
    var subtitle: Text?
    var systemImage: String?
    var role: ButtonRole?
    let action: @MainActor () -> Void
    @Environment(\.sqActionCommit) private var commit
    @Environment(\.sqActionLayout) private var layout
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: LocalizedStringKey, subtitle: Text? = nil, systemImage: String? = nil, role: ButtonRole? = nil,
         action: @escaping @MainActor () -> Void) {
        self.init(Text(title), subtitle: subtitle, systemImage: systemImage, role: role, action: action)
    }

    /// Libellé déjà localisé ou nom propre (opérateur, membre), lu tel quel.
    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, subtitle: Text? = nil, systemImage: String? = nil, role: ButtonRole? = nil,
                            action: @escaping @MainActor () -> Void) {
        self.init(Text(String(title)), subtitle: subtitle, systemImage: systemImage, role: role, action: action)
    }

    init(_ title: Text, subtitle: Text? = nil, systemImage: String? = nil, role: ButtonRole? = nil,
         action: @escaping @MainActor () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.role = role
        self.action = action
    }

    private var isDestructive: Bool { role == .destructive }

    var body: some View {
        Button(role: role) {
            Haptics.light()
            if let commit { commit.run(action) } else { action() }
        } label: {
            switch layout {
            case .row:
                SQActionRowLabel(title: title, subtitle: subtitle, systemImage: systemImage, isDestructive: isDestructive)
            case .button:
                // Destructif : le bouton destructif Halo (`dangerSoft`, encre `dangerInk`) ;
                // sinon la capsule encre des actions de feuille.
                // Inactive : fond crème, filet et libellé gris lisibles, comme `GradientButton`.
                title
                    .font(SQType.callout(.semibold))
                    .foregroundStyle(!isEnabled ? GradientButton.inactiveInk
                                     : isDestructive ? SQColor.dangerInk : SQColor.onInk)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .padding(.horizontal, SQSpace.md)
                    .background(!isEnabled ? GradientButton.inactiveFill
                                : isDestructive ? SQColor.dangerSoft : SQColor.label, in: Capsule())
                    .overlay {
                        if !isEnabled {
                            Capsule().strokeBorder(GradientButton.inactiveLine, lineWidth: 1).allowsHitTesting(false)
                        }
                    }
                    .contentShape(Capsule())
            }
        }
        .buttonStyle(SQPressButtonStyle())
    }
}

/// Dessin d'une ligne de feuille d'actions : icône à gauche, libellé, rouge si destructif.
struct SQActionRowLabel<Trailing: View>: View {
    let title: Text
    var subtitle: Text?
    var systemImage: String?
    var isDestructive = false
    @ViewBuilder var trailing: Trailing
    @Environment(\.isEnabled) private var isEnabled

    init(title: Text, subtitle: Text? = nil, systemImage: String?, isDestructive: Bool = false,
         @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.isDestructive = isDestructive
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: SQSpace.md) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isDestructive ? SQColor.danger : SQColor.ink2)
                    .frame(width: 26)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                title
                    .font(SQType.callout(.semibold))
                    .foregroundStyle(isDestructive ? SQColor.danger : SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                // La précision de la planche, en deuxième ligne (« Annulable quelques secondes »).
                if let subtitle {
                    subtitle
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        // Grisé sur le contenu seul : le filet au-dessus de la ligne reste entier.
        .opacity(isEnabled ? 1 : 0.46)
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.sm)
        .frame(minHeight: 52)
        .overlay(alignment: .top) {
            // Filet au-dessus de chaque ligne ; celui de la première est rogné par la carte.
            Rectangle().fill(SQColor.separator).frame(height: 0.5).padding(.leading, SQSpace.lg)
        }
        .contentShape(Rectangle())
    }
}

/// Groupe de lignes d'une feuille d'actions, sur sa propre carte (remplace `Section`
/// et `Divider` d'un `Menu`).
struct SQActionSection<Content: View>: View {
    var header: Text?
    @ViewBuilder var content: Content

    init(_ header: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.header = header.map { Text($0) }
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            if let header {
                header
                    .font(SQType.subhead(.semibold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .padding(.horizontal, SQSpace.lg)
                    .sqHeader()
            }
            VStack(spacing: 0) { content }
                .padding(.top, -0.5)
                .background(SQColor.surface)
                .clipShape(RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        }
    }
}

/// Bascule dans une feuille d'actions : la feuille reste ouverte.
struct SQActionToggle: View {
    let title: Text
    var systemImage: String?
    @Binding var isOn: Bool

    init(_ title: LocalizedStringKey, systemImage: String? = nil, isOn: Binding<Bool>) {
        self.title = Text(title)
        self.systemImage = systemImage
        _isOn = isOn
    }

    init(_ title: Text, systemImage: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.systemImage = systemImage
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            SQActionRowLabel(title: title, systemImage: systemImage)
        }
        .toggleStyle(SQToggleStyle(showsLabel: true))
        .padding(.trailing, SQSpace.lg)
    }
}

/// Option cochée d'une feuille d'actions (remplace un `Picker` logé dans un `Menu`) :
/// choisir referme la feuille, comme le faisait le menu.
struct SQActionCheck: View {
    let title: Text
    var subtitle: Text?
    var systemImage: String?
    let isOn: Bool
    let action: @MainActor () -> Void
    @Environment(\.sqActionCommit) private var commit

    init(_ title: Text, subtitle: Text? = nil, systemImage: String? = nil, isOn: Bool,
         action: @escaping @MainActor () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.isOn = isOn
        self.action = action
    }

    init(_ title: LocalizedStringKey, subtitle: Text? = nil, systemImage: String? = nil, isOn: Bool,
         action: @escaping @MainActor () -> Void) {
        self.init(Text(title), subtitle: subtitle, systemImage: systemImage, isOn: isOn, action: action)
    }

    /// Libellé déjà localisé ou nom propre (marché, opérateur, lieu), lu tel quel.
    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, subtitle: Text? = nil, systemImage: String? = nil, isOn: Bool,
                            action: @escaping @MainActor () -> Void) {
        self.init(Text(String(title)), subtitle: subtitle, systemImage: systemImage, isOn: isOn, action: action)
    }

    var body: some View {
        Button {
            Haptics.selection()
            if let commit { commit.run(action) } else { action() }
        } label: {
            SQActionRowLabel(title: title, subtitle: subtitle, systemImage: systemImage) {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(SQColor.label)
                    .opacity(isOn ? 1 : 0)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Sous-menu d'une feuille d'actions (remplace un `Picker` ou un `Menu` imbriqué dans un
/// `Menu`) : la ligne montre la valeur et un chevron ; l'ouvrir remplace le contenu de la
/// feuille par le sien, avec un retour, sans fermer la feuille.
struct SQActionSubmenu<Content: View>: View {
    let title: Text
    var value: Text?
    var systemImage: String?
    let content: () -> Content
    @Environment(\.sqActionPush) private var push

    init(_ title: LocalizedStringKey, value: Text? = nil, systemImage: String? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = Text(title)
        self.value = value
        self.systemImage = systemImage
        self.content = content
    }

    var body: some View {
        Button {
            Haptics.selection()
            push?(SQActionPage(title: title, content: AnyView(content())))
        } label: {
            SQActionRowLabel(title: title, systemImage: systemImage) {
                HStack(spacing: SQSpace.sm) {
                    value?
                        .font(SQType.callout)
                        .foregroundStyle(SQColor.labelSecondary)
                        .lineLimit(1)
                    SQChoiceChevron()
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityValue(value ?? Text(verbatim: ""))
    }
}

/// Page d'une feuille d'actions ouverte par un sous-menu.
struct SQActionPage {
    let title: Text
    let content: AnyView
}

/// Remplace `Menu { … } label: { … }` : le libellé ouvre une feuille d'actions Halo,
/// titrée (le menu système n'en avait pas ; la croix de la feuille, si).
struct SQMenu<Actions: View, Label: View>: View {
    let title: Text
    let actions: () -> Actions
    @ViewBuilder let label: Label
    @State private var isPresented = false

    init(_ title: LocalizedStringKey, @ViewBuilder actions: @escaping () -> Actions, @ViewBuilder label: () -> Label) {
        self.init(Text(title), actions: actions, label: label)
    }

    init(_ title: Text, @ViewBuilder actions: @escaping () -> Actions, @ViewBuilder label: () -> Label) {
        self.title = title
        self.actions = actions
        self.label = label()
    }

    var body: some View {
        Button { isPresented = true } label: { label }
            .buttonStyle(.plain)
            .sqActionSheet(title, isPresented: $isPresented, actions: actions)
    }
}

/// Exécute l'action choisie : dans une confirmation, tout de suite puis la feuille se
/// ferme (comme `confirmationDialog`, dont les écrans lisent leur état à ce moment) ;
/// dans une feuille d'actions, une fois la feuille refermée (comme un `Menu`, qui
/// n'était pas une présentation et laissait l'action en ouvrir une).
struct SQActionCommit {
    let run: @MainActor (@escaping @MainActor () -> Void) -> Void
}

enum SQActionLayout { case row, button }

private struct SQActionCommitKey: EnvironmentKey {
    static var defaultValue: SQActionCommit? { nil }
}

private struct SQActionLayoutKey: EnvironmentKey {
    static var defaultValue: SQActionLayout { .row }
}

private struct SQActionPushKey: EnvironmentKey {
    static var defaultValue: (@MainActor (SQActionPage) -> Void)? { nil }
}

extension EnvironmentValues {
    var sqActionCommit: SQActionCommit? {
        get { self[SQActionCommitKey.self] }
        set { self[SQActionCommitKey.self] = newValue }
    }

    var sqActionLayout: SQActionLayout {
        get { self[SQActionLayoutKey.self] }
        set { self[SQActionLayoutKey.self] = newValue }
    }

    /// Ouvre la page d'un sous-menu dans la feuille d'actions qui le contient.
    var sqActionPush: (@MainActor (SQActionPage) -> Void)? {
        get { self[SQActionPushKey.self] }
        set { self[SQActionPushKey.self] = newValue }
    }
}

extension View {
    /// Feuille d'actions Halo (menu « ⋯ ») : titre et croix, lignes sur cartes, hauteur
    /// ajustée au contenu.
    func sqActionSheet<Actions: View>(_ title: Text, isPresented: Binding<Bool>,
                                       onCancel: (@MainActor () -> Void)? = nil,
                                       @ViewBuilder actions: @escaping () -> Actions) -> some View {
        modifier(SQActionSheetPresenter(isPresented: isPresented, defersActions: true, onCancel: onCancel) {
            SQActionSheetBody(kind: .menu(title), cancelTitle: "Annuler", message: EmptyView(), actions: actions())
        })
    }

    func sqActionSheet<Actions: View>(_ title: LocalizedStringKey, isPresented: Binding<Bool>,
                                       onCancel: (@MainActor () -> Void)? = nil,
                                       @ViewBuilder actions: @escaping () -> Actions) -> some View {
        sqActionSheet(Text(title), isPresented: isPresented, onCancel: onCancel, actions: actions)
    }

    /// Avec une phrase sous le titre (« Choisis le réseau réellement visible »).
    func sqActionSheet<Actions: View, Message: View>(_ title: Text, isPresented: Binding<Bool>,
                                                      onCancel: (@MainActor () -> Void)? = nil,
                                                      @ViewBuilder actions: @escaping () -> Actions,
                                                      @ViewBuilder message: @escaping () -> Message) -> some View {
        modifier(SQActionSheetPresenter(isPresented: isPresented, defersActions: true, onCancel: onCancel) {
            SQActionSheetBody(kind: .menu(title), cancelTitle: "Annuler", message: message(), actions: actions())
        })
    }

    func sqActionSheet<Actions: View, Message: View>(_ title: LocalizedStringKey, isPresented: Binding<Bool>,
                                                      onCancel: (@MainActor () -> Void)? = nil,
                                                      @ViewBuilder actions: @escaping () -> Actions,
                                                      @ViewBuilder message: @escaping () -> Message) -> some View {
        sqActionSheet(Text(title), isPresented: isPresented, onCancel: onCancel, actions: actions, message: message)
    }

    /// Remplace `confirmationDialog` : titre, message, actions en capsules pleine largeur
    /// et « Annuler », toujours visible (l'action sheet d'iOS le cache sur iPhone).
    /// `onCancel` part quand la feuille se ferme sans action (« Annuler », glissé).
    func sqConfirmation<Actions: View, Message: View>(_ title: Text, isPresented: Binding<Bool>,
                                                       cancelTitle: LocalizedStringKey = "Annuler",
                                                       onCancel: (@MainActor () -> Void)? = nil,
                                                       @ViewBuilder actions: @escaping () -> Actions,
                                                       @ViewBuilder message: @escaping () -> Message) -> some View {
        modifier(SQActionSheetPresenter(isPresented: isPresented, defersActions: false, onCancel: onCancel) {
            SQActionSheetBody(kind: .confirmation(title), cancelTitle: cancelTitle, message: message(), actions: actions())
        })
    }

    func sqConfirmation<Actions: View, Message: View>(_ title: LocalizedStringKey, isPresented: Binding<Bool>,
                                                       cancelTitle: LocalizedStringKey = "Annuler",
                                                       onCancel: (@MainActor () -> Void)? = nil,
                                                       @ViewBuilder actions: @escaping () -> Actions,
                                                       @ViewBuilder message: @escaping () -> Message) -> some View {
        sqConfirmation(Text(title), isPresented: isPresented, cancelTitle: cancelTitle, onCancel: onCancel,
                       actions: actions, message: message)
    }

    /// Titre déjà localisé (`String(localized:)`), lu tel quel.
    @_disfavoredOverload
    func sqConfirmation<S: StringProtocol, Actions: View, Message: View>(
        _ title: S, isPresented: Binding<Bool>, cancelTitle: LocalizedStringKey = "Annuler",
        onCancel: (@MainActor () -> Void)? = nil,
        @ViewBuilder actions: @escaping () -> Actions, @ViewBuilder message: @escaping () -> Message
    ) -> some View {
        sqConfirmation(Text(String(title)), isPresented: isPresented, cancelTitle: cancelTitle, onCancel: onCancel,
                       actions: actions, message: message)
    }

    func sqConfirmation<Actions: View>(_ title: LocalizedStringKey, isPresented: Binding<Bool>,
                                        cancelTitle: LocalizedStringKey = "Annuler",
                                        onCancel: (@MainActor () -> Void)? = nil,
                                        @ViewBuilder actions: @escaping () -> Actions) -> some View {
        sqConfirmation(Text(title), isPresented: isPresented, cancelTitle: cancelTitle, onCancel: onCancel,
                       actions: actions) { EmptyView() }
    }

    @_disfavoredOverload
    func sqConfirmation<S: StringProtocol, Actions: View>(_ title: S, isPresented: Binding<Bool>,
                                                           cancelTitle: LocalizedStringKey = "Annuler",
                                                           onCancel: (@MainActor () -> Void)? = nil,
                                                           @ViewBuilder actions: @escaping () -> Actions) -> some View {
        sqConfirmation(Text(String(title)), isPresented: isPresented, cancelTitle: cancelTitle, onCancel: onCancel,
                       actions: actions) { EmptyView() }
    }

    /// Variante `presenting:` : la donnée reste affichée pendant que la feuille se ferme,
    /// même quand la liaison la remet à `nil`.
    func sqConfirmation<T, Actions: View, Message: View>(_ title: Text, isPresented: Binding<Bool>,
                                                          presenting data: T?,
                                                          cancelTitle: LocalizedStringKey = "Annuler",
                                                          onCancel: (@MainActor () -> Void)? = nil,
                                                          @ViewBuilder actions: @escaping (T) -> Actions,
                                                          @ViewBuilder message: @escaping (T) -> Message) -> some View {
        modifier(SQActionSheetPresenter(isPresented: isPresented, defersActions: false, onCancel: onCancel) {
            SQHeldData(data: data) { item in
                SQActionSheetBody(kind: .confirmation(title), cancelTitle: cancelTitle, message: message(item),
                                  actions: actions(item))
            }
        })
    }

    func sqConfirmation<T, Actions: View, Message: View>(_ title: LocalizedStringKey, isPresented: Binding<Bool>,
                                                          presenting data: T?,
                                                          cancelTitle: LocalizedStringKey = "Annuler",
                                                          onCancel: (@MainActor () -> Void)? = nil,
                                                          @ViewBuilder actions: @escaping (T) -> Actions,
                                                          @ViewBuilder message: @escaping (T) -> Message) -> some View {
        sqConfirmation(Text(title), isPresented: isPresented, presenting: data, cancelTitle: cancelTitle,
                       onCancel: onCancel, actions: actions, message: message)
    }

    @_disfavoredOverload
    func sqConfirmation<S: StringProtocol, T, Actions: View, Message: View>(
        _ title: S, isPresented: Binding<Bool>, presenting data: T?, cancelTitle: LocalizedStringKey = "Annuler",
        onCancel: (@MainActor () -> Void)? = nil,
        @ViewBuilder actions: @escaping (T) -> Actions, @ViewBuilder message: @escaping (T) -> Message
    ) -> some View {
        sqConfirmation(Text(String(title)), isPresented: isPresented, presenting: data, cancelTitle: cancelTitle,
                       onCancel: onCancel, actions: actions, message: message)
    }
}

/// Garde la donnée présentée à l'ouverture : la liaison la remet à `nil` dès la
/// fermeture, et la feuille ne doit pas se vider pendant qu'elle descend.
private struct SQHeldData<T, Content: View>: View {
    let data: T?
    @ViewBuilder let content: (T) -> Content
    @State private var held: T?

    init(data: T?, @ViewBuilder content: @escaping (T) -> Content) {
        self.data = data
        self.content = content
        _held = State(initialValue: data)
    }

    var body: some View {
        if let item = data ?? held { content(item) }
    }
}

private enum SQActionSheetKind {
    case menu(Text)
    case confirmation(Text)
}

private struct SQActionSheetPresenter<Sheet: View>: ViewModifier {
    @Binding var isPresented: Bool
    let defersActions: Bool
    let onCancel: (@MainActor () -> Void)?
    @ViewBuilder let sheet: () -> Sheet
    @State private var pending: (@MainActor () -> Void)?
    @State private var acted = false

    func body(content: Content) -> some View {
        content.sqPresent(isPresented: $isPresented, onDismiss: {
            let action = pending
            let didAct = acted
            pending = nil
            acted = false
            if let action { action() } else if !didAct { onCancel?() }
        }) {
            sheet()
                .environment(\.sqActionCommit, SQActionCommit { action in
                    acted = true
                    if defersActions { pending = action } else { action() }
                    isPresented = false
                })
        }
    }
}

private struct SQActionSheetBody<Actions: View, Message: View>: View {
    let kind: SQActionSheetKind
    let cancelTitle: LocalizedStringKey
    let message: Message
    let actions: Actions
    @Environment(\.dismiss) private var dismiss
    @State private var height: CGFloat?
    @State private var page: SQActionPage?

    var body: some View {
        ScrollView {
            content
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: SQActionSheetHeightKey.self, value: proxy.size.height)
                })
        }
        .scrollBounceBehaviorBasedOnSizeCompat()
        .onPreferenceChange(SQActionSheetHeightKey.self) { value in
            // Hauteur ajustée au contenu : un menu de deux lignes ne prend pas la moitié de l'écran.
            if value > 0, height != value { height = value }
        }
        .presentationDetents(height.map { [.height($0)] } ?? [.medium])
        .sqSheet(background: SQColor.bg)
        .sqFittedSizingCompat()
    }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case .menu(let title):
            if let page {
                // Sous-menu : retour à gauche, titre, croix ; la feuille garde sa présentation.
                VStack(alignment: .leading, spacing: SQSpace.md) {
                    HStack(spacing: SQSpace.sm) {
                        SQIconButton("chevron.left", label: "Retour", identifier: "actionSheet.back") {
                            withAnimation(SQMotion.fast) { self.page = nil }
                        }
                        page.title
                            .font(SQType.title)
                            .foregroundStyle(SQColor.label)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .sqHeader()
                        SQIconButton("xmark", label: "Fermer", identifier: "actionSheet.close") { dismiss() }
                    }
                    .padding(.horizontal, SQSpace.lg)
                    .padding(.top, SQSpace.lg)
                    VStack(spacing: SQSpace.md) { page.content }
                        .padding(.horizontal, SQSpace.lg)
                        .environment(\.sqActionLayout, .row)
                }
                .padding(.bottom, SQSpace.lg)
            } else {
                VStack(alignment: .leading, spacing: SQSpace.md) {
                    SQSheetHeader(title, closeIdentifier: "actionSheet.close") { EmptyView() }
                    message
                        .font(SQType.callout)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, SQSpace.lg)
                    VStack(spacing: SQSpace.md) { actions }
                        .padding(.horizontal, SQSpace.lg)
                        .environment(\.sqActionLayout, .row)
                        .environment(\.sqActionPush) { next in
                            withAnimation(SQMotion.fast) { page = next }
                        }
                }
                .padding(.bottom, SQSpace.lg)
            }
        case .confirmation(let title):
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    title
                        .font(SQType.title)
                        .foregroundStyle(SQColor.label)
                        .fixedSize(horizontal: false, vertical: true)
                        .sqHeader()
                    message
                        .font(SQType.callout)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: SQSpace.sm) {
                    actions
                    Button { dismiss() } label: {
                        Text(cancelTitle)
                            .font(SQType.callout(.semibold))
                            .foregroundStyle(SQColor.label)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(SQColor.chip, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("confirmation.cancel")
                }
                .environment(\.sqActionLayout, .button)
            }
            .padding(.horizontal, SQSpace.lg)
            // Sous la poignée de la feuille, comme le titre d'un en-tête Halo.
            .padding(.top, SQSpace.xl + SQSpace.sm)
            .padding(.bottom, SQSpace.lg)
        }
    }
}

private struct SQActionSheetHeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private extension View {
    /// Hauteur utile d'une liste (contenu et marges, la zone du bas comprise), pour ajuster
    /// une feuille à ses options. iOS 18 et plus ; avant, la liste ne dit rien.
    @ViewBuilder
    func sqListContentHeight(_ height: Binding<CGFloat?>) -> some View {
        if #available(iOS 18.0, *) {
            onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
            } action: { _, value in
                if value > 0, height.wrappedValue != value { height.wrappedValue = value }
            }
        } else {
            self
        }
    }

    @ViewBuilder
    func scrollBounceBehaviorBasedOnSizeCompat() -> some View {
        if #available(iOS 16.4, *) { scrollBounceBehavior(.basedOnSize) } else { self }
    }
}

extension View {
    /// iPad : la largeur d'une feuille de formulaire, la hauteur du contenu (`.fitted` seul
    /// la rétrécissait à la ligne la plus courte, « Tout marquer comme lu » touchait le bord).
    @ViewBuilder
    func sqFittedSizingCompat() -> some View {
        if #available(iOS 18.0, *) { presentationSizing(.form.fitted(horizontal: false, vertical: true)) } else { self }
    }
}
