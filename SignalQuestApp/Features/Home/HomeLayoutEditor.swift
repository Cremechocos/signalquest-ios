import SwiftUI

/// La liste et l’aperçu lisent le même brouillon. Une fermeture sans « OK » n’écrit rien.
struct HomeLayoutEditor<Preview: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var draft: HomeLayoutDraft
    @State private var showingPresets = false
    @State private var showingCatalog = false
    @State private var showingLayers = false
    @State private var showingPreview = false
    @State private var scrollTarget: HomeModule?

    private let initial: HomeLayout
    private let onSave: (HomeLayout) -> Void
    private let preview: (HomeLayout) -> Preview

    init(initial: HomeLayout, onSave: @escaping (HomeLayout) -> Void,
         @ViewBuilder preview: @escaping (HomeLayout) -> Preview) {
        self.initial = initial
        _draft = State(initialValue: HomeLayoutDraft(initial))
        self.onSave = onSave
        self.preview = preview
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if showingPreview {
                ScrollView {
                    preview(draft.layout)
                        .padding(SQSpace.lg)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("home.editor.preview.content")
            } else {
                moduleBar
                moduleList
                footer
            }
        }
        .sqSheet(background: SQColor.bg)
        .interactiveDismissDisabled(draft.layout != initial)
        .sqPresent(isPresented: $showingPresets) {
            HomeLayoutPresetsSheet(current: draft.layout.matchingPreset) { preset in
                draft.apply { $0 = .preset(preset) }
            }
        }
    }

    private var header: some View {
        let heading: LocalizedStringKey = showingPreview ? "Aperçu" : "Personnaliser"
        return HStack(spacing: SQSpace.sm) {
            if showingPreview {
                SQIconButton("chevron.left", label: "Retour", identifier: "home.editor.preview.back") {
                    showingPreview = false
                }
                .keyboardShortcut(.cancelAction)
            } else if typeSize.isAccessibilitySize {
                SQIconButton("xmark", label: "Annuler", identifier: "home.editor.cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            } else {
                Button("Annuler") { dismiss() }
                    .font(SQType.callout(.semibold))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(minWidth: 44, minHeight: 44)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("home.editor.cancel")
            }
            Text(heading)
                .font(SQType.title)
                .foregroundStyle(SQColor.label)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .sqHeader()
            SQSheetActionButton("OK", identifier: "home.editor.done") {
                onSave(draft.layout)
                dismiss()
            }
            .fixedSize()
            .accessibilityLabel("Enregistrer la disposition")
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.top, SQSpace.lg)
        .padding(.bottom, SQSpace.sm)
    }

    private var moduleBar: some View {
        HStack(spacing: SQSpace.sm) {
            Text("Mes modules")
                .font(SQType.heading)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .sqHeader()
            Text(draft.layout.entries.count, format: .number)
                .font(SQType.callout(.medium))
                .foregroundStyle(SQColor.labelSecondary)
            Spacer(minLength: 0)
            Button {
                showingCatalog = true
            } label: {
                Group {
                    if typeSize.isAccessibilitySize { Image(systemName: "plus") }
                    else { Label("Ajouter", systemImage: "plus") }
                }
                    .font(SQType.callout(.bold))
                    .foregroundStyle(SQColor.accentInk)
                    .padding(.horizontal, SQSpace.md)
                    .frame(minWidth: 44, minHeight: 44)
                    .sqGlassSurface(SQColor.accentSoft, in: Capsule(), interactive: true)
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityLabel("Ajouter un module")
            .accessibilityIdentifier("home.editor.catalog")
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.xs)
    }

    private var moduleList: some View {
        let hint: LocalizedStringKey = draft.layout.entries.isEmpty
            ? "Touche « Ajouter » pour créer ton accueil."
            : "Glisse les poignées ou utilise les flèches pour changer l’ordre."
        return ScrollViewReader { reader in
            List {
                Text(hint)
                    .font(SQType.subhead)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                ForEach(draft.layout.entries) { entry in
                    activeRow(entry)
                        .id(entry.module)
                        .listRowInsets(EdgeInsets(top: SQSpace.md, leading: SQSpace.lg,
                                                  bottom: SQSpace.md, trailing: SQSpace.sm))
                        .listRowBackground(
                            RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous)
                                .fill(SQColor.surface)
                                .padding(.vertical, SQSpace.xs)
                        )
                        .listRowSeparator(.hidden)
                }
                .onMove { source, destination in
                    draft.apply { $0.move(fromOffsets: source, toOffset: destination) }
                }
                .deleteDisabled(true)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.active))
            .padding(.horizontal, SQSpace.md)
            .sqAnimation(SQMotion.standard, value: draft.layout)
            .sqPresent(isPresented: $showingCatalog, onDismiss: {
                if let target = scrollTarget {
                    reader.scrollTo(target, anchor: .center)
                    scrollTarget = nil
                }
            }) {
                HomeModuleCatalog(layout: draft.layout) { module in
                    draft.apply { $0.add(module) }
                    scrollTarget = module
                    showingCatalog = false
                }
            }
        }
    }

    private func activeRow(_ entry: HomeModuleEntry) -> some View {
        let module = entry.module
        let index = draft.layout.entries.firstIndex(of: entry) ?? 0
        let rowLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
            : AnyLayout(HStackLayout(spacing: SQSpace.sm))
        return VStack(alignment: .leading, spacing: SQSpace.xs) {
            rowLayout {
                if !typeSize.isAccessibilitySize { HomeModuleIcon(module: module) }
                Text(verbatim: module.title)
                    .font(SQType.callout(.bold))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityValue(Text("Position \(index + 1) sur \(draft.layout.entries.count)"))
                HStack(spacing: SQSpace.xs) {
                    if module == .localMap {
                        Button {
                            showingLayers.toggle()
                        } label: {
                            Image(systemName: "square.3.layers.3d")
                                .foregroundStyle(SQColor.accentInk)
                                .frame(width: 44, height: 44)
                                .sqGlassSurface(SQColor.accentSoft, in: Circle(), interactive: true)
                        }
                        .accessibilityLabel("Repères de la carte")
                        .accessibilityValue(showingLayers ? Text("Déplié") : Text("Replié"))
                        .accessibilityIdentifier("home.editor.layers")
                    }
                    Button {
                        draft.apply { $0.remove(module) }
                    } label: {
                        Image(systemName: "minus.circle")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(SQColor.dangerInk)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Retirer \(module.title)")
                    .accessibilityIdentifier("home.editor.remove.\(module.id)")
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: SQSpace.sm) {
                    sizes(entry)
                    moveButtons(module, at: index)
                }
                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    sizes(entry)
                    moveButtons(module, at: index)
                }
            }
            if module == .localMap, showingLayers { layerControls }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Monter") { move(module, by: -1) }
        .accessibilityAction(named: "Descendre") { move(module, by: 1) }
        .accessibilityAction(named: "Retirer") { draft.apply { $0.remove(module) } }
    }

    private var layerControls: some View {
        VStack(spacing: SQSpace.xs) {
            Divider()
            ForEach(HomeMapLayer.allCases, id: \.self) { layer in
                Toggle(isOn: Binding(
                    get: { draft.layout.mapLayers.contains(layer) },
                    set: { enabled in
                        draft.apply {
                            if enabled { $0.mapLayers.insert(layer) }
                            else { $0.mapLayers.remove(layer) }
                        }
                    }
                )) {
                    Text(verbatim: layer.title)
                        .font(SQType.callout(.medium))
                        .foregroundStyle(SQColor.label)
                }
                .frame(minHeight: 44)
                .tint(SQColor.accent)
                .accessibilityIdentifier("home.editor.layer.\(layer.rawValue)")
            }
        }
    }

    private func sizes(_ entry: HomeModuleEntry) -> some View {
        let vertical = typeSize.isAccessibilitySize
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            ForEach(entry.module.supportedSizes, id: \.self) { size in
                let selected = entry.size == size
                Button {
                    draft.apply { $0.setSize(size, for: entry.module) }
                } label: {
                    Text(verbatim: size.title)
                        .font(SQType.chip)
                        .foregroundStyle(selected ? SQColor.label : SQColor.labelSecondary)
                        .fixedSize(horizontal: !vertical, vertical: true)
                        .padding(.horizontal, SQSpace.xs)
                        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                        .background {
                            if selected {
                                Capsule().fill(SQColor.segThumb).padding(SQSpace.xs)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("\(entry.module.title) · \(size.title)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("home.editor.size.\(entry.module.id).\(size.rawValue)")
            }
        }
        .sqGlassFill(SQColor.segTrack, in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous),
                     interactive: false)
    }

    private func move(_ module: HomeModule, by direction: Int) {
        draft.apply { $0.move(module, by: direction) }
    }

    private func moveButtons(_ module: HomeModule, at index: Int) -> some View {
        HStack(spacing: SQSpace.xs) {
            SQIconButton("arrow.up", label: "Monter", identifier: "home.editor.up.\(module.id)") {
                move(module, by: -1)
            }
            .disabled(index == 0)
            SQIconButton("arrow.down", label: "Descendre", identifier: "home.editor.down.\(module.id)") {
                move(module, by: 1)
            }
            .disabled(index == draft.layout.entries.count - 1)
        }
    }

    private var footer: some View {
        HStack(spacing: SQSpace.sm) {
            SQIconButton("arrow.uturn.backward", label: "Annuler la dernière modification",
                         identifier: "home.editor.undo") {
                draft.undo()
            }
            .disabled(!draft.canUndo)
            .keyboardShortcut("z", modifiers: .command)
            SQIconButton("rectangle.3.group", label: "Préréglages", identifier: "home.editor.presets") {
                showingPresets = true
            }
            Spacer(minLength: 0)
            if typeSize >= .xLarge {
                SQIconButton("arrow.counterclockwise", label: "Par défaut", identifier: "home.editor.reset") {
                    draft.apply { $0 = .default }
                }
                SQIconButton("eye", label: "Aperçu", identifier: "home.editor.preview") {
                    showingPreview = true
                }
            } else {
                SQSheetActionButton("Par défaut", prominent: false, identifier: "home.editor.reset") {
                    draft.apply { $0 = .default }
                }
                SQSheetActionButton("Aperçu", identifier: "home.editor.preview") { showingPreview = true }
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.sm)
    }
}

private struct HomeModuleIcon: View {
    let module: HomeModule

    private var colors: (ink: Color, fill: Color) {
        switch module {
        case .outages, .followedSites: return (OutageTint.degradedInk, SQColor.warningSoft)
        case .evolutions, .week: return (SQColor.accentInk, SQColor.accentSoft)
        case .nearbyMeasures, .latestTest: return (OutageTint.resolvedInk, SQColor.successSoft)
        default: return (SQColor.ink2, SQColor.chip)
        }
    }

    var body: some View {
        Image(systemName: module.systemImage)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(colors.ink)
            .frame(width: 36, height: 36)
            .sqSurface(colors.fill, in: RoundedRectangle(cornerRadius: SQRadius.iconTile, style: .continuous))
            .accessibilityHidden(true)
    }
}

private struct HomeModuleCatalog: View {
    let layout: HomeLayout
    let choose: (HomeModule) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                group("Disponibles", modules: layout.available, adding: true)
                group("Sur ton accueil", modules: layout.entries.map(\.module), adding: false)
            }
            .padding(SQSpace.lg)
        }
        .sqSheetBar("Ajouter un module", closeIdentifier: "home.editor.catalog.close")
        .sqSheet(background: SQColor.bg)
    }

    @ViewBuilder
    private func group(_ title: LocalizedStringKey, modules: [HomeModule], adding: Bool) -> some View {
        if !modules.isEmpty {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                Text(title).font(SQType.title).foregroundStyle(SQColor.label).sqHeader()
                SQSheetCard {
                    ForEach(modules) { module in
                        if module != modules.first { Divider().padding(.horizontal, SQSpace.md) }
                        Button {
                            Haptics.selection()
                            choose(module)
                        } label: {
                            HStack(spacing: SQSpace.md) {
                                HomeModuleIcon(module: module)
                                VStack(alignment: .leading, spacing: SQSpace.xs) {
                                    Text(verbatim: module.title)
                                        .font(SQType.callout(.bold))
                                        .foregroundStyle(SQColor.label)
                                    Text(verbatim: module.summary)
                                        .font(SQType.caption)
                                        .foregroundStyle(SQColor.labelSecondary)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: adding ? "plus" : "chevron.right")
                                    .foregroundStyle(adding ? SQColor.accentInk : SQColor.ink2)
                                    .frame(width: 32, height: 32)
                                    .sqSurface(adding ? SQColor.accentSoft : SQColor.chip, in: Circle())
                                    .accessibilityHidden(true)
                            }
                            .padding(SQSpace.md)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(adding ? Text("Ajouter \(module.title)") : Text(verbatim: module.title))
                        .accessibilityHint(Text(verbatim: module.summary))
                        .accessibilityIdentifier("home.editor.\(adding ? "add" : "find").\(module.id)")
                    }
                }
            }
        }
    }
}

private extension HomeModule {
    var summary: String {
        switch self {
        case .localMap: return String(localized: "Les événements du quartier sur la carte.")
        case .outages: return String(localized: "Les signalements ouverts à moins de 5 km.")
        case .evolutions: return String(localized: "Les dernières évolutions du réseau local.")
        case .network: return String(localized: "Ta connexion et le bouton de test.")
        case .latestTest: return String(localized: "Débits et latence de ton dernier test.")
        case .week: return String(localized: "Tes points et ton classement entre amis.")
        case .operators: return String(localized: "Les débits médians dans un rayon de 1 km.")
        case .nearbyMeasures: return String(localized: "Les derniers tests partagés près de toi.")
        case .followedSites: return String(localized: "Retrouve les sites que tu as mis de côté.")
        case .community: return String(localized: "Les publications et tendances de la communauté.")
        case .liveFriends: return String(localized: "Les amis qui partagent leur activité.")
        case .shortcuts: return String(localized: "Accède aux outils que tu utilises souvent.")
        }
    }
}

/// Les préréglages, comme ceux du tableau de bord Android : ils remplacent l'ordre et les
/// tailles, puis tout reste ajustable.
private struct HomeLayoutPresetsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let current: HomeLayout.Preset?
    let onPick: (HomeLayout.Preset) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                ForEach(HomeLayout.Preset.allCases) { preset in
                    let selected = preset == current
                    Button {
                        Haptics.selection()
                        onPick(preset)
                        dismiss()
                    } label: {
                        HStack(alignment: .top, spacing: SQSpace.md) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: preset.title)
                                    .font(SQType.heading)
                                    .foregroundStyle(SQColor.label)
                                Text(verbatim: preset.summary)
                                    .font(SQType.caption)
                                    .foregroundStyle(SQColor.ink2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(SQColor.accentInk)
                            }
                        }
                        .padding(SQSpace.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(selected ? SQColor.accentSoft : SQColor.surfaceMuted,
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(SQColor.brandRed, lineWidth: 1.5)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("home.presets.\(preset.rawValue)")
                }
                Text("Un préréglage remplace les modules, leur ordre, leur taille et les repères de la carte. Tu peux ensuite tout ajuster.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(SQSpace.lg)
        }
        // En-tête fixe : titre compact et croix (le sur-titre « Modifier l’accueil » disparaît).
        .sqSheetBar("Préréglages", closeIdentifier: "home.presets.close", background: SQColor.surface)
        .presentationDetents([.medium, .large])
        .sqSheet()
    }
}
