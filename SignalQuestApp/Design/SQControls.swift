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

    var body: some View {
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

    var body: some View {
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

    var body: some View {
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
        .signalQuestBackground()
        .sqSheetBar(title, closeIdentifier: "\(identifier).close")
        .presentationDetents([.medium, .large])
        .onChangeCompat(of: selection) { _, _ in dismiss() }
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
            .sheet(isPresented: $showsChoices) {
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
