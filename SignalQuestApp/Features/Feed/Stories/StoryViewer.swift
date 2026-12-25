import AVFoundation
import SwiftUI

struct StoryViewer: View {
    let stories: [SocialStory]
    var startIndex: Int = 0
    @State private var selectedID: String?
    @State private var manuallyPaused = false
    @State private var reading = false
    @State private var playedVideoID: String?
    @State private var drafts: [String: String] = [:]
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaqueControls

    private var index: Int {
        if let selectedID, let found = stories.firstIndex(where: { $0.id == selectedID }) { return found }
        return max(0, min(startIndex, stories.count - 1))
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverOn
    /// Thème de celui qui regarde : il résout le fond `brand` d'une story texte.
    @Environment(\.colorScheme) private var viewerScheme

    /// Instant d'auto-avancement de la story courante (nil = minuteur suspendu :
    /// clavier/feuille ouverts ou VoiceOver actif). Source de vérité unique pour la
    /// barre de progression (via TimelineView) et l'auto-avancement (via .task),
    /// en remplacement de l'ancien polling `while` + `Task.sleep(50ms)` (PERF-STORY-01).
    @State private var deadline: Date? = nil
    /// Secondes restantes gelées pendant une pause (valide quand `deadline == nil`).
    @State private var pausedRemaining: Double? = nil

    var onMarkViewed: (SocialStory) -> Void = { _ in }
    /// Tap sur l'auteur dans le header — le parent ferme le viewer et pousse le profil.
    var onAuthorTap: (SocialStory) -> Void = { _ in }
    /// Réponse / réaction à une story = message privé à l'auteur (façon Instagram).
    /// Le parent résout/crée la conversation DM et envoie le texte/emoji.
    var onSendReply: (SocialStory, String, String) async throws -> Void = { _, _, _ in
        throw StoryReplyDeliveryError.unavailable
    }
    /// Suppression d'une story (auteur) — le parent supprime côté serveur + rafraîchit.
    var onDelete: (SocialStory) -> Void = { _ in }
    /// Fournit la liste « Vu par » d'une story (auteur uniquement).
    /// Lève en cas d'échec : un échec réseau n'est pas « personne n'a vu ».
    var viewersProvider: (SocialStory) async throws -> [StoryViewerEntry] = { _ in [] }
    /// Signalement des stories des autres (règle 1.2, SOC-12).
    var reports: ReportsServicing? = nil
    /// Masquer les stories de l'auteur sur cet appareil, sans le bloquer.
    var onHideAuthor: ((SocialStory) -> Void)? = nil

    @StateObject private var replySubmission = StoryReplySubmission()
    @FocusState private var replyFocused: Bool
    @State private var showViewers = false
    @State private var viewers: [StoryViewerEntry] = []
    @State private var viewersError: String?
    @State private var loadingViewers = false
    /// Nombre de vues de ta story, chargé à l'ouverture (« Vu par N »).
    @State private var viewersCount: Int?
    @State private var reportedStory: SocialStory?
    @State private var showStoryActions = false
    /// Doigt posé sur la story : le minuteur s'arrête, comme partout ailleurs
    /// (SOC-34). Un simple tap ne pause pas : le délai filtre les touchers brefs.
    @State private var isHolding = false
    @State private var holdTask: Task<Void, Never>?
    /// Une pause vient de se terminer : le toucher qui la termine ne change pas de story.
    @State private var holdJustEnded = false
    @State private var blockingAuthor: SocialFeedAuthor?
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var inAppNotifications: SQInAppNotificationCenter
    /// Largeur réelle de la vue : les zones de tap se calculaient sur l'écran
    /// entier, faux en Split View ou Stage Manager sur iPad (SOC-27).
    @State private var viewWidth: CGFloat = 0
    /// Écran plus large que haut (iPhone Duo déplié, iPad) : une photo ou une vidéo verticale s'y
    /// montre entière, sur fond noir. En plein cadre, il en restait à peine un tiers.
    @State private var isWide = false

    /// Durée d'affichage dérivée du choix de l'auteur (5/10/15 s côté backend),
    /// bornée 5...15 (STORY-BUG-01 : la constante 6 s ignorait `durationSeconds`).
    private var duration: Double {
        Double(min(15, max(5, currentStory?.durationSeconds ?? 10)))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let story = currentStory {
                content(for: story)
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { location in
                        if replyFocused { replyFocused = false; return }
                        guard !waitingForVideo, !replySubmission.isSending else { return }
                        guard StoryHoldTap.allowsNavigation(isHolding: isHolding, holdJustEnded: holdJustEnded) else {
                            holdJustEnded = false
                            return
                        }
                        if viewWidth > 0, location.x < viewWidth / 2 { back() } else { forward() }
                    }
                    .transition(.opacity)
                    .id(story.id)
            }
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: timerPaused)) { context in
                        progressBars(now: context.date)
                    }
                    header
                }
                .padding(.bottom, SQSpace.lg)
                .background { veil(top: true) }
                Spacer(minLength: 0)
                VStack(spacing: SQSpace.sm) {
                    if !replyFocused, let story = currentStory {
                        storyDetails(for: story)
                    }
                    if currentStory?.isMine == true {
                        ownerFooter
                    } else {
                        replyAffordance
                    }
                }
                .padding(.top, SQSpace.xl)
                .background { veil(top: false) }
            }
        }
        .sqAnimation(SQMotion.standard, value: currentStory?.id)
        .sqPresent(isPresented: $reading) {
            ScrollView {
                Text(verbatim: currentStory?.text ?? "")
                    .font(SQType.body)
                    .foregroundStyle(SQColor.label)
                    .lineSpacing(SQSpace.xs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(SQSpace.lg)
                    .sqReadableWidth()
            }
            .sqSheetBar("Story", closeIdentifier: "story.read.close")
            .sqSheet(background: SQColor.bg)
        }
        .sqPresent(isPresented: $showViewers) {
            StoryViewersSheet(viewers: viewers, isLoading: loadingViewers, errorMessage: viewersError) {
                Task { await loadViewers() }
            }
        }
        .blockAuthorAlert($blockingAuthor, friends: services.friends, notifications: inAppNotifications)
        // Auteur bloqué : on passe à la story d'une autre personne, ou on ferme.
        .onReceive(NotificationCenter.default.publisher(for: .sqMemberBlocked)) { note in
            guard let userId = note.userInfo?["userId"] as? String,
                  userId == currentStory?.author.id else { return }
            if let next = StoryBlockNavigation.nextStoryID(afterBlocking: userId, in: stories, currentID: currentStory?.id) {
                selectedID = next
            } else {
                dismiss()
            }
        }
        .sqPresent(item: $reportedStory) { story in
            if let reports {
                ReportSheet(target: .story(story.id), service: reports, hideOffer: onHideAuthor.map { hide in
                    ReportHideOffer(label: String(localized: "Masquer")) { hide(story) }
                })
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { viewWidth = proxy.size.width; isWide = proxy.size.width > proxy.size.height }
                    .onChangeCompat(of: proxy.size) { _, size in viewWidth = size.width; isWide = size.width > size.height }
            }
        }
        // Doigt posé : pause après un court délai, reprise au relâchement.
        // Geste simultané, pour que le tap garde la navigation.
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard holdTask == nil, !isHolding else { return }
                    holdJustEnded = false
                    holdTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        guard !Task.isCancelled else { return }
                        isHolding = true
                    }
                }
                .onEnded { _ in
                    holdJustEnded = isHolding
                    holdTask?.cancel()
                    holdTask = nil
                    isHolding = false
                }
        )
        .gesture(
            DragGesture(minimumDistance: 22)
                .onEnded { value in
                    if replyFocused { replyFocused = false; return }
                    let delta = value.translation
                    if delta.height > 80, abs(delta.width) < delta.height { dismiss() }
                    else if abs(delta.width) > 65, abs(delta.height) < abs(delta.width), !replySubmission.isSending {
                        if delta.width < 0 { forward() } else { back() }
                    }
                }
        )
        // A11Y-04 : la navigation repose sur des zones de tap invisibles pour
        // VoiceOver ; on l'expose en actions personnalisées « précédent/suivant ».
        .accessibilityAction(named: Text("Story suivante")) { forward() }
        .accessibilityAction(named: Text("Story précédente")) { back() }
        .accessibilityAction(.escape) { dismiss() }
        .onAppear {
            guard let story = currentStory else { dismiss(); return }
            selectedID = story.id
            startStory()
        }
        .onDisappear {
            holdTask?.cancel()
            holdTask = nil
            isHolding = false
            pause()
        }
        .task(id: currentStory?.id) { await loadViewersCount() }
        .onChangeCompat(of: currentStory?.id) { old, new in
            // Une réponse en cours de rédaction reste attachée à son destinataire.
            if let old { drafts[old] = replySubmission.draft }
            replySubmission.draft = new.flatMap { drafts[$0] } ?? ""
            replyFocused = false
            replySubmission.clearFeedback()
            playedVideoID = nil
            viewers = []
            viewersError = nil
            loadingViewers = false
            reading = false
            if new == nil { dismiss() } else { startStory() }
        }
        // Pause/reprise du minuteur : saisie clavier, feuille « Vu par… », dialogue
        // de suppression, ou VoiceOver actif (auto-avancement suspendu, cf. A11Y-04).
        .onChangeCompat(of: shouldPause) { _, paused in
            if paused { pause() } else { resume() }
        }
        // Auto-avancement : un unique sleep jusqu'à `deadline` (aucun polling 20 Hz).
        .task(id: deadline) {
            guard let deadline else { return }
            let remaining = deadline.timeIntervalSinceNow
            if remaining > 0 {
                try? await Task.sleep(nanoseconds: UInt64((remaining * 1_000_000_000).rounded()))
            }
            guard !Task.isCancelled, self.deadline == deadline, !shouldPause else { return }
            forward()
        }
    }

    /// Les voiles suivent la hauteur des textes, y compris au clavier et en AX.
    private func veil(top: Bool) -> some View {
        LinearGradient(stops: [
            .init(color: .black.opacity(opaqueControls ? 1 : 0.82), location: 0),
            .init(color: .black.opacity(opaqueControls ? 1 : 0.68), location: 0.85),
            .init(color: .clear, location: 1)
        ], startPoint: top ? .top : .bottom, endPoint: top ? .bottom : .top)
        .ignoresSafeArea(edges: top ? [.top, .horizontal] : [.bottom, .horizontal])
        .allowsHitTesting(false)
    }

    private func imageScope(_ story: SocialStory) -> ImageCacheScope? {
        if story.visibility == "public" { return .publicContent }
        return LocalAccountScope.sessionSnapshot().map(ImageCacheScope.privateAccount)
    }

    @ViewBuilder
    private func content(for story: SocialStory) -> some View {
        if let url = story.mediaUrl, let scope = imageScope(story) {
            if story.mediaKind?.lowercased().contains("video") == true {
                StoryVideoPlayer(
                    url: url,
                    thumbnail: story.thumbnailUrl,
                    showsWholePicture: isWide,
                    isPaused: contentPaused,
                    autoplays: !voiceOverOn,
                    label: mediaLabel(for: story),
                    cacheScope: scope,
                    onStart: { playedVideoID = story.id; manuallyPaused = false }
                )
                .ignoresSafeArea()
            } else {
                RemoteImage(url: url, maxDimension: 1400, contentMode: isWide ? .fit : .fill, cacheScope: scope, showsFailureUI: true) {
                    Color.black
                }
                .ignoresSafeArea()
                // A11Y-04 : le média n'avait aucun label VoiceOver.
                .accessibilityElement()
                .accessibilityLabel(mediaLabel(for: story))
            }
        } else {
            // Story texte : le fond du contrat commun (clé, ancien #RRGGBB ou `brand`
            // par défaut) et l'encre qu'il fixe pour ce fond.
            let background = StoryBackground(stored: story.background)
            let ink = background.palette(viewerScheme).ink
            ZStack {
                StoryBackgroundFill(background: background, scheme: viewerScheme).ignoresSafeArea()
                VStack(spacing: SQSpace.lg) {
                    if !replyFocused && !typeSize.isAccessibilitySize {
                        SQAvatar(url: story.author.avatarUrl, name: story.author.displayName, size: 76)
                            .accessibilityHidden(true)
                    }
                    Text(story.text ?? String(localized: "Story"))
                        .font(SQFont.display(26, .bold, relativeTo: .title2))
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : 6)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(Color(hex: ink))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, SQSpace.xxl + 4)
                }
            }
            .environment(\.colorScheme, ink == StoryBackground.darkInk ? .light : .dark)
        }
    }

    private func progressBars(now: Date) -> some View {
        let start = max(0, min(index - 4, stories.count - 9))
        let end = min(start + 9, stories.count)
        return HStack(spacing: SQSpace.xs) {
            ForEach(start..<end, id: \.self) { i in
                GeometryReader { proxy in
                    Capsule().fill(SQColor.onGlass.opacity(0.30))
                        .overlay(alignment: .leading) {
                            // Jauge crème, comme sur le web.
                            Capsule().fill(SQColor.onGlass)
                                .frame(width: proxy.size.width * fillRatio(for: i, now: now))
                        }
                }
                .frame(height: 3)
            }
        }
        .padding(.horizontal, SQSpace.md2)
        .padding(.top, SQSpace.sm2)
        .accessibilityHidden(true)
    }

    private var header: some View {
        let axis = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
            : AnyLayout(HStackLayout(spacing: SQSpace.xs))
        return axis {
            if let story = currentStory {
                Button {
                    Haptics.light()
                    dismiss()
                    onAuthorTap(story)
                } label: {
                    HStack(spacing: SQSpace.sm2) {
                        SQAvatar(url: story.author.avatarUrl, name: story.author.displayName, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(story.isMine == true ? String(localized: "Ta story") : story.author.displayName)
                                .font(SQFont.body(14, .bold, relativeTo: .subheadline))
                                .foregroundStyle(SQColor.onGlass)
                            if let date = story.createdAt {
                                Text(date, format: .sqRelative)
                                    .font(SQFont.body(12, .regular, relativeTo: .caption))
                                    .foregroundStyle(SQColor.onGlass)
                            }
                        }
                    }
                }
                .buttonStyle(SQPressButtonStyle())
                .frame(minHeight: 44)
                .accessibilityLabel(SQElision.apply(String(localized: "Voir le profil de \(story.author.displayName)"), name: story.author.displayName))
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            HStack(spacing: SQSpace.xs) {
                if !waitingForVideo {
                    Button {
                        manuallyPaused.toggle()
                    } label: {
                        Image(systemName: manuallyPaused ? "play.fill" : "pause.fill")
                            .font(SQType.body(.semibold))
                            .foregroundStyle(SQColor.onGlass)
                            .frame(width: 44, height: 44)
                            .background(SQColor.glass, in: Circle())
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .accessibilityLabel(manuallyPaused ? "Reprendre la story" : "Mettre la story en pause")
                    .accessibilityIdentifier("story.pause")
                }
                // Feuille d'actions plutôt qu'un menu : son ouverture se voit, et la
                // story reste en pause pendant le choix.
                if let story = currentStory, story.isMine == true || reports != nil || onHideAuthor != nil {
                    Button {
                        showStoryActions = true
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(SQColor.onGlass)
                            .frame(width: 44, height: 44)
                            .background(SQColor.glass, in: Circle())
                            .overlay { Circle().strokeBorder(SQColor.glassLine, lineWidth: 1) }
                    }
                    .accessibilityLabel("Plus d’options")
                    .accessibilityIdentifier("story.more")
                    // Feuille d'actions Halo (lot UI 4) : l'action part une fois la feuille
                    // fermée, le signalement peut donc s'ouvrir à sa place.
                    .sqActionSheet(Text(verbatim: SQElision.apply(String(localized: "Story de \(story.author.displayName)"), name: story.author.displayName)), isPresented: $showStoryActions) {
                        if story.isMine == true {
                            // La feuille d'actions vaut confirmation, comme dans Photos.
                            SQActionSection {
                                SQAction("Supprimer la story", systemImage: "trash", role: .destructive) {
                                    Haptics.medium()
                                    onDelete(story)
                                    dismiss()
                                }
                            }
                        } else {
                            if let onHideAuthor {
                                SQActionSection {
                                    SQAction(SQElision.apply(String(localized: "Masquer les stories de \(story.author.displayName)"), name: story.author.displayName), systemImage: "eye.slash") { onHideAuthor(story) }
                                }
                            }
                            SQActionSection {
                                SQAction(Text("Bloquer \(story.author.displayName)"), subtitle: Text("Masque ses publications et son profil"),
                                         systemImage: "hand.raised", role: .destructive) { blockingAuthor = story.author }
                            }
                            if reports != nil {
                                SQActionSection {
                                    SQAction("Signaler la story", systemImage: "flag", role: .destructive) { reportedStory = story }
                                }
                            }
                        }
                    }
                }
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(SQColor.onGlass)
                        .frame(width: 44, height: 44)
                        .background(SQColor.glass, in: Circle())
                        .overlay { Circle().strokeBorder(SQColor.glassLine, lineWidth: 1) }
                }
                .accessibilityLabel("Fermer")
                .accessibilityIdentifier("story.close")
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.top, SQSpace.xs2)
        .sqClearsWindowCorner()
    }

    private let quickReactions = ["❤️", "🔥", "👏"]

    /// Légende d'une story photo, puis le relevé réseau joint en pastilles.
    @ViewBuilder
    private func storyDetails(for story: SocialStory) -> some View {
        let caption = story.mediaUrl == nil ? nil : story.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let pills = StorySignalSummary(metadata: story.metadata)?.pills ?? []
        if manuallyPaused || voiceOverOn {
            HStack(spacing: SQSpace.md) {
                Button(action: back) {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Story précédente")
                .accessibilityIdentifier("story.previous")
                .disabled(index == 0)
                Text("\(index + 1) / \(stories.count)").font(SQType.caption(.bold)).monospacedDigit()
                Button(action: forward) {
                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Story suivante")
                .accessibilityIdentifier("story.nextItem")
            }
            .buttonStyle(SQPressButtonStyle())
            .foregroundStyle(SQColor.onGlass)
            .background(SQColor.glassDense, in: Capsule())
        }
        if (caption?.isEmpty == false) || !pills.isEmpty {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                if let caption, !caption.isEmpty {
                    Text(verbatim: caption)
                        .font(SQFont.body(16, .semibold, relativeTo: .body))
                        .lineSpacing(3)
                        .foregroundStyle(SQColor.onGlass)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 4)
                }
                if !pills.isEmpty {
                    FlowRow(spacing: SQSpace.xs2) {
                        ForEach(pills, id: \.self) { pill in
                            Text(verbatim: pill)
                                .font(SQType.caption(.bold))
                                .foregroundStyle(SQColor.onGlass)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, SQSpace.sm2)
                                .frame(minHeight: 26)
                                .background(SQColor.onGlass.opacity(0.16), in: Capsule(style: .continuous))
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("story.signal")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SQSpace.lg)
            .padding(.bottom, SQSpace.md)
            .allowsHitTesting(false)
        }
        if let text = story.text, !text.isEmpty,
           text.count > 70 || text.contains("\n") || typeSize >= .xxLarge {
            Button { reading = true } label: {
                Label("Lire le texte", systemImage: "text.alignleft")
                    .font(SQType.subhead(.semibold))
                    .foregroundStyle(SQColor.onGlass)
                    .padding(.horizontal, SQSpace.md)
                    .frame(minHeight: 44)
                    .background(SQColor.glassDense, in: Capsule())
            }
            .accessibilityIdentifier("story.read")
        }
    }

    private var replyAffordance: some View {
        VStack(spacing: SQSpace.sm) {
            if replySubmission.sentStoryID == currentStory?.id {
                Label("Envoyé", systemImage: "checkmark.circle.fill")
                    .font(SQType.caption(.bold))
                    .foregroundStyle(SQColor.onGlass)
                    .padding(.horizontal, SQSpace.md)
                    .padding(.vertical, 6)
                    .background(SQColor.glassDense, in: Capsule())
                    .transition(.opacity.combined(with: .scale))
            }
            if replySubmission.failedStoryID == currentStory?.id {
                Label("Échec de l'envoi. Réessaie.", systemImage: "exclamationmark.circle.fill")
                    .font(SQType.caption(.bold))
                    .foregroundStyle(SQColor.onGlass)
                    .padding(.horizontal, SQSpace.md)
                    .padding(.vertical, SQSpace.sm)
                    .background(SQColor.glassDense, in: Capsule())
                    .accessibilityIdentifier("story.reply.error")
            }
            if replySubmission.isSending {
                ProgressView("Envoi…")
                    .tint(SQColor.onGlass)
                    .foregroundStyle(SQColor.onGlass)
                    .accessibilityIdentifier("story.reply.sending")
            }
            let quick = replySubmission.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let stacked = quick && (typeSize >= .xxLarge || viewWidth < 370)
            let axis = stacked ? AnyLayout(VStackLayout(spacing: SQSpace.xs)) : AnyLayout(HStackLayout(spacing: SQSpace.xs))
            axis {
                TextField("", text: $replySubmission.draft, prompt: Text(replyPrompt).foregroundColor(SQColor.onGlass))
                    .focused($replyFocused)
                    .accessibilityLabel(Text(verbatim: replyPrompt))
                    .accessibilityIdentifier("story.reply.input")
                    .disabled(replySubmission.isSending)
                    .font(SQFont.body(14, .regular, relativeTo: .body))
                    .foregroundStyle(SQColor.onGlass)
                    .tint(SQColor.onGlass)
                    .submitLabel(.send)
                    .onSubmit(sendReply)
                    .padding(.horizontal, SQSpace.lg)
                    .frame(minHeight: 44)
                    .background(SQColor.glass, in: Capsule())
                    .overlay {
                        Capsule(style: .continuous).strokeBorder(SQColor.onGlass.opacity(0.32), lineWidth: 1)
                    }
                if quick {
                    HStack(spacing: 0) {
                        ForEach(quickReactions, id: \.self) { emoji in
                            Button {
                                Haptics.light()
                                submitReply(emoji, clearDraftOnSuccess: false)
                            } label: {
                                Text(emoji)
                                    .font(.system(size: 24))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Réagir avec \(emoji)")
                            .disabled(replySubmission.isSending)
                        }
                    }
                } else {
                    Button(action: sendReply) {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(SQColor.onAccent)
                            .frame(width: 44, height: 44)
                            .background(SQColor.brandRed, in: Circle())
                    }
                    .accessibilityLabel("Envoyer")
                    .accessibilityIdentifier("story.reply.send")
                    .disabled(replySubmission.isSending)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            Text("Réponse privée, chiffrée de bout en bout")
                .font(SQType.caption)
                .foregroundStyle(SQColor.onGlass)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("story.reply.channel")
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.bottom, SQSpace.lg)
        .sqAnimation(SQMotion.snappy, value: replySubmission.draft.isEmpty)
        .sqAnimation(SQMotion.snappy, value: replySubmission.sentStoryID)
    }

    private var replyPrompt: String {
        guard let name = currentStory?.author.displayName, !name.isEmpty else { return String(localized: "Répondre…") }
        return String(localized: "Répondre à \(name)…")
    }

    /// Pied de ta propre story : « Vu par N » ; la suppression passe par ⋯.
    private var ownerFooter: some View {
        HStack {
            Button {
                Task { await loadViewers() }
                showViewers = true
            } label: {
                Label {
                    if let viewersCount {
                        Text("Vu par \(viewersCount)")
                    } else {
                        Text("Vu par…")
                    }
                } icon: {
                    Image(systemName: "eye")
                }
                .font(SQFont.body(14, .semibold, relativeTo: .subheadline))
                .foregroundStyle(SQColor.onGlass)
                .padding(.horizontal, SQSpace.lg)
                .frame(minHeight: 44)
                .background(SQColor.glassDense, in: Capsule())
            }
            .accessibilityLabel("Voir qui a vu la story")
            .accessibilityIdentifier("story.viewers")
            Spacer()
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.bottom, SQSpace.lg)
    }

    /// Nombre de vues de ta story ; un échec laisse « Vu par… ».
    private func loadViewersCount() async {
        viewersCount = nil
        guard let story = currentStory, story.isMine == true else { return }
        if let entries = try? await viewersProvider(story), !Task.isCancelled {
            viewersCount = entries.count
        }
    }

    private func loadViewers() async {
        guard let story = currentStory else { return }
        loadingViewers = true
        viewersError = nil
        do {
            viewers = try await viewersProvider(story)
            viewersCount = viewers.count
        } catch {
            if !error.isCancellation { viewersError = error.userFacingMessage }
        }
        loadingViewers = false
    }

    private func sendReply() {
        submitReply(replySubmission.draft, clearDraftOnSuccess: true)
    }

    private func submitReply(_ rawText: String, clearDraftOnSuccess: Bool) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let story = currentStory, !replySubmission.isSending else { return }
        performReply(story, text: text, clearDraftOnSuccess: clearDraftOnSuccess)
    }

    private func performReply(_ story: SocialStory, text: String, clearDraftOnSuccess: Bool) {
        Task {
            let delivered = await replySubmission.submit(storyID: story.id, text: text) { requestID in
                try await onSendReply(story, text, requestID)
            }
            guard delivered else { return }
            if clearDraftOnSuccess, currentStory?.id == story.id,
               replySubmission.draft.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                replySubmission.draft = ""
                replyFocused = false
            } else if clearDraftOnSuccess, drafts[story.id]?.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                drafts[story.id] = nil
            }
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            replySubmission.clearSuccess(storyID: story.id)
        }
    }

    private var currentStory: SocialStory? {
        guard index >= 0, index < stories.count else { return nil }
        return stories[index]
    }

    // MARK: - Minuteur de progression (sans polling)

    /// Le minuteur est suspendu (barre figée) dès que `deadline` est nil.
    private var timerPaused: Bool { deadline == nil }

    /// Conditions qui suspendent le minuteur : saisie clavier, feuilles/dialogues
    /// ouverts, ou VoiceOver actif (l'utilisateur avance manuellement, cf. A11Y-04).
    private var waitingForVideo: Bool {
        guard let story = currentStory, story.mediaUrl != nil, story.mediaKind?.lowercased().contains("video") == true else {
            return false
        }
        return (reduceMotion || voiceOverOn) && playedVideoID != story.id
    }

    private var shouldPause: Bool { contentPaused || voiceOverOn || waitingForVideo }

    /// Mêmes conditions sans VoiceOver : c'est aussi ce qui suspend la lecture
    /// d'une story vidéo (VoiceOver demande, lui, un lancement manuel).
    private var contentPaused: Bool {
        scenePhase != .active || manuallyPaused || reading || replyFocused || replySubmission.isSending
            || replySubmission.failedStoryID == currentStory?.id
            || showViewers
            || isHolding || reportedStory != nil || showStoryActions || blockingAuthor != nil
    }

    /// Secondes écoulées sur la story courante à l'instant `now`.
    private func currentElapsed(now: Date) -> Double {
        if let deadline {
            return min(duration, max(0, duration - deadline.timeIntervalSince(now)))
        }
        if let pausedRemaining {
            return min(duration, max(0, duration - pausedRemaining))
        }
        return 0
    }

    private func fillRatio(for i: Int, now: Date) -> Double {
        if i < index { return 1 }
        if i > index { return 0 }
        // Sous VoiceOver, aucun minuteur : la barre active est montrée pleine.
        if voiceOverOn { return 1 }
        return currentElapsed(now: now) / duration
    }

    /// Démarre (ou redémarre) la story courante : marque « vue » puis arme le
    /// minuteur — sauf si une pause est déjà active (clavier/feuille/VoiceOver).
    private func startStory() {
        guard let story = currentStory else { return }
        onMarkViewed(story)
        if shouldPause {
            pausedRemaining = duration
            deadline = nil
        } else {
            pausedRemaining = nil
            deadline = Date().addingTimeInterval(duration)
        }
    }

    /// Gèle le temps restant et suspend l'auto-avancement.
    private func pause() {
        guard let deadline else { return }
        pausedRemaining = max(0, deadline.timeIntervalSinceNow)
        self.deadline = nil
    }

    /// Reprend le décompte à partir du temps restant gelé.
    private func resume() {
        guard let pausedRemaining else { return }
        deadline = Date().addingTimeInterval(pausedRemaining)
        self.pausedRemaining = nil
    }

    /// Label VoiceOver du média d'une story (aucun n'existait auparavant, A11Y-04).
    private func mediaLabel(for story: SocialStory) -> String {
        if let text = story.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return SQElision.apply(String(localized: "Story de \(story.author.displayName) : \(text)"), name: story.author.displayName)
        }
        return SQElision.apply(String(localized: "Story de \(story.author.displayName)"), name: story.author.displayName)
    }

    private func forward() {
        if index < stories.count - 1 { selectedID = stories[index + 1].id } else { dismiss() }
    }
    private func back() {
        if index > 0 { selectedID = stories[index - 1].id }
    }
}

/// Règle du toucher qui suit une pause : lever le doigt après une pause ne change pas de story.
enum StoryHoldTap {
    static func allowsNavigation(isHolding: Bool, holdJustEnded: Bool) -> Bool {
        !isHolding && !holdJustEnded
    }
}

/// Après le blocage d'un auteur : la story d'une autre personne (la suivante, sinon la précédente).
enum StoryBlockNavigation {
    static func nextStoryID(afterBlocking userId: String, in stories: [SocialStory], currentID: String?) -> String? {
        guard let currentID, let current = stories.firstIndex(where: { $0.id == currentID }) else {
            return stories.first(where: { $0.author.id != userId })?.id
        }
        if let next = stories[(current + 1)...].first(where: { $0.author.id != userId }) { return next.id }
        return stories[..<current].last(where: { $0.author.id != userId })?.id
    }
}

/// Lecteur d'une story vidéo : plein cadre, sans contrôles (le viewer garde ses
/// gestes). La lecture démarre seule, sauf avec Réduire les animations ou
/// VoiceOver, où un bouton la lance ; elle suit les pauses du viewer.
private struct StoryVideoPlayer: View {
    let url: URL
    let thumbnail: URL?
    let showsWholePicture: Bool
    let isPaused: Bool
    /// Faux sous VoiceOver : la lecture attend un geste.
    let autoplays: Bool
    let label: String
    let cacheScope: ImageCacheScope
    let onStart: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var model: StoryVideoModel
    @State private var userStarted = false

    init(url: URL, thumbnail: URL?, showsWholePicture: Bool, isPaused: Bool, autoplays: Bool, label: String,
         cacheScope: ImageCacheScope, onStart: @escaping () -> Void) {
        self.cacheScope = cacheScope
        self.onStart = onStart
        self.url = url
        self.thumbnail = thumbnail
        self.showsWholePicture = showsWholePicture
        self.isPaused = isPaused
        self.autoplays = autoplays
        self.label = label
        _model = StateObject(wrappedValue: StoryVideoModel(url: url))
    }

    private var needsStart: Bool { (reduceMotion || !autoplays) && !userStarted }
    private var shouldPlay: Bool { !needsStart && !isPaused && !model.failed }

    var body: some View {
        ZStack {
            Color.black
            // La vignette reste dessous jusqu'à la première image de la vidéo.
            if let thumbnail {
                RemoteImage(url: thumbnail, maxDimension: 1400, contentMode: showsWholePicture ? .fit : .fill,
                            cacheScope: cacheScope, showsFailureUI: false) {
                    Color.black
                }
            }
            if !model.failed {
                StoryPlayerLayerView(player: model.player, gravity: showsWholePicture ? .resizeAspect : .resizeAspectFill)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(Text("Vidéo"))
        .overlay {
            if model.failed {
                Label("Vidéo indisponible", systemImage: "exclamationmark.triangle.fill")
                    .font(SQType.subhead(.semibold))
                    .foregroundStyle(SQColor.onGlass)
                    .padding(.horizontal, SQSpace.lg)
                    .frame(minHeight: 44)
                    .background(SQColor.glassDense, in: Capsule())
            } else if needsStart {
                Button {
                    userStarted = true
                    onStart()
                } label: {
                    Label("Lire la vidéo", systemImage: "play.fill")
                        .font(SQType.subhead(.semibold))
                        .foregroundStyle(SQColor.onGlass)
                        .padding(.horizontal, SQSpace.lg)
                        .frame(minHeight: 44)
                        .background(SQColor.glassDense, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .onAppear { model.setPlaying(shouldPlay) }
        .onChangeCompat(of: shouldPlay) { _, playing in model.setPlaying(playing) }
        .onDisappear { model.setPlaying(false) }
    }
}

@MainActor
private final class StoryVideoModel: ObservableObject {
    @Published private(set) var failed = false
    let player: AVPlayer
    private var statusObservation: NSKeyValueObservation?

    init(url: URL) {
        let item = AVPlayerItem(url: url)
        player = AVPlayer(playerItem: item)
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in self?.failed = true }
        }
    }

    func setPlaying(_ playing: Bool) {
        if playing { player.play() } else { player.pause() }
    }
}

/// Couche AVPlayerLayer plein cadre, hors des gestes du viewer.
private struct StoryPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let gravity: AVLayerVideoGravity

    func makeUIView(context: Context) -> StoryPlayerContainer {
        let view = StoryPlayerContainer()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = gravity
        return view
    }

    func updateUIView(_ view: StoryPlayerContainer, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
        view.playerLayer.videoGravity = gravity
    }
}

private final class StoryPlayerContainer: UIView {
    let playerLayer = AVPlayerLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }
}

/// Relevé réseau joint à une story (`metadata.signal`, sinon à plat), en
/// pastilles : « SFR · 5G », puis la qualité du signal.
struct StorySignalSummary: Equatable {
    let operatorName: String?
    let technology: String?
    let rsrp: Double?

    init?(metadata: [String: JSONValue]?) {
        guard let metadata else { return nil }
        var fields = metadata
        if case .object(let nested)? = metadata["signal"] { fields = nested }
        else if case .object(let nested)? = metadata["radioSnapshot"] { fields = nested }
        func string(_ key: String) -> String? {
            guard case .string(let value)? = fields[key] else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        operatorName = string("operator")
        technology = (string("technology") ?? string("networkType"))?.uppercased()
        if case .number(let value)? = fields["rsrp"] { rsrp = value } else { rsrp = nil }
        if operatorName == nil, technology == nil, rsrp == nil { return nil }
    }

    var pills: [String] {
        var result: [String] = []
        let network = [operatorName, technology].compactMap { $0 }.joined(separator: " · ")
        if !network.isEmpty { result.append(network) }
        if let quality { result.append(quality) }
        return result
    }

    private var quality: String? {
        switch SQQualityScale.Signal(dbm: rsrp, technology: technology) {
        case .excellent: return String(localized: "Signal excellent")
        case .good: return String(localized: "Signal bon")
        case .fair: return String(localized: "Signal moyen")
        case .weak: return String(localized: "Signal faible")
        case .poor: return String(localized: "Signal très faible")
        case .noService: return String(localized: "Sans réseau")
        case .unknown: return nil
        }
    }
}

/// Feuille « Vu par N » (façon Instagram) : liste des utilisateurs + instant de vue.
private struct StoryViewersSheet: View {
    let viewers: [StoryViewerEntry]
    let isLoading: Bool
    var errorMessage: String?
    var retry: () -> Void = {}

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    SQSpinner().tint(SQColor.brandRed)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, viewers.isEmpty {
                    ErrorStateView(title: "Vues indisponibles", message: errorMessage, retry: retry)
                        .padding(SQSpace.lg)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewers.isEmpty {
                    EmptyStateView(title: "Personne pour l'instant", message: "Les vues apparaîtront ici.", systemImage: "eye")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(viewers) { entry in
                            HStack(spacing: SQSpace.md) {
                                SQAvatar(url: entry.user.avatarUrl, name: entry.user.displayName, size: 36)
                                Text(entry.user.displayName).foregroundStyle(SQColor.label)
                                Spacer()
                                if let viewedAt = entry.viewedAt {
                                    Text(viewedAt, format: .sqRelative)
                                        .font(SQType.caption)
                                        .foregroundStyle(SQColor.labelSecondary)
                                }
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .signalQuestBackground()
            // « Vu par 0 » serait faux pendant le chargement ou après un échec.
            .sqSheetBar(isLoading || (errorMessage != nil && viewers.isEmpty)
                ? Text("Vu par…") : Text("Vu par \(viewers.count)"),
                closeIdentifier: "story.viewers.close")
        }
        .presentationDetents([.medium, .large])
    }
}

enum StoryReplyDeliveryError: Error {
    case unavailable
    case conversationUnavailable
    case notSent
}

/// La réponse ne part que dans le tête-à-tête avec l'auteur, jamais dans un
/// groupe ni chez un tiers. Chiffré ou non : un tête-à-tête d'avant la bascule
/// passe au chiffrement automatique avant l'envoi.
enum StoryReplyChannelPolicy {
    static func accepts(_ conversation: MessageConversation, authorID: String, currentUserID: String) -> Bool {
        guard authorID != currentUserID, !conversation.isGroup else { return false }
        let participants = Set(conversation.participants.map(\.userId))
        return participants == Set([authorID, currentUserID])
    }
}

/// Garde le même identifiant lors d'un réessai si le serveur a pu accepter le
/// message avant qu'une réponse réseau soit perdue. « Envoyé » exige un ACK.
@MainActor
final class StoryReplySubmission: ObservableObject {
    @Published var draft = ""
    @Published private(set) var isSending = false
    @Published private(set) var sentStoryID: String?
    @Published private(set) var failedStoryID: String?

    private var pending: (storyID: String, text: String, requestID: String)?

    func submit(
        storyID: String,
        text: String,
        send: @MainActor (String) async throws -> Void
    ) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return false }
        let requestID: String
        if let pending, pending.storyID == storyID, pending.text == trimmed {
            requestID = pending.requestID
        } else {
            requestID = "ios-story-reply-\(UUID().uuidString.lowercased())"
        }
        pending = (storyID, trimmed, requestID)
        isSending = true
        sentStoryID = nil
        failedStoryID = nil
        defer { isSending = false }

        do {
            try await send(requestID)
            pending = nil
            sentStoryID = storyID
            return true
        } catch {
            failedStoryID = storyID
            return false
        }
    }

    func clearSuccess(storyID: String) {
        if sentStoryID == storyID { sentStoryID = nil }
    }

    func clearFeedback() {
        sentStoryID = nil
        failedStoryID = nil
    }
}
