import Combine
import SwiftUI
import PhotosUI

/// Ce que le serveur joindra à une story « Réseau » : le dernier relevé de moins de 3 minutes,
/// et seulement si « Mes données radio » est activé.
enum StoryRadioAvailability: Equatable {
    case ready
    case sharingOff
    case noRecentReading
}

/// Source du relevé réseau joignable (le service de présence).
@MainActor
protocol StoryRadioSharing: AnyObject {
    func storyRadioAvailability() -> StoryRadioAvailability
    /// Envoie un relevé frais si besoin, puis dit ce qui est joignable.
    func refreshRadioForStory() async -> StoryRadioAvailability
}

/// Cadenas des durées réservées à Premium : jamais tant que les droits ne sont pas lus.
enum StoryTTLPolicy {
    static func showsLock(hours: Int, isPremium: Bool, rightsKnown: Bool) -> Bool {
        hours != 24 && rightsKnown && !isPremium
    }
}

/// Audience d'une story (parité Android). Mappe sur la `visibility` backend.
enum StoryAudience: String, CaseIterable, Identifiable, Hashable {
    case publicAll = "public"
    case friends = "friends"
    case closeFriends = "close_friends"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .publicAll: return String(localized: "Public")
        case .friends: return String(localized: "Amis")
        case .closeFriends: return String(localized: "Proches")
        }
    }
}

/// Fond d'une story sans média, commun aux trois apps : contracts/social/story-background-v1.json
/// (figé le 04/11). La clé part telle quelle ; les couleurs et l'encre sont celles du contrat,
/// sauf `brand`, résolu au thème de celui qui regarde.
enum StoryBackground: String, CaseIterable, Identifiable {
    case brand, ocean, sunset, berry, violet, forest, night, nuit, creme, brique, olive, ambre, encre

    var id: String { rawValue }

    /// Ce qu'une story porte : une clé du contrat, un ancien `#RRGGBB` écrit par iOS
    /// (sans casse), sinon `brand`, sans jamais d'erreur.
    init(stored raw: String?) {
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self = Self(rawValue: value) ?? Self.legacyHex[value.uppercased()] ?? .brand
    }

    /// `legacyHex` du contrat : les six fonds écrits par iOS avant lui.
    static let legacyHex: [String: StoryBackground] = [
        "#191410": .nuit, "#F3EDE2": .creme, "#B04A3C": .brique,
        "#606B46": .olive, "#85602B": .ambre, "#332818": .encre,
    ]

    /// Encres `light` et `dark` du contrat.
    static let lightInk: UInt32 = 0xFFFFFF
    static let darkInk: UInt32 = 0x1C201E

    /// Bornes du dégradé (égales pour un aplat) et encre. `brand` reprend le carmin Halo
    /// du web, en dégradé : 7,47:1 au moins en clair, 4,78:1 en sombre.
    func palette(_ scheme: ColorScheme) -> (from: UInt32, to: UInt32, ink: UInt32) {
        switch self {
        case .brand:
            return scheme == .dark ? (0xFF5C7A, 0xFF3D60, Self.darkInk) : (0xA8123A, 0x8A0E30, Self.lightInk)
        case .ocean: return (0x0A74A6, 0x00507A, Self.lightInk)
        case .sunset: return (0xC2410C, 0x9A3412, Self.lightInk)
        case .berry: return (0xC0246B, 0x8B355B, Self.lightInk)
        case .violet: return (0x7B4FD6, 0x5B3F94, Self.lightInk)
        case .forest: return (0x188038, 0x14532D, Self.lightInk)
        case .night: return (0x1E293B, 0x0B1014, Self.lightInk)
        case .nuit: return (0x191410, 0x191410, Self.lightInk)
        case .creme: return (0xF3EDE2, 0xF3EDE2, Self.darkInk)
        case .brique: return (0xB04A3C, 0xB04A3C, Self.lightInk)
        case .olive: return (0x606B46, 0x606B46, Self.lightInk)
        case .ambre: return (0x85602B, 0x85602B, Self.lightInk)
        case .encre: return (0x332818, 0x332818, Self.lightInk)
        }
    }

    /// Extrémités de `linear-gradient(160deg, …)` en CSS, sur la taille réelle du cadre :
    /// la ligne passe par le centre et mesure |w·sin θ| + |h·cos θ|, jamais coin à coin.
    static func gradientPoints(in size: CGSize, angleDeg: Double = 160) -> (start: UnitPoint, end: UnitPoint) {
        guard size.width > 0, size.height > 0 else { return (.top, .bottom) }
        let theta = angleDeg * .pi / 180
        let dx = sin(theta), dy = -cos(theta)
        let half = (abs(size.width * dx) + abs(size.height * dy)) / 2
        let ux = dx * half / size.width, uy = dy * half / size.height
        return (UnitPoint(x: 0.5 - ux, y: 0.5 - uy), UnitPoint(x: 0.5 + ux, y: 0.5 + uy))
    }

    var label: String {
        switch self {
        case .brand: return "SignalQuest"
        case .ocean: return String(localized: "Océan")
        case .sunset: return String(localized: "Coucher de soleil")
        case .berry: return String(localized: "Baie")
        case .violet: return String(localized: "Violet")
        case .forest: return String(localized: "Forêt")
        case .night: return String(localized: "Minuit")
        case .nuit: return String(localized: "Nuit")
        case .creme: return String(localized: "Crème")
        case .brique: return String(localized: "Brique")
        case .olive: return String(localized: "Olive")
        case .ambre: return String(localized: "Ambre")
        case .encre: return String(localized: "Encre")
        }
    }
}

/// Un fond de story peint comme le contrat le décrit, à toute taille (pastille ou plein écran).
struct StoryBackgroundFill: View {
    let background: StoryBackground
    let scheme: ColorScheme

    var body: some View {
        let palette = background.palette(scheme)
        GeometryReader { proxy in
            let points = StoryBackground.gradientPoints(in: proxy.size)
            LinearGradient(colors: [Color(hex: palette.from), Color(hex: palette.to)],
                           startPoint: points.start, endPoint: points.end)
        }
    }
}

@MainActor
final class StoryComposerViewModel: ObservableObject {
    /// Plafond du schéma serveur (`POST /api/social/stories`) : au-delà, la story
    /// entière est refusée (400 INVALID_STORY, sans détail).
    nonisolated static let maxTextLength = 1200
    @Published var text: String = "" {
        didSet {
            let clamped = Self.clampedCaption(text)
            if clamped != text { text = clamped }
        }
    }
    @Published var selectedItem: PhotosPickerItem?
    @Published var previewImage: UIImage?
    @Published private(set) var loadingPhoto = false
    @Published var isSending = false
    @Published var errorMessage: String?
    @Published var didPublish = false
    /// Story renvoyée par le serveur : le fil l'insère sans attendre le
    /// prochain rechargement (SOC-34).
    @Published var publishedStory: SocialStory?
    /// Durée d'affichage de la story (autorisée : 5/10/15 s).
    @Published var displayDuration: Int = 10

    // Audience avancée.
    @Published var audience: StoryAudience = .friends
    @Published var ttlHours: Int = 24
    @Published var hiddenUserIds: Set<String> = []
    /// Joint le relevé radio courant : c'est ce qui fait une story « signal ».
    /// Le serveur accepte alors une story SANS texte ni image — exactement le
    /// cas d'usage, partager sa couverture.
    @Published var attachRadio = false
    /// Vérifie le relevé réseau avant de l'annoncer ; sans source, l'outil joint comme avant.
    var radioSource: StoryRadioSharing?
    @Published private(set) var checkingRadio = false
    @Published var closeFriendIds: Set<String> = []
    /// Fond d'une story sans photo ; ignoré dès qu'une photo est choisie.
    @Published var background: StoryBackground = .brand
    /// La liste d'amis proches est-elle bien revenue du serveur, et dans quel état ?
    /// Sans cela, une liste vide (chargement raté) serait enregistrée à la fermeture
    /// de l'éditeur et effacerait la vraie.
    private(set) var closeFriendsLoaded = false
    private var savedCloseFriendIds: Set<String> = []
    @Published var friends: [Friend] = []
    @Published var showHideEditor = false
    @Published var showCloseFriendsEditor = false

    /// Octets choisis, conservés seulement pour l'aperçu. Le service les
    /// ré-encode sans métadonnées avant tout envoi réseau.
    private var pickedImageData: Data?
    /// Média déjà téléversé pour ces octets : un nouvel essai le réutilise au lieu de renvoyer la
    /// photo. Ignoré dès que la photo change (octets différents).
    private var uploadedMedia: (data: Data, upload: StoryUpload)?
    /// Clé anti-doublon du brouillon, la même à chaque nouvel essai de la même story.
    private var publishKey = DraftIdempotencyKey()
    /// Photo choisie avant retouche, et ses octets : rouvrir « Modifier » repart d'elle.
    private(set) var editSource: UIImage?
    private var originalImageData: Data?
    private(set) var photoEdits = PhotoEdits()
    private let service: StoriesServicing
    private let friendsService: FriendsServicing
    init(service: StoriesServicing, friendsService: FriendsServicing) {
        self.service = service
        self.friendsService = friendsService
    }

    /// Coupe la légende au plafond du serveur. Le serveur compte comme JavaScript,
    /// en unités UTF-16 : un emoji peut en valoir quatre. On coupe entre deux
    /// caractères, jamais au milieu d'un emoji.
    nonisolated static func clampedCaption(_ value: String) -> String {
        guard value.utf16.count > maxTextLength else { return value }
        var result = ""
        var units = 0
        for character in value {
            let size = character.utf16.count
            if units + size > maxTextLength { break }
            result.append(character)
            units += size
        }
        return result
    }

    /// Charge les amis (sélecteurs) + la liste actuelle d'amis proches. Échec
    /// silencieux : les sélecteurs restent simplement vides.
    func loadAudience() async {
        async let friendsResult = try? friendsService.list()
        async let closeResult = try? service.closeFriends()
        friends = (await friendsResult) ?? []
        if let close = await closeResult {
            closeFriendIds = Set(close.map(\.id))
            savedCloseFriendIds = closeFriendIds
            closeFriendsLoaded = true
        }
    }

    /// Photo prise avec l'appareil (E4) : même chemin qu'une photo de la photothèque.
    func loadCapturedPhoto(_ data: Data) {
        guard let image = ImagePipeline.downsample(data: data, maxPixel: 1600) else {
            errorMessage = String(localized: "Photo illisible")
            return
        }
        selectedItem = nil
        loadingPhoto = false
        errorMessage = nil
        previewImage = image
        pickedImageData = data
        editSource = image
        originalImageData = data
        photoEdits = PhotoEdits()
    }

    func loadPickerImage() async {
        guard let item = selectedItem else { return }
        loadingPhoto = true
        errorMessage = nil
        defer { if selectedItem == item { loadingPhoto = false } }
        do {
            let loaded = try await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled, selectedItem == item else { return }
            guard let data = loaded, let image = ImagePipeline.downsample(data: data, maxPixel: 1600) else {
                errorMessage = String(localized: "Photo illisible")
                return
            }
            previewImage = image
            pickedImageData = data
            editSource = image
            originalImageData = data
            photoEdits = PhotoEdits()
        } catch {
            if selectedItem == item, !error.isCancellation { errorMessage = error.userFacingMessage }
        }
    }

    /// Retouches (« Modifier ») : c'est la copie retouchée qui s'affiche et part ;
    /// l'original et les retouches restent, pour rouvrir l'éditeur sans rien perdre.
    func applyEdits(_ image: UIImage, _ edits: PhotoEdits) {
        photoEdits = edits
        if edits.isIdentity, let editSource, let originalImageData {
            previewImage = editSource
            pickedImageData = originalImageData
            return
        }
        guard let data = image.jpegData(compressionQuality: 0.92) else { return }
        previewImage = image
        pickedImageData = data
    }

    var hasPhoto: Bool { pickedImageData != nil }

    /// Retire la photo : la story redevient une story texte, sur son fond.
    func removePhoto() {
        selectedItem = nil
        loadingPhoto = false
        errorMessage = nil
        previewImage = nil
        pickedImageData = nil
        editSource = nil
        originalImageData = nil
        photoEdits = PhotoEdits()
    }

    /// Persiste la liste d'amis proches (PUT). Appelé à la fermeture de l'éditeur,
    /// seulement si la liste du serveur a été lue ET que tu l'as modifiée.
    func saveCloseFriends() async {
        guard closeFriendsLoaded, closeFriendIds != savedCloseFriendIds else { return }
        let ids = closeFriendIds
        do {
            _ = try await service.setCloseFriends(userIds: Array(ids))
            savedCloseFriendIds = ids
        } catch { if !error.isCancellation { errorMessage = error.userFacingMessage } }
    }

    /// Quelque chose se perdrait en quittant : photo, texte ou retouche.
    var hasDraft: Bool {
        pickedImageData != nil || !photoEdits.isIdentity
            || text.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty != nil
    }

    nonisolated static func radioMessage(for availability: StoryRadioAvailability) -> String? {
        switch availability {
        case .ready: return nil
        case .sharingOff:
            return String(localized: "Ton relevé réseau ne peut pas être joint : « Mes données radio » est désactivé. Active-le dans Confidentialité, puis réessaie.")
        case .noRecentReading:
            return String(localized: "Aucun relevé réseau récent. Vérifie que tu es sur le réseau mobile, attends quelques secondes, puis réessaie.")
        }
    }

    /// Outil « Réseau » : il ne s'allume que si un relevé est vraiment joignable.
    func toggleRadio() async {
        if attachRadio { attachRadio = false; return }
        guard let radioSource else { attachRadio = true; return }
        guard !checkingRadio else { return }
        checkingRadio = true
        defer { checkingRadio = false }
        let availability = await radioSource.refreshRadioForStory()
        if let message = Self.radioMessage(for: availability) {
            errorMessage = message
        } else {
            errorMessage = nil
            attachRadio = true
        }
    }

    /// Un texte, une photo ou un relevé réseau suffit à faire une story, comme côté serveur.
    var canPublish: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty != nil || pickedImageData != nil || attachRadio
    }

    func publish() async {
        let caption = text.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        guard canPublish, !isSending, !loadingPhoto else { return }
        isSending = true
        errorMessage = nil
        defer { isSending = false }
        // Le relevé annoncé peut avoir vieilli pendant la rédaction : on ne l'envoie pas sans lui.
        if attachRadio, let radioSource {
            let availability = await radioSource.refreshRadioForStory()
            if let message = Self.radioMessage(for: availability) {
                attachRadio = false
                errorMessage = message
                Haptics.error()
                return
            }
        }
        do {
            var mediaUrl: URL?
            var thumbnailUrl: URL?
            if let data = pickedImageData {
                let upload: StoryUpload
                if let uploadedMedia, uploadedMedia.data == data {
                    upload = uploadedMedia.upload
                } else {
                    upload = try await service.uploadMedia(data: data)
                    uploadedMedia = (data, upload)
                }
                mediaUrl = upload.url
                thumbnailUrl = upload.thumbnailUrl
            }
            let key = publishKey.key(prefix: "story", parts: [
                caption ?? "", mediaUrl?.absoluteString ?? "", String(displayDuration), audience.rawValue,
                String(ttlHours), hiddenUserIds.sorted().joined(separator: ","),
                mediaUrl == nil ? background.rawValue : "", attachRadio ? "radio" : "",
            ])
            publishedStory = try await service.create(
                text: caption,
                mediaUrl: mediaUrl,
                thumbnailUrl: thumbnailUrl,
                mediaKind: mediaUrl != nil ? "image" : nil,
                displayDurationSeconds: displayDuration,
                visibility: audience.rawValue,
                ttlHours: ttlHours,
                hiddenUserIds: Array(hiddenUserIds),
                background: mediaUrl == nil ? background.rawValue : nil,
                attachRadio: attachRadio,
                metadata: nil,
                idempotencyKey: key
            )
            publishKey.clear()
            uploadedMedia = nil
            didPublish = true
            Haptics.success()
        } catch {
            guard !error.isCancellation else { return }
            // Refus définitif : clé neuve au prochain essai, et le média est renvoyé (il a pu être refusé).
            if publishKey.release(after: error) { uploadedMedia = nil }
            // Seul le refus 403 PREMIUM_REQUIRED parle de Premium : toute erreur
            // (réseau, 429, 500) s'affichait « Durée longue réservée aux comptes
            // Premium » dès qu'une durée autre que 24 h était choisie (SOC-34).
            if case APIError.http(403, let code, _, _, _) = error, code == "PREMIUM_REQUIRED" {
                errorMessage = String(localized: "Durée longue réservée aux comptes Premium.")
            } else {
                errorMessage = error.userFacingMessage
            }
            Haptics.error()
        }
    }
}

/// Création d'une story en deux temps, plein écran : d'abord la story telle que les autres
/// la verront (photo ou fond, légende par-dessus, relevé joint), puis « Partager »
/// (audience et options). Choix d'Alexandre du 02/11 : le contenu avant les réglages.
struct StoryComposer: View {
    @StateObject private var model: StoryComposerViewModel
    @EnvironmentObject private var services: AppServices
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Thème de l'auteur, lu au-dessus du noir imposé à l'écran : il résout le fond `brand`.
    @Environment(\.colorScheme) private var viewerScheme
    @State private var step: Step = .create
    @State private var showPremiumPaywall = false
    @State private var showPhotoEditor = false
    @State private var showsCamera = false
    @State private var confirmsDiscard = false
    @State private var entitlementsTick = 0
    @FocusState private var captionFocused: Bool

    private let author: AuthUser?
    private let onPublished: (SocialStory) -> Void

    private enum Step { case create, share }

    init(
        service: StoriesServicing,
        friendsService: FriendsServicing,
        author: AuthUser? = nil,
        onPublished: @escaping (SocialStory) -> Void = { _ in }
    ) {
        _model = StateObject(wrappedValue: StoryComposerViewModel(service: service, friendsService: friendsService))
        self.author = author
        self.onPublished = onPublished
    }

    var body: some View {
        ZStack {
            switch step {
            case .create:
                createStep
                    .transition(.opacity)
            case .share:
                shareStep
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
            }
        }
        .task(id: model.selectedItem) { await model.loadPickerImage() }
        .sqCover(isPresented: $showPhotoEditor) {
            if let image = model.editSource ?? model.previewImage {
                // Une story est verticale : le cadre 9:16 est imposé.
                PhotoEditorView(image: image, edits: model.photoEdits, fixedAspect: 9 / 16) { edited, edits in
                    model.applyEdits(edited, edits)
                }
                // Même noir que la story : l'éditeur ne s'allume pas en crème au-dessus.
                .environment(\.colorScheme, .dark)
            }
        }
        .sqCover(isPresented: $showsCamera) {
            CameraCapturePicker(isPresented: $showsCamera) { model.loadCapturedPhoto($0) }
                .ignoresSafeArea()
        }
        .task {
            model.radioSource = services.livePresence
            await model.loadAudience()
            await services.entitlements.refreshBackendSnapshot()
        }
        // Les durées lisent les droits du magasin : la vue se relit quand ils changent.
        .onReceive(services.entitlements.objectWillChange.receive(on: DispatchQueue.main)) { _ in entitlementsTick += 1 }
        // Alerte plutôt que feuille d'actions : « Continuer » doit rester lisible à côté d'« Abandonner ».
        .alert("Abandonner cette story ?", isPresented: $confirmsDiscard) {
            Button("Abandonner", role: .destructive) { dismiss() }
            Button("photoEditor.keepEditing", role: .cancel) {}
        } message: {
            Text("Ta photo, ton texte et tes retouches seront perdus.")
        }
        .interactiveDismissDisabled(model.hasDraft)
        .sqPresent(isPresented: $model.showHideEditor) {
            FriendMultiSelectSheet(title: "Masquer à…", friends: model.friends, selected: $model.hiddenUserIds)
        }
        // Enregistré à toute fermeture, « OK » ou glissement : seul « OK »
        // enregistrait, et le serveur gardait l'ancienne liste (AF-FIL-14).
        .sqPresent(isPresented: $model.showCloseFriendsEditor, onDismiss: {
            Task { await model.saveCloseFriends() }
        }) {
            FriendMultiSelectSheet(title: "Amis proches", friends: model.friends, selected: $model.closeFriendIds) {}
        }
        .sqPresent(isPresented: $showPremiumPaywall) {
            NavigationStack {
                PaywallView(
                    store: services.entitlements,
                    entryPoint: .premiumFeature("Durée personnalisée des stories")
                )
            }
            .presentationDetents([.large])
        }
    }

    private func go(to next: Step) {
        captionFocused = false
        Haptics.light()
        withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { step = next }
    }

    // MARK: - Étape 1 : la story

    private var createStep: some View {
        VStack(spacing: SQSpace.sm) {
            canvasTopBar
            StoryCanvas(model: model, author: author, editable: true, viewerScheme: viewerScheme, captionFocused: $captionFocused)
                .padding(.horizontal, SQSpace.md)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(-1)
                .overlay {
                    if model.loadingPhoto {
                        SQSpinner()
                            .tint(SQColor.onInk)
                            .padding(SQSpace.lg)
                            .background(SQColor.label, in: Circle())
                            .accessibilityLabel("Chargement de la photo")
                    }
                }
            if captionFocused {
                Text(verbatim: "\(model.text.utf16.count) / \(StoryComposerViewModel.maxTextLength)")
                    .font(SQType.caption(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(SQColor.ink2)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, SQSpace.lg)
                    .accessibilityIdentifier("story.caption.count")
            } else {
                if !model.hasPhoto { backgroundPicker }
                if let error = model.errorMessage {
                    SQInlineError(message: error).padding(.horizontal, SQSpace.lg)
                } else if !model.canPublish {
                    Text(verbatim: emptyHint)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, SQSpace.lg)
                        .fixedSize(horizontal: false, vertical: true)
                }
                toolBar
            }
        }
        .padding(.top, SQSpace.xs)
        .padding(.bottom, SQSpace.sm)
        .sqAnimation(SQMotion.standard, value: model.background)
        .sqAnimation(SQMotion.standard, value: model.hasPhoto)
        .sqAnimation(SQMotion.standard, value: captionFocused)
        .background { SQPageSurface().ignoresSafeArea() }
    }

    private var canvasTopBar: some View {
        HStack(spacing: SQSpace.sm) {
            SQIconButton("xmark", label: "Annuler", identifier: "story.composer.close") {
                if model.hasDraft { confirmsDiscard = true } else { dismiss() }
            }
            Text("Ta story")
                .font(SQType.title)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .sqHeader()
            Spacer(minLength: 0)
            if captionFocused {
                SQSheetActionButton("OK", identifier: "story.caption.done") { captionFocused = false }
            } else if model.hasPhoto {
                SQIconButton("slider.horizontal.3", label: "Modifier la photo", identifier: "story.edit") {
                    showPhotoEditor = true
                }
                .disabled(model.loadingPhoto)
                SQIconButton("trash", label: "Retirer la photo", identifier: "story.removePhoto") {
                    Haptics.light()
                    model.removePhoto()
                }
            }
        }
        .padding(.horizontal, SQSpace.lg)
    }

    /// Les treize fonds du contrat, touchables sous la story ; la rangée défile.
    private var backgroundPicker: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: SQSpace.xs) {
                    ForEach(StoryBackground.allCases) { background in
                        Button {
                            Haptics.selection()
                            model.background = background
                        } label: {
                            StoryBackgroundFill(background: background, scheme: viewerScheme)
                                .clipShape(Circle())
                                .frame(width: 30, height: 30)
                                .overlay(Circle().strokeBorder(SQColor.separator, lineWidth: 1))
                                .overlay {
                                    if model.background == background {
                                        Circle().strokeBorder(SQColor.label, lineWidth: 2.5).padding(-5)
                                    }
                                }
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(background)
                        .accessibilityLabel(Text(verbatim: background.label))
                        .accessibilityAddTraits(model.background == background ? .isSelected : [])
                    }
                }
                .padding(.horizontal, SQSpace.sm)
            }
            .onAppear { proxy.scrollTo(model.background, anchor: .center) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Fond de la story"))
        .accessibilityIdentifier("story.backgrounds")
    }

    private var toolBar: some View {
        // Aux tailles d'accessibilité, « Suivant » passe sur sa ligne : sinon il sortait de l'écran.
        let stacked = dynamicTypeSize >= .xLarge
        return VStack(spacing: SQSpace.sm) {
            HStack(alignment: .center, spacing: SQSpace.xs) {
                tools
                if !stacked {
                    Spacer(minLength: SQSpace.sm)
                    nextButton.fixedSize()
                }
            }
            if stacked { nextButton }
        }
        .padding(.horizontal, SQSpace.md)
    }

    @ViewBuilder
    private var tools: some View {
        PhotosPicker(selection: $model.selectedItem, matching: .images) {
            StoryToolLabel(title: String(localized: "Photo"), systemImage: "photo.on.rectangle", isOn: false)
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityIdentifier("story.library")

        if CameraCapturePicker.isAvailable {
            Button { showsCamera = true } label: {
                StoryToolLabel(title: String(localized: "Caméra"), systemImage: "camera", isOn: false)
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityIdentifier("story.camera")
        }

        Button {
            Haptics.selection()
            Task { await model.toggleRadio() }
        } label: {
            StoryToolLabel(title: String(localized: "Réseau"), systemImage: "antenna.radiowaves.left.and.right", isOn: model.attachRadio)
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityHint(Text("Joint l’opérateur et la technologie de ton dernier relevé"))
        .accessibilityAddTraits(model.attachRadio ? .isSelected : [])
        .disabled(model.checkingRadio)
        .accessibilityIdentifier("story.radio")
    }

    private var nextButton: some View {
        GradientButton("Suivant", systemImage: "arrow.right", style: .primary) {
            go(to: .share)
        }
        .disabled(!model.canPublish || model.loadingPhoto)
        .accessibilityHint(model.canPublish ? Text("") : Text(emptyHint))
        .accessibilityIdentifier("story.next")
    }

    private var emptyHint: String {
        String(localized: "Ajoute une photo, un texte ou ton relevé réseau.")
    }

    // MARK: - Étape 2 : Partager

    private var shareStep: some View {
        VStack(spacing: 0) {
            HStack(spacing: SQSpace.sm) {
                Button { go(to: .create) } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(SQColor.label)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityLabel(Text("Retour à la story"))
                .accessibilityIdentifier("story.back")
                Text("Partager")
                    .font(SQFont.display(22, .heavy, relativeTo: .title2))
                    .foregroundStyle(SQColor.label)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SQSpace.sm)
            .padding(.top, SQSpace.sm)

            ScrollView {
                VStack(alignment: .leading, spacing: SQSpace.lg) {
                    HStack(alignment: .center, spacing: SQSpace.md) {
                        StoryCanvas(model: model, author: author, editable: false, viewerScheme: viewerScheme, captionFocused: $captionFocused)
                            .frame(width: 72)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: SQSpace.xs) {
                            Text(storyKind)
                                .font(SQType.subhead(.bold))
                                .foregroundStyle(SQColor.label)
                            Text(String(localized: "Visible \(ttlLabel(model.ttlHours)), \(model.displayDuration) s à l’écran"))
                                .font(SQType.caption)
                                .foregroundStyle(SQColor.labelSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    section(String(localized: "Qui la voit")) {
                        ForEach(Array([StoryAudience.friends, .publicAll, .closeFriends].enumerated()), id: \.element) { index, audience in
                            if index > 0 { Divider().padding(.leading, 62) }
                            audienceRow(audience)
                        }
                        if model.audience == .closeFriends {
                            Divider().padding(.leading, 62)
                            optionRow(systemImage: "list.star", title: String(localized: "Liste d’amis proches"),
                                      value: "\(model.closeFriendIds.count)") {
                                // Liste du serveur non lue (échec réseau) : nouvel essai avant d'éditer.
                                if !model.closeFriendsLoaded { Task { await model.loadAudience() } }
                                model.showCloseFriendsEditor = true
                            }
                        }
                        Divider().padding(.leading, 62)
                        optionRow(systemImage: "hand.raised", title: String(localized: "Masquer à…"), value: hiddenValue) {
                            model.showHideEditor = true
                        }
                    }

                    if closeFriendsListEmpty {
                        SQNotice(message: String(localized: "Ta liste d’amis proches est vide : personne ne verrait cette story. Ajoute des amis ou choisis une autre audience."),
                                 tone: .warning)
                            .accessibilityIdentifier("story.closeFriends.empty")
                    }

                    section(String(localized: "Options")) {
                        ttlMenu
                        Divider().padding(.leading, 62)
                        durationMenu
                    }

                    if let error = model.errorMessage {
                        SQNotice(message: error, tone: .danger)
                            .accessibilityIdentifier("story.error")
                    }
                }
                .padding(.horizontal, SQSpace.lg)
                .padding(.vertical, SQSpace.md)
            }

            GradientButton("Partager la story", systemImage: "paperplane.fill", isBusy: model.isSending) {
                Task {
                    await model.publish()
                    if model.didPublish {
                        if let story = model.publishedStory { onPublished(story) }
                        dismiss()
                    }
                }
            }
            .disabled(!model.canPublish || closeFriendsListEmpty)
            .accessibilityIdentifier("story.publish")
            .padding(.horizontal, SQSpace.lg)
            .padding(.bottom, SQSpace.md)
        }
        .background { SQPageSurface().ignoresSafeArea() }
    }

    /// « Proches » avec une liste lue et vide : la story ne serait montrée à personne.
    private var closeFriendsListEmpty: Bool {
        model.audience == .closeFriends && model.closeFriendsLoaded && model.closeFriendIds.isEmpty
    }

    private var storyKind: String {
        if model.hasPhoto { return String(localized: "Story photo") }
        if model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(localized: "Story réseau") }
        return String(localized: "Story texte")
    }

    private func ttlLabel(_ hours: Int) -> String {
        String(localized: "\(hours) h")
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.xs2) {
            Text(verbatim: title)
                .font(SQType.heading)
                .foregroundStyle(SQColor.label)
                .padding(.leading, SQSpace.xs)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { content() }
                .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        }
    }

    private func audienceRow(_ audience: StoryAudience) -> some View {
        let isSelected = model.audience == audience
        return Button {
            Haptics.selection()
            model.audience = audience
        } label: {
            SQListRow(audience.label, subtitle: audienceDetail(audience), systemImage: audienceIcon(audience)) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(isSelected ? SQColor.accentInk : SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, SQSpace.md)
            .padding(.vertical, SQSpace.sm)
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("story.audience.\(audience.rawValue)")
    }

    private func audienceIcon(_ audience: StoryAudience) -> String {
        switch audience {
        case .friends: return "person.2"
        case .publicAll: return "globe.europe.africa"
        case .closeFriends: return "star"
        }
    }

    private func audienceDetail(_ audience: StoryAudience) -> String {
        switch audience {
        case .friends: return String(localized: "Tes amis seulement")
        case .publicAll: return String(localized: "Tous les membres de SignalQuest")
        case .closeFriends: return String(localized: "Seulement ta liste d’amis proches")
        }
    }

    /// 24 h pour tous ; toute autre durée est réservée à Premium.
    private var ttlMenu: some View {
        SQMenu("Disparaît après") {
            SQActionSection {
                ForEach([24, 12, 6, 1, 48, 72], id: \.self) { hours in
                    // 24 h pour tous ; un cadenas devant les durées réservées à Premium.
                    SQActionCheck(ttlLabel(hours), systemImage: ttlLocked(hours) ? "lock.fill" : nil,
                                  isOn: model.ttlHours == hours) {
                        selectTTL(hours)
                    }
                }
            }
        } label: {
            menuRow(systemImage: "clock", title: String(localized: "Disparaît après"), value: ttlLabel(model.ttlHours))
        }
        .accessibilityIdentifier("story.ttl")
    }

    private var durationMenu: some View {
        SQMenu("Durée à l’écran") {
            SQActionSection {
                ForEach([5, 10, 15], id: \.self) { seconds in
                    SQActionCheck(Text("\(seconds) s"), isOn: model.displayDuration == seconds) {
                        model.displayDuration = seconds
                    }
                }
            }
        } label: {
            menuRow(systemImage: "timer", title: String(localized: "Durée à l’écran"), value: String(localized: "\(model.displayDuration) s"))
        }
        .accessibilityIdentifier("story.duration")
    }

    private func menuRow(systemImage: String, title: String, value: String) -> some View {
        SQListRow(title, subtitle: stackedValue ? value : nil, systemImage: systemImage) {
            HStack(spacing: SQSpace.xs2) {
                if !stackedValue {
                    Text(verbatim: value)
                        .font(SQType.subhead(.medium))
                        .foregroundStyle(SQColor.labelSecondary)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, SQSpace.md)
        .padding(.vertical, SQSpace.sm)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: value))
    }

    /// Aux tailles d'accessibilité, la valeur passe sous le titre au lieu de se
    /// couper en plein mot à droite.
    private var stackedValue: Bool { dynamicTypeSize.isAccessibilitySize }

    private var isPremium: Bool { services.entitlements.confirmedServerTier == .premium }

    /// Les droits sont connus seulement une fois lus (ou gardés d'une lecture précédente).
    private var rightsKnown: Bool {
        _ = entitlementsTick
        if case .available = services.entitlements.serverState { return true }
        return false
    }

    private func ttlLocked(_ hours: Int) -> Bool {
        StoryTTLPolicy.showsLock(hours: hours, isPremium: isPremium, rightsKnown: rightsKnown)
    }

    private func selectTTL(_ hours: Int) {
        if !ttlLocked(hours) {
            Haptics.selection()
            model.ttlHours = hours
        } else {
            showPremiumPaywall = true
        }
    }

    private var hiddenValue: String {
        switch model.hiddenUserIds.count {
        case 0: return String(localized: "Personne")
        case 1: return String(localized: "1 personne")
        default: return String(localized: "\(model.hiddenUserIds.count) personnes")
        }
    }

    private func optionRow(systemImage: String, title: String, value: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.light()
            action()
        } label: {
            SQListRow(title, subtitle: stackedValue ? value : nil, systemImage: systemImage) {
                HStack(spacing: SQSpace.xs2) {
                    if !stackedValue {
                        Text(verbatim: value)
                            .font(SQType.subhead(.medium))
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SQColor.labelTertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, SQSpace.md)
            .padding(.vertical, SQSpace.sm)
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityValue(Text(verbatim: value))
    }
}

/// Outil sous la story : symbole et mot, allumé quand il est actif.
private struct StoryToolLabel: View {
    let title: String
    let systemImage: String
    let isOn: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.system(size: 19, weight: .semibold))
                .frame(height: 22)
                .accessibilityHidden(true)
            // Aux tailles d'accessibilité, le symbole seul : le libellé passe par
            // VoiceOver et par l'aperçu agrandi d'un appui long, comme dans le dock.
            if !dynamicTypeSize.isAccessibilitySize {
                Text(verbatim: title)
                    .font(SQType.caption(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityShowsLargeContentViewer {
            Label(title, systemImage: systemImage)
        }
        .foregroundStyle(isOn ? SQColor.onInk : SQColor.label)
        .frame(minWidth: 60, minHeight: 52)
        .padding(.horizontal, SQSpace.xs)
        .background {
            RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
                .fill(isOn ? SQColor.label : SQColor.fill)
        }
        .contentShape(Rectangle())
    }
}

/// La story en 9:16, comme le lecteur l'affiche : photo et légende en bas, ou fond et texte
/// au centre sous l'avatar, puis le relevé joint. `editable` : la légende se tape dessus.
private struct StoryCanvas: View {
    @ObservedObject var model: StoryComposerViewModel
    let author: AuthUser?
    let editable: Bool
    let viewerScheme: ColorScheme
    var captionFocused: FocusState<Bool>.Binding
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // Au clavier la surface de saisie occupe l'espace restant. La vue du
        // champ reste la même, pour conserver la sélection et la première réponse.
        Group {
            if editable {
                GeometryReader { proxy in
                    let ratio = max(proxy.size.width, 1) / max(proxy.size.height, 1)
                    canvas(ratio: isTyping ? ratio : 9.0 / 16.0)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                canvas(ratio: 9.0 / 16.0)
            }
        }
    }

    private func canvas(ratio: CGFloat) -> some View {
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .overlay { content }
            .clipShape(RoundedRectangle(cornerRadius: editable ? SQRadius.xl : SQRadius.sm, style: .continuous))
            // La miniature est un aperçu fixe. La saisie suit la taille du texte.
            .dynamicTypeSize(...(isTyping ? DynamicTypeSize.accessibility5 : .xxLarge))
    }

    /// Toucher le fond ouvre ou ferme le clavier ; le champ garde ses propres touchers.
    private func toggleFocus() {
        if editable { captionFocused.wrappedValue.toggle() }
    }

    @ViewBuilder
    private var content: some View {
        if let image = model.previewImage {
            // La photo remplit le cadre sans jamais le dimensionner : en `scaledToFill`
            // dans une pile, elle l'élargissait et poussait la légende hors de la story.
            Color.clear
                .overlay {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .accessibilityLabel(Text("Photo de la story"))
                }
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture(perform: toggleFocus)
                .overlay(alignment: .bottom) {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(0.68), location: 0.4),
                        .init(color: .black.opacity(0.82), location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                        .frame(height: editable ? 272 : 40)
                        .allowsHitTesting(false)
                }
                // En saisie, la photo s'assombrit et la légende monte au centre, au-dessus du clavier.
                .overlay {
                    if isTyping {
                        Color.black.opacity(0.66)
                            .contentShape(Rectangle())
                            .onTapGesture(perform: toggleFocus)
                    }
                }
                .overlay(alignment: isTyping ? .center : .bottomLeading) {
                    VStack(alignment: isTyping ? .center : .leading, spacing: editable ? SQSpace.sm2 : 2) {
                        caption(alignment: isTyping ? .center : .leading,
                                font: isTyping ? SQFont.display(24, .bold, relativeTo: .title2)
                                    : SQFont.body(editable ? 17 : 6, .semibold, relativeTo: .body))
                        radioPill
                    }
                    .padding(.horizontal, editable ? SQSpace.lg : SQSpace.xs)
                    .padding(.bottom, editable ? SQSpace.lg : SQSpace.xs)
                }
                .environment(\.colorScheme, .dark)
        } else {
            ZStack {
                StoryBackgroundFill(background: model.background, scheme: viewerScheme)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggleFocus)
                VStack(spacing: editable ? SQSpace.lg : SQSpace.xs) {
                    if !isTyping {
                        SQAvatar(url: author?.avatarUrl, name: author?.name ?? author?.handle ?? "", size: editable ? 72 : 18)
                            .accessibilityHidden(true)
                    }
                    caption(alignment: .center, font: SQFont.display(editable ? 26 : 8, .bold, relativeTo: .title2))
                    radioPill
                }
                .padding(.horizontal, editable ? SQSpace.xl : SQSpace.xs)
            }
            .environment(\.colorScheme, inkIsDark ? .light : .dark)
        }
    }

    private var isTyping: Bool { editable && captionFocused.wrappedValue }

    /// Sans photo, l'encre que le contrat fixe pour le fond ; sur une photo, le crème du verre.
    private var inkColor: Color {
        model.previewImage == nil ? Color(hex: model.background.palette(viewerScheme).ink) : SQColor.onGlass
    }

    private var inkIsDark: Bool { model.background.palette(viewerScheme).ink == StoryBackground.darkInk }

    @ViewBuilder
    private func caption(alignment: TextAlignment, font: Font) -> some View {
        if editable {
            // Le texte d'aide est posé sous le champ : un `prompt` ne passe pas à la ligne
            // et se coupait (« Écris quelque c… ») sur une story étroite.
            ZStack(alignment: alignment == .center ? .center : .leading) {
                if model.text.isEmpty {
                    Text(verbatim: placeholder)
                        .font(font)
                        .foregroundStyle(inkColor)
                        .multilineTextAlignment(alignment)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                captionField(alignment: alignment, font: font)
            }
        } else if !model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(model.text)
                .font(font)
                .foregroundStyle(inkColor)
                .multilineTextAlignment(alignment)
                .lineLimit(4)
        }
    }

    private func captionField(alignment: TextAlignment, font: Font) -> some View {
        TextField("", text: $model.text, axis: .vertical)
            .font(font)
            .foregroundStyle(inkColor)
            .multilineTextAlignment(alignment)
            .lineLimit(1...(isTyping ? (dynamicTypeSize.isAccessibilitySize ? 2 : 4) : (model.previewImage == nil ? 8 : 4)))
            .textFieldStyle(.plain)
            .tint(inkColor)
            .focused(captionFocused)
            .submitLabel(.done)
            // Un champ vertical prend « ✓ » pour un saut de ligne : ✓ termine la saisie.
            .onChangeCompat(of: model.text) { _, text in
                guard text.contains("\n") else { return }
                model.text = text.replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespaces)
                captionFocused.wrappedValue = false
            }
            .accessibilityLabel(Text(model.previewImage == nil ? "Texte de la story" : "Légende"))
            .accessibilityHint(Text(verbatim: placeholder))
            .accessibilityIdentifier("story.caption")
    }

    private var placeholder: String {
        model.previewImage == nil ? String(localized: "Écris quelque chose…") : String(localized: "Ajoute une légende…")
    }

    /// Ce que le serveur joindra n'est connu qu'à l'envoi (son dernier relevé) : on ne devine pas l'opérateur.
    @ViewBuilder
    private var radioPill: some View {
        if model.attachRadio && editable && !isTyping {
            Label {
                Text("Relevé réseau joint")
            } icon: {
                Image(systemName: "antenna.radiowaves.left.and.right")
            }
            .font(SQType.caption(.bold))
            .foregroundStyle(inkColor)
            .lineLimit(1)
            .padding(.horizontal, SQSpace.sm2)
            .frame(minHeight: 26)
            .background(inkColor.opacity(0.16), in: Capsule(style: .continuous))
        } else if model.attachRadio && !editable {
            // Mini-story de « Partager » : le symbole seul.
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(inkColor)
                .padding(3)
                .background(inkColor.opacity(0.16), in: Capsule(style: .continuous))
        }
    }
}

/// Sélecteur multi-amis réutilisable (masquer à… / amis proches).
struct FriendMultiSelectSheet: View {
    let title: LocalizedStringKey
    let friends: [Friend]
    @Binding var selected: Set<String>
    var onDone: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if friends.isEmpty {
                    EmptyStateView(title: "Aucun ami", message: "Ajoute des amis pour affiner l'audience.", systemImage: "person.2")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(friends) { friend in
                            Button {
                                if selected.contains(friend.userId) { selected.remove(friend.userId) }
                                else { selected.insert(friend.userId) }
                                Haptics.selection()
                            } label: {
                                HStack(spacing: SQSpace.md) {
                                    SQAvatar(url: friend.avatarUrl, name: friend.displayName, size: 36)
                                    Text(friend.displayName).foregroundStyle(SQColor.label)
                                    Spacer()
                                    Image(systemName: selected.contains(friend.userId) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected.contains(friend.userId) ? SQColor.brandRed : SQColor.labelTertiary)
                                }
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .signalQuestBackground()
            // Chaque touche s'applique tout de suite : la croix referme, comme le faisait « OK ».
            .sqSheetBar(title, closeIdentifier: "story.friendPicker.close", onClose: { onDone(); dismiss() })
        }
        .presentationDetents([.medium, .large])
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
