import SwiftUI

/// Le contenu de chaque module est aussi son aperçu. Seule la validation
/// explicite publie la disposition de cette session d’édition.
struct HomeLayoutEditor<ModuleContent: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft: HomeLayoutDraft
    @State private var showingCatalog = false
    @State private var showingPresets = false
    @State private var context: HomeModule?
    @State private var settings: HomeModule?
    @State private var moveTarget: HomeModule?
    @State private var choosingMove = false
    @State private var scrollTarget: HomeModule?
    @State private var frames: [HomeModule: CGRect] = [:]
    @State private var dragFrames: [HomeModule: CGRect] = [:]
    @State private var moving: HomeModule?
    @State private var dragTarget: HomeModule?
    @State private var lastCatalogChoice: HomeModule?
    private let focus: HomeModule?
    private let onCancel: () -> Void
    private let onSave: (HomeLayout) -> Void
    private let content: (HomeModuleEntry, HomeLayout) -> ModuleContent

    init(initial: HomeLayout, focus: HomeModule?, onCancel: @escaping () -> Void,
         onSave: @escaping (HomeLayout) -> Void,
         @ViewBuilder content: @escaping (HomeModuleEntry, HomeLayout) -> ModuleContent) {
        self.focus = focus
        _draft = State(initialValue: HomeLayoutDraft(initial))
        self.onCancel = onCancel
        self.onSave = onSave
        self.content = content
    }

    private var displayEntries: [HomeModuleEntry] {
        draft.layout.displayRows(pairingSmall: typeSize < .xxLarge).flatMap { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            canvas
        }
        .background(SQColor.bg.ignoresSafeArea())
        .accessibilityHidden(context != nil)
        .overlay {
            if let context, let entry = displayEntries.first(where: { $0.module == context }) {
                HomeWidgetMenu(entry: entry, editing: true, cancel: { self.context = nil }, resize: { size in
                    self.context = nil
                    resize(context, to: size)
                }, settings: {
                    self.context = nil
                    settings = context
                }, organize: {
                    self.context = nil
                    moveTarget = context
                    choosingMove = true
                }, remove: {
                    self.context = nil
                    remove(context)
                }) { content(entry, draft.layout) }
            }
        }
        .sqPresent(isPresented: $showingPresets) {
            HomePresetGallery(current: draft.layout.matchingPreset) { preset in
                change { $0.applyPreset(preset) }
                scrollTarget = displayEntries.first?.module
            }
        }
        .sqPresent(item: $settings) { module in
            HomeWidgetSettings(initial: draft.layout, module: module, commit: { edited in
                change { $0 = edited }
                scrollTarget = module
            }, preview: content)
        }
        .sqPresent(isPresented: $choosingMove) { moveSheet }
        .sqPresent(isPresented: $showingCatalog, onDismiss: {
            scrollTarget = lastCatalogChoice
            lastCatalogChoice = nil
        }) {
            HomeModuleCatalog(layout: draft.layout) { module in
                change { $0.add(module) }
                lastCatalogChoice = module
                showingCatalog = false
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: SQSpace.sm) {
            SQIconButton("plus", label: "Ajouter un module", identifier: "home.editor.catalog") {
                showingCatalog = true
            }
            .keyboardShortcut("n", modifiers: .command)
            Spacer(minLength: SQSpace.sm)
            Menu {
                Button(action: undo) { Label("Annuler la modification", systemImage: "arrow.uturn.backward") }
                    .disabled(!draft.canUndo)
                    .keyboardShortcut("z", modifiers: .command)
                    .accessibilityIdentifier("home.editor.undo")
                Button { showingPresets = true } label: {
                    Label("Dispositions", systemImage: "rectangle.grid.2x2")
                }.accessibilityIdentifier("home.editor.presets")
                Button { moveTarget = nil; choosingMove = true } label: {
                    Label("Déplacer un module", systemImage: "arrow.up.arrow.down")
                }
                .disabled(displayEntries.count < 2)
                .accessibilityIdentifier("home.editor.move")
                Divider()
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
                Divider()
                Button {
                    change { $0 = .default }
                    scrollTarget = displayEntries.first?.module
                } label: {
                    Label("Disposition par défaut", systemImage: "arrow.counterclockwise")
                }.accessibilityIdentifier("home.editor.reset")
                Button(role: .destructive, action: onCancel) {
                    Label("Abandonner les changements", systemImage: "xmark")
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("home.editor.cancel")
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 19, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .sqGlassSurface(SQColor.surface, in: Circle(), interactive: true)
            }
            .accessibilityLabel("Options de l’accueil")
            .accessibilityIdentifier("home.editor.options")
            SQSheetActionButton("Terminé", identifier: "home.editor.done") { onSave(draft.layout) }
                .keyboardShortcut(.defaultAction)
                .accessibilityHint("Enregistrer la disposition")
        }
        .foregroundStyle(SQColor.label)
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.sm)
        .sqReadableWidth(980)
    }

    private var moveSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                if let moveTarget {
                    Text(verbatim: moveTarget.title).font(SQType.heading).foregroundStyle(SQColor.label)
                }
                ForEach(Array(displayEntries.enumerated()), id: \.element.module) { position, entry in
                    Button {
                        if let selected = moveTarget,
                           let origin = displayEntries.firstIndex(where: { $0.module == selected }) {
                            move(selected, by: position - origin)
                            choosingMove = false
                        } else {
                            moveTarget = entry.module
                        }
                    } label: {
                        HStack(spacing: SQSpace.sm) {
                            Text(position + 1, format: .number).font(SQType.caption).monospacedDigit()
                                .frame(minWidth: 22)
                            HomeModuleIcon(module: entry.module)
                            Text(verbatim: entry.module.title).font(SQType.body(.medium))
                            Spacer()
                            Image(systemName: moveTarget == entry.module ? "checkmark" : "chevron.right")
                                .font(SQType.caption(.bold)).foregroundStyle(SQColor.ink2)
                        }
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.editor.position.\(entry.id)")
                }
            }.padding(SQSpace.lg)
        }
        .foregroundStyle(SQColor.label)
        .sqSheetBar(moveTarget == nil ? "Déplacer un module" : "Choisir sa place",
                    closeIdentifier: "home.editor.move.close")
        // Fond crème comme l'en-tête : sans lui, la feuille restait blanche.
        .sqSheet(background: SQColor.bg)
    }

    private var canvas: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    if draft.layout.entries.isEmpty {
                        Button { showingCatalog = true } label: {
                            Label("Ajouter un module", systemImage: "plus.circle.fill")
                                .font(SQType.heading)
                                .foregroundStyle(SQColor.accentInk)
                                .frame(maxWidth: .infinity, minHeight: 140)
                                .sqCardBackground()
                        }
                    } else { board }
                }
                .padding(.horizontal, SQSpace.lg)
                .padding(.top, SQSpace.md)
                .padding(.bottom, SQSpace.xxxl)
                .sqReadableWidth(980)
            }
            .accessibilityIdentifier("home.editor.canvas")
            .onAppear { if let focus { reader.scrollTo(focus, anchor: .center) } }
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
        let entries = displayEntries
        let wide = horizontalSize == .regular && typeSize < .xxLarge
        return HomeTileLayout(entries: entries, wide: wide, pair: typeSize < .xxLarge,
                              from: entries.firstIndex(where: { $0.module == moving }),
                              to: entries.firstIndex(where: { $0.module == dragTarget }),
                              anchor: moving.flatMap { dragFrames[$0] }) {
            ForEach(entries) { entry in
                let module = entry.module
                HomeEditableTile(
                    entry: entry, moving: moving == module, select: { context = module },
                    remove: { remove(module) }, moveBy: { move(module, by: $0) },
                    resize: { resize(module, to: $0) },
                    track: { delta in track(module, translation: delta) },
                    drop: { commit in drop(module, commit: commit) }
                ) { content(entry, draft.layout) }
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: HomeTileFrames.self,
                                               value: [module: proxy.frame(in: .named("home.board"))])
                    }
                }
                .zIndex(moving == module ? 2 : 0)
                .transition(reduceMotion ? .identity : .scale(scale: 0.94).combined(with: .opacity))
                .id(module)
            }
        }
        .coordinateSpace(name: "home.board")
        .onPreferenceChange(HomeTileFrames.self) { if moving == nil { frames = $0 } }
    }

    private func change(_ update: (inout HomeLayout) -> Void) {
        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { draft.apply(update) }
        Haptics.selection()
    }

    private func undo() {
        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { draft.undo() }
        Haptics.light()
    }

    private func remove(_ module: HomeModule) { change { $0.remove(module) } }

    private func resize(_ module: HomeModule, to size: HomeModuleSize) {
        guard draft.layout.entries.first(where: { $0.module == module })?.size != size else { return }
        change { $0.setSize(size, for: module) }
        scrollTarget = module
    }

    private func move(_ module: HomeModule, by offset: Int) {
        guard offset != 0 else { return }
        change { $0.moveDisplayed(module, by: offset, pairingSmall: typeSize < .xxLarge) }
        scrollTarget = module
    }

    private func track(_ module: HomeModule, translation: CGSize) {
        if moving != module {
            dragFrames = frames
            moving = module
            Haptics.light()
        }
        guard let origin = dragFrames[module] else { return }
        let point = CGPoint(x: origin.midX + translation.width, y: origin.midY + translation.height)
        let closest = HomeTileTarget.closest(to: point, frames: dragFrames)
        if dragTarget != closest {
            withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { dragTarget = closest }
            if closest != module { Haptics.selection() }
        }
    }

    private func drop(_ module: HomeModule, commit: Bool) {
        let from = displayEntries.firstIndex { $0.module == module }
        let to = displayEntries.firstIndex { $0.module == dragTarget }
        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
            moving = nil
            dragTarget = nil
            if commit, let from, let to, from != to {
                draft.apply { $0.moveDisplayed(module, by: to - from, pairingSmall: typeSize < .xxLarge) }
            }
        }
        dragFrames = [:]
    }
}

/// Même identité de vue lors d’un déplacement entre deux lignes. Une carte MapKit
/// n’a pas à être démontée pendant que le doigt déplace la sélection.
private struct HomeTileLayout: Layout {
    let entries: [HomeModuleEntry]
    let wide: Bool
    let pair: Bool
    let from: Int?
    let to: Int?
    let anchor: CGRect?
    private let gap = SQSpace.xl

    private func cells(_ width: CGFloat, _ views: Subviews) -> [CGRect] {
        let columns = wide ? 4 : pair ? 2 : 1
        let unit = max(1, (width + gap) / CGFloat(columns))
        var col = 0, y: CGFloat = 0, height: CGFloat = 0
        // Les autres tuiles libèrent la place sous le doigt, sans changer l’identité
        // de la vue qui porte le geste ou muter le brouillon avant le relâchement.
        var order = Array(0..<min(views.count, entries.count))
        if let from, let to, order.indices.contains(from), order.indices.contains(to) {
            let held = order.remove(at: from)
            order.insert(held, at: to)
        }
        var rects = Array(repeating: CGRect.zero, count: order.count)
        for (index, slot) in order.enumerated() {
            let view = views[slot]
            let entry = entries[slot]
            let neighbor = index + 1 < order.count && entries[order[index + 1]].size == .small
            let half = pair && entry.size == .small && (col % 2 == 1 || neighbor)
            let span = entry.size == .large ? columns : half ? 1 : min(2, columns)
            if col + span > columns {
                y += height + gap
                height = 0
                col = 0
            }
            let w = max(1, unit * CGFloat(span) - gap)
            let h = view.sizeThatFits(.init(width: w, height: nil)).height
            rects[slot] = CGRect(x: unit * CGFloat(col), y: y, width: w, height: h)
            if span == 1, col % 2 == 1, index > 0 {
                let left = order[index - 1]
                let shared = max(rects[left].height, h)
                rects[left].size.height = shared
                rects[slot].size.height = shared
            }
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
        var positions = cells(bounds.width, subviews)
        if let from, let anchor, positions.indices.contains(from) { positions[from] = anchor }
        for (view, cell) in zip(subviews, positions) {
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
    let moving: Bool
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
    @State private var tilt: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var module: HomeModule { entry.module }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous) }

    var body: some View {
        content()
            .padding(module.editPadding(entry.size))
            .frame(maxWidth: .infinity, minHeight: entry.size == .small ? 112 : 70, maxHeight: .infinity, alignment: .center)
            .background(SQColor.surface, in: shape)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .overlay {
                HomePanHandle(scrolls: true, identifier: "home.editor.select.\(module.id)",
                              title: module.title, value: entry.size.title, move: moveBy,
                              remove: remove, tap: select, update: { delta in
                    offset = delta
                    track(delta)
                }, ended: { delta in
                    withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { offset = .zero }
                    drop(delta != nil)
                })
            }
            .overlay(alignment: .topLeading) {
                Button(action: remove) {
                    Image(systemName: "minus")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(SQColor.label)
                        .frame(width: 26, height: 26)
                        .background(SQColor.surface, in: Circle())
                        .overlay { Circle().strokeBorder(SQColor.separator, lineWidth: 1) }
                        .sqHaloShadowSoft()
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityLabel("Retirer \(module.title)")
                .accessibilityIdentifier("home.editor.remove.\(module.id)")
                .offset(x: -14, y: -14)
            }
            .overlay(alignment: .bottomTrailing) { corner }
            .overlay {
                if let resizeTarget {
                    Text(verbatim: resizeTarget.title)
                        .font(SQType.callout(.bold))
                        .padding(.horizontal, SQSpace.md).padding(.vertical, SQSpace.sm)
                        .foregroundStyle(SQColor.onInk).background(SQColor.label, in: Capsule())
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(stretch, anchor: .topLeading)
            .scaleEffect(moving && !reduceMotion ? 1.025 : 1)
            .rotationEffect(.degrees(reduceMotion ? 0 : moving ? -0.9 : tilt))
            .shadow(color: moving ? SQColor.shadowCard : .clear, radius: 12, y: 7)
            .sqAnimation(SQMotion.fast, value: moving)
            .offset(offset)
            .task(id: reduceMotion) {
                guard !reduceMotion else { tilt = 0; return }
                // Deux oscillations très courtes, aucune animation à vide.
                let sign: Double = (HomeModule.allCases.firstIndex(of: module) ?? 0).isMultiple(of: 2) ? 1 : -1
                for angle in [0.42, -0.42, 0.30, -0.30, 0.0] {
                    guard !Task.isCancelled, !moving else { tilt = 0; return }
                    withAnimation(.easeInOut(duration: 0.12)) { tilt = angle * sign }
                    do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                }
            }
    }

    private var corner: some View {
        ZStack(alignment: .bottomTrailing) {
            if module == .localMap {
                RoundedRectangle(cornerRadius: SQRadius.md).fill(SQColor.surface.opacity(0.94))
                    .frame(width: 31, height: 31)
            }
            Path { p in
                p.move(to: CGPoint(x: 4, y: 23))
                p.addLine(to: CGPoint(x: 10, y: 23))
                p.addQuadCurve(to: CGPoint(x: 23, y: 10), control: CGPoint(x: 23, y: 23))
                p.addLine(to: CGPoint(x: 23, y: 4))
            }
            .stroke(resizeTarget == nil ? SQColor.ink2 : SQColor.accentInk,
                    style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            .frame(width: 27, height: 27)
        }
        .padding(3)
        .frame(width: 44, height: 44, alignment: .bottomTrailing)
        .overlay {
            HomePanHandle(scrolls: false, identifier: "home.editor.resize.\(module.id)",
                          title: String(localized: "Redimensionner"), tap: select, update: { delta in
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
    }
}

extension HomeModule {
    func editPadding(_ size: HomeModuleSize) -> CGFloat {
        switch self {
        case .operators, .nearbyMeasures, .community, .evolutions: size == .small ? 0 : SQSpace.md
        default: 0
        }
    }
}

private struct HomePanHandle: UIViewRepresentable {
    let scrolls: Bool
    let identifier: String
    let title: String
    var value: String? = nil
    var move: ((Int) -> Void)? = nil
    var remove: (() -> Void)? = nil
    let tap: () -> Void
    let update: (CGSize) -> Void
    let ended: (CGSize?) -> Void

    func makeUIView(context: Context) -> Handle {
        Handle(configuration: self)
    }

    func updateUIView(_ uiView: Handle, context: Context) {
        uiView.configuration = self
        uiView.accessibilityLabel = title
        uiView.accessibilityValue = value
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

        private lazy var hold = UILongPressGestureRecognizer(target: self, action: #selector(reorder(_:)))
        private var start: CGPoint = .zero

        init(configuration: HomePanHandle) {
            self.configuration = configuration
            super.init(frame: .zero)
            isAccessibilityElement = true
            accessibilityTraits = [.button]
            let tap = UITapGestureRecognizer(target: self, action: #selector(open))
            if configuration.scrolls {
                // Un balayage immédiat fait défiler la page. Une pression brève
                // accroche la carte entière, y compris au-delà du bord visible.
                accessibilityCustomActions = [
                    UIAccessibilityCustomAction(name: String(localized: "Monter")) { [weak self] _ in
                        self?.configuration.move?(-1)
                        return true
                    },
                    UIAccessibilityCustomAction(name: String(localized: "Descendre")) { [weak self] _ in
                        self?.configuration.move?(1)
                        return true
                    },
                    UIAccessibilityCustomAction(name: String(localized: "Retirer")) { [weak self] _ in
                        self?.configuration.remove?()
                        return true
                    }
                ]
                hold.minimumPressDuration = 0.145
                hold.allowableMovement = 9
                addGestureRecognizer(hold)
                tap.require(toFail: hold)
            } else {
                pan.maximumNumberOfTouches = 1
                addGestureRecognizer(pan)
                tap.require(toFail: pan)
            }
            addGestureRecognizer(tap)
        }

        required init?(coder: NSCoder) { nil }

        // Les deux commandes superposées restent prioritaires sur le corps.
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            if configuration.scrolls {
                if point.x >= bounds.maxX - 44 && point.y >= bounds.maxY - 44 { return false }
                if point.x < 30 && point.y < 30 { return false }
            }
            return super.point(inside: point, with: event)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            stop()
            guard window != nil else { return }
            var parent = superview
            while let view = parent, !(view is UIScrollView) { parent = view.superview }
            scroll = parent as? UIScrollView
            if configuration.scrolls { scroll?.panGestureRecognizer.require(toFail: hold) }
            else { scroll?.panGestureRecognizer.require(toFail: pan) }
        }

        func stop() { display?.invalidate(); display = nil }

        override func accessibilityActivate() -> Bool { open(); return true }

        @objc private func open() { configuration.tap() }

        @objc private func reorder(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began:
                start = gesture.location(in: window)
                startOffset = scroll?.contentOffset.y ?? 0
            case .changed:
                let delta = displacement
                guard display != nil || hypot(delta.width, delta.height) >= 5 else { return }
                if display == nil {
                    let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
                    link.add(to: .main, forMode: .common)
                    display = link
                }
                report()
            case .ended:
                if display == nil { open(); return }
                let delta = displacement
                stop()
                configuration.ended(delta)
            case .failed, .cancelled:
                guard display != nil else { return }
                stop()
                configuration.ended(nil)
            default: break
            }
        }

        @objc private func drag(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began, .changed: report()
            case .ended: configuration.ended(pan.travel)
            case .failed, .cancelled: configuration.ended(nil)
            default: break
            }
        }

        private var displacement: CGSize {
            guard configuration.scrolls else { return pan.travel }
            let point = hold.location(in: window)
            let extra = (scroll?.contentOffset.y ?? startOffset) - startOffset
            return CGSize(width: point.x - start.x, height: point.y - start.y + extra)
        }

        private func report() { configuration.update(displacement) }

        @objc private func tick(_ link: CADisplayLink) {
            guard let scroll, let window else { stop(); return }
            let y = hold.location(in: window).y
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
        case .evolutions, .week: return (SQColor.ink2, SQColor.chip)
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
        case .outages: return String(localized: "Les signalements ouverts à moins de \(SQUnits.distanceCompact(meters: SignalQuestHomeView.wideRadiusMeters)).")
        case .evolutions: return String(localized: "Les dernières évolutions du réseau local.")
        case .network: return String(localized: "Ta connexion et le bouton de test.")
        case .latestTest: return String(localized: "Débits et latence de ton dernier test.")
        case .week: return String(localized: "Tes points et ton classement entre amis.")
        case .operators: return String(localized: "Les débits médians dans un rayon de \(SQUnits.distanceCompact(meters: Double(SignalQuestHomeView.nearbyRadiusMeters))).")
        case .nearbyMeasures: return String(localized: "Les derniers tests partagés près de toi.")
        case .followedSites: return String(localized: "Retrouve les sites que tu as mis de côté.")
        case .community: return String(localized: "Les publications et tendances de la communauté.")
        case .liveFriends: return String(localized: "Les amis qui partagent leur activité.")
        case .shortcuts: return String(localized: "Accède aux outils que tu utilises souvent.")
        }
    }
}
