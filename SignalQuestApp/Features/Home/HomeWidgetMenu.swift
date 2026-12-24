import SwiftUI

/// La taille et les réglages partagent le même sélecteur. Les trois silhouettes
/// représentent les formats disponibles, pas la largeur effective du téléphone.
struct HomeSizePicker: View {
    let selected: HomeModuleSize
    let choose: (HomeModuleSize) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Namespace private var highlight

    var body: some View {
        let vertical = typeSize.isAccessibilitySize
        let stack = vertical ? AnyLayout(VStackLayout(spacing: SQSpace.xs))
                             : AnyLayout(HStackLayout(spacing: SQSpace.xs))
        stack {
            ForEach(HomeModuleSize.allCases, id: \.self) { size in
                Button { choose(size) } label: {
                    let content = vertical ? AnyLayout(HStackLayout(spacing: SQSpace.sm))
                                           : AnyLayout(VStackLayout(spacing: SQSpace.xs))
                    content {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(selected == size ? SQColor.accentSoft : .clear)
                            .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(lineWidth: 2) }
                            .frame(width: size == .small ? 20 : 37, height: size == .large ? 28 : 20)
                            .frame(width: 40, height: 30)
                            .accessibilityHidden(true)
                        Text(verbatim: size.title)
                            .font(SQType.caption(selected == size ? .bold : .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: vertical ? 48 : 68)
                    .foregroundStyle(selected == size ? SQColor.accentInk : SQColor.label)
                    .background {
                        if selected == size {
                            RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
                                .fill(SQColor.accentSoft)
                                .matchedGeometryEffect(id: "size", in: highlight)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityAddTraits(selected == size ? .isSelected : [])
                .accessibilityIdentifier("home.context.size.\(size.rawValue)")
            }
        }
        .sqAnimation(SQMotion.snappy, value: selected)
    }
}

/// Présenté au-dessus de l’accueil ou du brouillon. L’aperçu utilise les données
/// déjà chargées et ne reçoit ni les gestes de la page, ni le focus VoiceOver.
struct HomeWidgetMenu<Preview: View>: View {
    let entry: HomeModuleEntry
    let editing: Bool
    let cancel: () -> Void
    let resize: (HomeModuleSize) -> Void
    let settings: () -> Void
    let organize: () -> Void
    let remove: () -> Void
    @ViewBuilder let preview: () -> Preview
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var focused: Bool
    @State private var lifted = false

    var body: some View {
        ZStack {
            SQColor.bg.opacity(0.72)
                .overlay(Color.black.opacity(0.13))
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: cancel)
                .accessibilityHidden(true)
            ViewThatFits(in: .vertical) {
                if !typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: SQSpace.md) {
                        preview()
                            .padding(entry.module.editPadding(entry.size))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .frame(maxWidth: entry.size == .small ? 186 : 372)
                            .background(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.xl))
                            .sqHaloShadowCard()
                        actions
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                actions.fixedSize(horizontal: false, vertical: true)
                ScrollView { actions }
            }
            .padding(SQSpace.lg)
            .frame(maxWidth: 410)
            .scaleEffect(lifted || reduceMotion ? 1 : 0.94)
            .opacity(lifted ? 1 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { cancel() }
        .onAppear {
            withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { lifted = true }
            focused = true
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: entry.module.title)
                    .font(SQType.subhead(.semibold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .accessibilityFocused($focused)
                    .sqHeader()
                Spacer()
                Button(action: cancel) {
                    Image(systemName: "xmark")
                        .font(SQType.caption(.bold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("home.context.close")
                .accessibilityLabel("Fermer")
                .keyboardShortcut(.cancelAction)
            }
            .padding(.leading, SQSpace.lg)
            HomeSizePicker(selected: entry.size, choose: resize)
                .padding(.horizontal, SQSpace.sm)
                .padding(.bottom, SQSpace.sm)
            row("Modifier le module", icon: "slider.horizontal.3", id: "settings", action: settings)
            row(editing ? "Déplacer" : "Modifier l’accueil", icon: editing ? "arrow.up.arrow.down" : "square.grid.2x2",
                id: editing ? "move" : "edit", action: organize)
            row("Retirer de l’accueil", icon: "minus.circle", id: "remove", action: remove)
        }
        .foregroundStyle(SQColor.label)
        .frame(maxWidth: 324)
        .sqCardBackground(cornerRadius: SQRadius.xxl)
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func row(_ title: LocalizedStringKey, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Divider().overlay(SQColor.separator)
        Button(action: action) {
            HStack(spacing: SQSpace.sm) {
                Text(title).font(SQType.body(.medium)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: SQSpace.sm)
                Image(systemName: icon).font(.system(size: 17)).accessibilityHidden(true)
            }
            .foregroundStyle(id == "remove" ? SQColor.dangerInk : SQColor.label)
            .padding(.horizontal, SQSpace.lg)
            .padding(.vertical, SQSpace.sm)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("home.context.\(id)")
    }
}

private extension HomeModule {
    var detailTitle: LocalizedStringKey {
        switch self {
        case .localMap: "Repères de la carte"
        case .network: "Afficher le bouton Tester"
        case .outages: "Afficher les lieux et les distances"
        case .evolutions: "Afficher le détail des nouveautés"
        case .latestTest: "Afficher le détail du test"
        case .week: "Afficher le classement"
        case .operators: "Afficher les débits chiffrés"
        case .nearbyMeasures: "Afficher le détail des mesures"
        case .followedSites: "Afficher le détail des sites"
        case .community: "Afficher les profils"
        case .liveFriends: "Afficher les distances et les horaires"
        case .shortcuts: "Afficher le nom des outils"
        }
    }
}

struct HomeWidgetSettings<Preview: View>: View {
    @Environment(\.dismiss) private var dismiss
    @State private var working: HomeLayout
    let module: HomeModule
    let commit: (HomeLayout) -> Void
    let preview: (HomeModuleEntry, HomeLayout) -> Preview

    init(initial: HomeLayout, module: HomeModule, commit: @escaping (HomeLayout) -> Void,
         @ViewBuilder preview: @escaping (HomeModuleEntry, HomeLayout) -> Preview) {
        _working = State(initialValue: initial)
        self.module = module
        self.commit = commit
        self.preview = preview
    }

    var body: some View {
        ScrollView {
            if let entry = working.entries.first(where: { $0.module == module }) {
                VStack(spacing: SQSpace.lg) {
                    preview(entry, working)
                        .padding(module.editPadding(entry.size))
                        .background(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.xl))
                        .frame(maxWidth: entry.size == .small ? 186 : 460)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    SQSheetCard {
                        if module == .localMap {
                            ForEach(HomeMapLayer.allCases, id: \.self) { layer in
                                Toggle(isOn: Binding(get: { working.mapLayers.contains(layer) }, set: { enabled in
                                    if enabled { working.mapLayers.insert(layer) }
                                    else { working.mapLayers.remove(layer) }
                                })) {
                                    Text(verbatim: layer.title)
                                }
                                .accessibilityIdentifier("home.editor.layer.\(layer.rawValue)")
                                .padding(.horizontal, SQSpace.lg)
                                .frame(minHeight: 48)
                            }
                        } else {
                            // Le bouton Tester de la carte réseau cède la place à celui de « Dernier test » en grand.
                            let testButtonMoved = module == .network && working.showsInkTest
                            VStack(alignment: .leading, spacing: SQSpace.xs) {
                                Toggle(module.detailTitle, isOn: Binding(
                                    get: { working.showsDetails(module) },
                                    set: { working.setDetails($0, for: module) }
                                ))
                                .disabled(testButtonMoved)
                                .accessibilityIdentifier("home.settings.detail")
                                .frame(minHeight: 48)
                                if testButtonMoved {
                                    Text("Le bouton Tester est dans la carte Dernier test.")
                                        .font(SQType.caption)
                                        .foregroundStyle(SQColor.labelSecondary)
                                }
                            }
                            .padding(SQSpace.lg)
                        }
                    }
                    .font(SQType.callout(.medium))
                    .tint(SQColor.accent)
                    HomeSizePicker(selected: entry.size) { size in
                        Haptics.selection()
                        working.setSize(size, for: module)
                    }
                    .padding(SQSpace.xs)
                    .sqCardBackground()
                }
                .sqAnimation(SQMotion.snappy, value: working)
                .padding(SQSpace.lg)
            }
        }
        .safeAreaInset(edge: .bottom) {
            GradientButton("Terminé") { commit(working); dismiss() }
                .padding(.horizontal, SQSpace.lg)
                .padding(.vertical, SQSpace.sm)
                .accessibilityIdentifier("home.settings.done")
        }
        .sqSheetBar(Text(verbatim: module.title), closeIdentifier: "home.settings.close", background: SQColor.bg)
        .presentationDetents([.large])
        // Fond crème comme l'en-tête : sans lui, la feuille restait blanche.
        .sqSheet(background: SQColor.bg)
    }
}
