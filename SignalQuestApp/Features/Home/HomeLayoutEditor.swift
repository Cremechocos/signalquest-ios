import SwiftUI

/// La grille reste dans l’onglet Accueil. La sélection seule porte des poignées.
/// La disposition du compte ne change que sur OK.
struct HomeLayoutEditor<ModuleContent: View, Preview: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft: HomeLayoutDraft
    @State private var selection: HomeModule?
    @State private var showingPreview = false
    @State private var showingCatalog = false
    @State private var showingPresets = false
    @State private var showingLayers = false
    @State private var scrollTarget: HomeModule?
    @State private var dragTarget: HomeModule?
    @State private var moving: HomeModule?
    @State private var frames: [HomeModule: CGRect] = [:]
    @Namespace private var indicator

    private let focus: HomeModule?
    private let onCancel: () -> Void
    private let onSave: (HomeLayout) -> Void
    private let content: (HomeModuleEntry, HomeLayout) -> ModuleContent
    private let preview: (HomeLayout) -> Preview

    init(initial: HomeLayout, focus: HomeModule?, onCancel: @escaping () -> Void,
         onSave: @escaping (HomeLayout) -> Void,
         @ViewBuilder content: @escaping (HomeModuleEntry, HomeLayout) -> ModuleContent,
         @ViewBuilder preview: @escaping (HomeLayout) -> Preview) {
        self.focus = focus
        _draft = State(initialValue: HomeLayoutDraft(initial))
        _selection = State(initialValue: focus ?? initial.entries.first?.module)
        self.onCancel = onCancel
        self.onSave = onSave
        self.content = content
        self.preview = preview
    }

    private var displayEntries: [HomeModuleEntry] {
        draft.layout.displayRows(pairingSmall: typeSize < .xxLarge).flatMap { $0 }
    }

    private var selectedEntry: HomeModuleEntry? { draft.layout.entries.first { $0.module == selection } }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if showingPreview {
                ScrollView {
                    preview(draft.layout)
                        .padding(SQSpace.lg)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("home.editor.preview.content")
                .transition(.opacity)
            } else {
                canvas
                if let entry = selectedEntry {
                    inspector(entry)
                        .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .background(SQColor.bg.ignoresSafeArea())
        .sqAnimation(SQMotion.fast, value: showingPreview)
        .sqPresent(isPresented: $showingPresets) {
            HomeLayoutPresetsSheet(current: draft.layout.matchingPreset) { preset in
                change { $0 = .preset(preset) }
                selectFirst()
            }
        }
        .sqPresent(isPresented: $showingLayers) { layerSheet }
        .sqPresent(isPresented: $showingCatalog, onDismiss: {
            if let selection { scrollTarget = selection }
        }) {
            HomeModuleCatalog(layout: draft.layout) { module in
                change { $0.add(module) }
                selection = module
                showingCatalog = false
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: SQSpace.sm) {
            if showingPreview {
                SQIconButton("chevron.left", label: "Retour", identifier: "home.editor.preview.back") {
                    showingPreview = false
                    scrollTarget = selection
                }.keyboardShortcut(.cancelAction)
                Text("Aperçu").font(SQType.title).sqHeader()
                Spacer()
            } else {
                SQIconButton("xmark", label: "Annuler", identifier: "home.editor.cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                SQIconButton("plus", label: "Ajouter un module", identifier: "home.editor.catalog") {
                    showingCatalog = true
                }
                Spacer(minLength: 0)
                SQIconButton("arrow.uturn.backward", label: "Annuler la dernière modification",
                             identifier: "home.editor.undo") { undo() }
                    .disabled(!draft.canUndo)
                    .opacity(draft.canUndo ? 1 : 0.45)
                    .keyboardShortcut("z", modifiers: .command)
                SQIconButton("eye", label: "Aperçu", identifier: "home.editor.preview") {
                    showingPreview = true
                }
                Menu {
                    Toggle(isOn: Binding(get: { draft.layout.hideEmpty }, set: { value in
                        change { $0.hideEmpty = value }
                    })) {
                        Label("Masquer les modules vides", systemImage: "eye.slash")
                    }.accessibilityIdentifier("home.editor.hideEmpty")
                    Toggle(isOn: Binding(get: { draft.layout.pairSummaries }, set: { value in
                        change { $0.pairSummaries = value }
                    })) {
                        Label("Rapprocher les bilans séparés", systemImage: "rectangle.split.2x1")
                    }.accessibilityIdentifier("home.editor.pair")
                    Button { showingPresets = true } label: {
                        Label("Préréglages", systemImage: "rectangle.3.group")
                    }.accessibilityIdentifier("home.editor.presets")
                    Button {
                        change { $0 = .default }
                        selectFirst()
                    } label: {
                        Label("Par défaut", systemImage: "arrow.counterclockwise")
                    }.accessibilityIdentifier("home.editor.reset")
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 19, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .sqGlassSurface(SQColor.chip, in: Circle(), interactive: true)
                }
                .accessibilityLabel("Options de l’accueil")
                .accessibilityIdentifier("home.editor.options")
            }
            SQSheetActionButton("OK", identifier: "home.editor.done") { onSave(draft.layout) }
                .accessibilityLabel("Enregistrer la disposition")
                .keyboardShortcut(.defaultAction)
        }
        .foregroundStyle(SQColor.label)
        .padding(.horizontal, SQSpace.md)
        .padding(.vertical, SQSpace.sm)
        .sqReadableWidth(980)
    }

    private var canvas: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: SQSpace.lg) {
                    if draft.layout.entries.isEmpty {
                        Button { showingCatalog = true } label: {
                            Label("Ajouter un module", systemImage: "plus.circle.fill")
                                .font(SQType.heading)
                                .foregroundStyle(SQColor.accentInk)
                                .frame(maxWidth: .infinity, minHeight: 140)
                                .sqCardBackground()
                        }
                    } else {
                        Text("Touche un module, puis déplace-le ou tire sur son coin.")
                            .font(SQType.subhead).foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, SQSpace.xs)
                        board
                    }
                }
                .padding(.horizontal, SQSpace.lg)
                .padding(.top, SQSpace.sm)
                .padding(.bottom, SQSpace.xxxl)
                .sqReadableWidth(980)
            }
            .accessibilityIdentifier("home.editor.canvas")
            .onAppear {
                if let module = scrollTarget ?? selection ?? focus {
                    reader.scrollTo(module, anchor: .center)
                }
                scrollTarget = nil
            }
            .onChangeCompat(of: scrollTarget) { _, target in
                guard let target else { return }
                withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
                    reader.scrollTo(target, anchor: .center)
                }
                scrollTarget = nil
            }
        }
    }

    private var board: some View {
        let wide = horizontalSize == .regular && typeSize < .xxLarge
        return HomeTileLayout(entries: displayEntries, wide: wide, pair: typeSize < .xxLarge) {
            ForEach(displayEntries) { entry in
                let module = entry.module
                HomeEditableTile(
                    entry: entry, selected: selection == module, moving: moving == module,
                    before: insertionEdge(module), select: { pick(module) },
                    remove: { remove(module) },
                    moveBy: { move(module, by: $0) },
                    resize: { resize(module, to: $0) },
                    track: { delta in track(module, translation: delta) },
                    drop: { commit in drop(module, commit: commit) }
                ) {
                    content(entry, draft.layout)
                }
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: HomeTileFrames.self,
                                               value: [module: proxy.frame(in: .named("home.board"))])
                    }
                }
                .zIndex(moving == module ? 2 : selection == module ? 1 : 0)
                .transition(reduceMotion ? .identity : .scale(scale: 0.96).combined(with: .opacity))
                .id(module)
            }
        }
        .coordinateSpace(name: "home.board")
        .onPreferenceChange(HomeTileFrames.self) { frames = $0 }
    }

    private func inspector(_ entry: HomeModuleEntry) -> some View {
        let index = displayEntries.firstIndex(of: entry) ?? 0
        let module = entry.module
        return VStack(spacing: SQSpace.xs) {
            HStack(spacing: SQSpace.sm) {
                Image(systemName: module.systemImage).foregroundStyle(SQColor.accentInk).accessibilityHidden(true)
                Text(verbatim: module.title).font(SQType.heading)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityValue(Text("Position \(index + 1) sur \(draft.layout.entries.count)"))
                Spacer(minLength: 0)
                if module == .localMap {
                    SQIconButton("square.3.layers.3d", label: "Repères de la carte", identifier: "home.editor.layers") {
                        showingLayers = true
                    }
                }
                SQIconButton("arrow.up", label: "Monter", identifier: "home.editor.up.\(module.id)") {
                    move(module, by: -1)
                }.disabled(index == 0).opacity(index == 0 ? 0.4 : 1)
                SQIconButton("arrow.down", label: "Descendre", identifier: "home.editor.down.\(module.id)") {
                    move(module, by: 1)
                }.disabled(index == draft.layout.entries.count - 1).opacity(index == draft.layout.entries.count - 1 ? 0.4 : 1)
            }
            HStack(spacing: 0) {
                ForEach(module.supportedSizes, id: \.self) { size in
                    let selected = entry.size == size
                    Button { resize(module, to: size) } label: {
                        Text(verbatim: size.title)
                            .font(SQType.callout(selected ? .bold : .medium))
                            .foregroundStyle(selected ? SQColor.label : SQColor.labelSecondary)
                            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                            .background {
                                if selected {
                                    Capsule().fill(SQColor.segThumb).padding(SQSpace.xs)
                                        .matchedGeometryEffect(id: "size", in: indicator)
                                }
                            }.contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("home.editor.size.\(module.id).\(size.rawValue)")
                }
            }
            .background(SQColor.segTrack, in: Capsule())
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, SQSpace.lg)
        .padding(.top, SQSpace.sm)
        .padding(.bottom, SQSpace.xs)
        .sqReadableWidth(690)
        .frame(maxWidth: .infinity)
        .background(SQColor.surface)
        .overlay(alignment: .top) { Divider() }
    }

    private var layerSheet: some View {
        VStack(spacing: SQSpace.sm) {
            ForEach(HomeMapLayer.allCases, id: \.self) { layer in
                Toggle(isOn: Binding(
                    get: { draft.layout.mapLayers.contains(layer) },
                    set: { enabled in
                        change {
                            if enabled { $0.mapLayers.insert(layer) }
                            else { $0.mapLayers.remove(layer) }
                        }
                    }
                )) { Text(verbatim: layer.title).font(SQType.body(.medium)) }
                .tint(SQColor.accent).frame(minHeight: 44)
                .accessibilityIdentifier("home.editor.layer.\(layer.rawValue)")
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .sqSheetBar("Repères de la carte", closeIdentifier: "home.editor.layers.close")
        .presentationDetents([.medium, .large])
        .sqSheet()
    }

    private func change(_ update: (inout HomeLayout) -> Void) {
        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { draft.apply(update) }
        Haptics.selection()
    }

    private func undo() {
        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { draft.undo() }
        if selectedEntry == nil { selectFirst() }
        Haptics.light()
    }

    private func pick(_ module: HomeModule) {
        if selection != module { Haptics.selection() }
        withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { selection = module }
    }

    private func selectFirst() {
        selection = draft.layout.entries.first?.module
        scrollTarget = selection
    }

    private func remove(_ module: HomeModule) {
        guard let index = displayEntries.firstIndex(where: { $0.module == module }) else { return }
        change { $0.remove(module) }
        selection = draft.layout.entries.isEmpty ? nil : displayEntries[min(index, draft.layout.entries.count - 1)].module
    }

    private func resize(_ module: HomeModule, to size: HomeModuleSize) {
        guard draft.layout.entries.first(where: { $0.module == module })?.size != size else { return }
        change { $0.setSize(size, for: module) }
        scrollTarget = module
    }

    private func move(_ module: HomeModule, by offset: Int) {
        guard offset != 0 else { return }
        change { $0.moveDisplayed(module, by: offset, pairingSmall: typeSize < .xxLarge) }
        selection = module
        scrollTarget = module
    }

    private func insertionEdge(_ module: HomeModule) -> Edge? {
        guard let moving, dragTarget == module, module != moving,
              let from = displayEntries.firstIndex(where: { $0.module == moving }),
              let to = displayEntries.firstIndex(where: { $0.module == module }) else { return nil }
        return from < to ? .bottom : .top
    }

    private func track(_ module: HomeModule, translation: CGSize) {
        guard let origin = frames[module] else { return }
        if moving != module { moving = module; Haptics.light() }
        let point = CGPoint(x: origin.midX + translation.width, y: origin.minY + 8 + translation.height)
        let closest = HomeTileTarget.closest(to: point, frames: frames)
        if dragTarget != closest {
            dragTarget = closest
            if closest != module { Haptics.selection() }
        }
    }

    private func drop(_ module: HomeModule, commit: Bool) {
        defer { moving = nil; dragTarget = nil }
        guard commit, let dragTarget,
              let from = displayEntries.firstIndex(where: { $0.module == module }),
              let to = displayEntries.firstIndex(where: { $0.module == dragTarget }) else { return }
        move(module, by: to - from)
    }
}


/// Même identité de vue lors d’un déplacement entre deux lignes. Une carte MapKit
/// n’a pas à être démontée pendant que le doigt déplace la sélection.
private struct HomeTileLayout: Layout {
    let entries: [HomeModuleEntry]
    let wide: Bool
    let pair: Bool
    private let gap = SQSpace.xl

    private func cells(_ width: CGFloat, _ views: Subviews) -> [CGRect] {
        let columns = wide ? 4 : pair ? 2 : 1
        let unit = max(1, (width + gap) / CGFloat(columns))
        var col = 0, y: CGFloat = 0, height: CGFloat = 0
        var rects: [CGRect] = []
        for (index, view) in views.enumerated() where index < entries.count {
            let entry = entries[index]
            let neighbor = index + 1 < entries.count && entries[index + 1].size == .small
            let half = pair && entry.size == .small && (col % 2 == 1 || neighbor)
            let span = entry.size == .large ? columns : half ? 1 : min(2, columns)
            if col + span > columns {
                y += height + gap
                height = 0
                col = 0
            }
            let w = max(1, unit * CGFloat(span) - gap)
            let h = view.sizeThatFits(.init(width: w, height: nil)).height
            rects.append(CGRect(x: unit * CGFloat(col), y: y, width: w, height: h))
            col += span
            height = max(height, h)
        }
        return rects
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        return CGSize(width: width, height: cells(width, subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, cell) in zip(subviews, cells(bounds.width, subviews)) {
            view.place(at: .init(x: bounds.minX + cell.minX, y: bounds.minY + cell.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(cell.size))
        }
    }
}

private struct HomeTileFrames: PreferenceKey {
    static let defaultValue: [HomeModule: CGRect] = [:]
    static func reduce(value: inout [HomeModule: CGRect], nextValue: () -> [HomeModule: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

enum HomeTileTarget {
    static func closest(to point: CGPoint, frames: [HomeModule: CGRect]) -> HomeModule? {
        // La distance au bord reste pertinente entre deux tuiles de hauteurs différentes.
        func distance(_ box: CGRect) -> CGFloat {
            let dx = max(0, abs(point.x - box.midX) - box.width / 2)
            let dy = max(0, abs(point.y - box.midY) - box.height / 2)
            return dx * dx + dy * dy
        }
        return frames.min { distance($0.value) < distance($1.value) }?.key
    }

    static func resized(_ size: HomeModuleSize, by delta: CGSize) -> HomeModuleSize {
        let extent = abs(delta.width) > abs(delta.height) ? delta.width : delta.height
        guard abs(extent) >= 32 else { return size }
        let steps = abs(extent) >= 104 ? 2 : 1
        let sizes = HomeModuleSize.allCases
        let start = sizes.firstIndex(of: size) ?? 0
        return sizes[min(sizes.count - 1, max(0, start + (extent > 0 ? steps : -steps)))]
    }
}

private struct HomeEditableTile<Content: View>: View {
    let entry: HomeModuleEntry
    let selected: Bool
    let moving: Bool
    let before: Edge?
    let select: () -> Void
    let remove: () -> Void
    let moveBy: (Int) -> Void
    let resize: (HomeModuleSize) -> Void
    let track: (CGSize) -> Void
    let drop: (Bool) -> Void
    @ViewBuilder let content: () -> Content

    @State private var offset: CGSize = .zero
    @State private var resizeTarget: HomeModuleSize?
    @State private var stretch: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var module: HomeModule { entry.module }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous) }

    var body: some View {
        content()
            .frame(maxWidth: .infinity, minHeight: entry.size == .small ? 116 : 72, alignment: .center)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .overlay {
                Button(action: select) { Color.clear.contentShape(shape) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: module.title))
                    .accessibilityValue(Text(verbatim: entry.size.title))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityAction(named: "Monter") { moveBy(-1) }
                    .accessibilityAction(named: "Descendre") { moveBy(1) }
                    .accessibilityAction(named: "Retirer") { remove() }
                    .accessibilityIdentifier("home.editor.select.\(module.id)")
            }
            .overlay {
                if selected { shape.strokeBorder(SQColor.accent, lineWidth: 2).allowsHitTesting(false) }
            }
            .overlay(alignment: .topLeading) {
                if selected {
                    Button(action: remove) {
                        Image(systemName: "minus")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(SQColor.onInk)
                            .frame(width: 26, height: 26)
                            .background(SQColor.label, in: Circle())
                            .overlay { Circle().strokeBorder(SQColor.bg, lineWidth: 2) }
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Retirer \(module.title)")
                    .accessibilityIdentifier("home.editor.remove.\(module.id)")
                    .offset(x: -12, y: -12)
                }
            }
            .overlay(alignment: .top) {
                if selected {
                    Capsule().fill(SQColor.accent)
                        .frame(width: 52, height: 22)
                        .overlay { Capsule().fill(SQColor.onAccent).frame(width: 26, height: 3) }
                        .frame(width: 72, height: 44)
                        .overlay {
                            HomePanHandle(scrolls: true, identifier: "home.editor.drag.\(module.id)",
                                          title: String(localized: "Déplacer"), update: { delta in
                                offset = delta
                                track(delta)
                            }, ended: { delta in
                                withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { offset = .zero }
                                drop(delta != nil)
                            })
                        }
                        .offset(y: -15)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if selected {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(SQColor.onAccent)
                        .frame(width: 32, height: 32)
                        .background(SQColor.accent, in: Circle())
                        .overlay { Circle().strokeBorder(SQColor.bg, lineWidth: 2) }
                        .frame(width: 44, height: 44)
                        .overlay {
                            HomePanHandle(scrolls: false, identifier: "home.editor.resize.\(module.id)",
                                          title: String(localized: "Redimensionner"), update: { delta in
                                let target = HomeTileTarget.resized(entry.size, by: delta)
                                if target != (resizeTarget ?? entry.size) { Haptics.selection() }
                                resizeTarget = target
                                if !reduceMotion {
                                    let extent = abs(delta.width) > abs(delta.height) ? delta.width : delta.height
                                    stretch = 1 + max(-0.09, min(0.06, extent / 850))
                                }
                            }, ended: { delta in
                                withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
                                    stretch = 1
                                    resizeTarget = nil
                                }
                                if let delta { resize(HomeTileTarget.resized(entry.size, by: delta)) }
                            })
                        }
                        .offset(x: 10, y: 10)
                }
            }
            .overlay {
                if let resizeTarget {
                    Text(verbatim: resizeTarget.title)
                        .font(SQType.callout(.bold))
                        .padding(.horizontal, SQSpace.md).padding(.vertical, SQSpace.sm)
                        .foregroundStyle(SQColor.onInk).background(SQColor.label, in: Capsule())
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: before == .top ? .top : .bottom) {
                if let before {
                    Capsule().fill(SQColor.accent).frame(height: 4)
                        .offset(y: before == .top ? -10 : 10)
                }
            }
            .scaleEffect(stretch, anchor: .topLeading)
            .scaleEffect(moving && !reduceMotion ? 1.025 : 1)
            .opacity(moving ? 0.88 : 1)
            .sqAnimation(SQMotion.fast, value: moving)
            .offset(offset)
    }
}

/// Seules les deux poignées capturent le glissement. La zone de lecture
/// continue à défiler normalement. Le suivi du doigt reste local à la tuile.
private struct HomePanHandle: UIViewRepresentable {
    let scrolls: Bool
    let identifier: String
    let title: String
    let update: (CGSize) -> Void
    let ended: (CGSize?) -> Void

    func makeUIView(context: Context) -> Handle {
        Handle(configuration: self)
    }

    func updateUIView(_ uiView: Handle, context: Context) {
        uiView.configuration = self
        uiView.accessibilityLabel = title
        uiView.accessibilityIdentifier = identifier
    }

    static func dismantleUIView(_ uiView: Handle, coordinator: ()) { uiView.stop() }

    /// Mesure le trajet entier dans la fenêtre. La translation du pan ne compte
    /// pas toujours la distance parcourue avant la reconnaissance du geste.
    private final class FingerPan: UIPanGestureRecognizer {
        private var start = CGPoint.zero
        private var point = CGPoint.zero

        var travel: CGSize {
            CGSize(width: point.x - start.x, height: point.y - start.y)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            start = touches.first?.location(in: view?.window) ?? .zero
            point = start
            super.touchesBegan(touches, with: event)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            if let touch = touches.first { point = touch.location(in: view?.window) }
            super.touchesMoved(touches, with: event)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            if let touch = touches.first { point = touch.location(in: view?.window) }
            super.touchesEnded(touches, with: event)
        }
    }

    final class Handle: UIView {
        var configuration: HomePanHandle
        private weak var scroll: UIScrollView?
        private var startOffset: CGFloat = 0
        private var display: CADisplayLink?
        private lazy var pan = FingerPan(target: self, action: #selector(drag(_:)))

        init(configuration: HomePanHandle) {
            self.configuration = configuration
            super.init(frame: .zero)
            isAccessibilityElement = true
            accessibilityTraits = [.allowsDirectInteraction]
            pan.maximumNumberOfTouches = 1
            addGestureRecognizer(pan)
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            stop()
            guard window != nil else { return }
            var parent = superview
            while let view = parent, !(view is UIScrollView) { parent = view.superview }
            scroll = parent as? UIScrollView
            scroll?.panGestureRecognizer.require(toFail: pan)
        }

        func stop() { display?.invalidate(); display = nil }

        @objc private func drag(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began:
                startOffset = scroll?.contentOffset.y ?? 0
                if configuration.scrolls {
                    let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
                    link.add(to: .main, forMode: .common)
                    display = link
                }
                report()
            case .changed: report()
            case .ended:
                report()
                stop()
                configuration.ended(displacement)
            case .failed, .cancelled:
                stop()
                configuration.ended(nil)
            default: break
            }
        }

        private var displacement: CGSize {
            let extra = configuration.scrolls ? (scroll?.contentOffset.y ?? startOffset) - startOffset : 0
            return CGSize(width: pan.travel.width, height: pan.travel.height + extra)
        }

        private func report() { configuration.update(displacement) }

        @objc private func tick(_ link: CADisplayLink) {
            guard let scroll, let window else { stop(); return }
            let y = pan.location(in: window).y
            let frame = scroll.convert(scroll.bounds, to: window)
            let edge: CGFloat = 50
            let direction = y > frame.midY ? max(0, (y - frame.maxY + edge) / edge)
                                           : min(0, (y - frame.minY - edge) / edge)
            guard abs(direction) > 0.01 else { return }
            let step = max(-1, min(1, direction)) * 390 * CGFloat(link.targetTimestamp - link.timestamp)
            let bottom = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            let next = max(-scroll.adjustedContentInset.top, min(bottom, scroll.contentOffset.y + step))
            if next != scroll.contentOffset.y {
                scroll.contentOffset.y = next
                report()
            }
        }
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
