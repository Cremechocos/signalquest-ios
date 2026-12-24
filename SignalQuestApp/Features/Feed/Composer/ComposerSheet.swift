import Combine
import SwiftUI
import PhotosUI

enum SocialVisibility: String, CaseIterable, Identifiable {
    case publicWorld = "public"
    case friends
    case privateOnly = "private"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .publicWorld: return "Public"
        case .friends: return String(localized: "Amis")
        case .privateOnly: return String(localized: "Privé")
        }
    }
    var icon: String {
        switch self {
        case .publicWorld: return "globe"
        case .friends: return "person.2.fill"
        case .privateOnly: return "lock.fill"
        }
    }
}

/// Sous-menu « Visibilité » d'un post automatique : le seul réglage que le
/// serveur lui laisse changer (#694), à la place de « Modifier ».
struct PostVisibilityPicker: View {
    let current: String?
    let onSelect: (SocialVisibility) -> Void

    var body: some View {
        Picker(selection: Binding<SocialVisibility?>(
            get: { current.flatMap(SocialVisibility.init(rawValue:)) },
            set: { if let value = $0 { onSelect(value) } }
        )) {
            ForEach(SocialVisibility.allCases) { value in
                Label(value.label, systemImage: value.icon).tag(Optional(value))
            }
        } label: {
            Label("Visibilité", systemImage: "eye")
        }
        .pickerStyle(.menu)
    }
}

enum ComposerMode {
    case edit
    case preview
}

@MainActor
final class ComposerViewModel: ObservableObject {
    @Published var text: String = "" {
        didSet {
            saveDraft()
            // Le champ réécrit parfois la même valeur (correction automatique, barre de
            // suggestions) : relancer la recherche doublait la requête du premier « # »
            // (recette d'aff2c223, deux GET identiques à 10 ms d'écart).
            if text != oldValue { refreshMentionToken() }
        }
    }
    /// Option de sondage avec identité stable. Éditer les options par position
    /// (`ForEach(indices)` + binding par index) plantait sur « Index out of
    /// range » quand on supprimait une option pendant sa saisie : SwiftUI
    /// réévalue encore le champ supprimé (SOC-01). Même modèle que `NewPollView`.
    struct PollOptionDraft: Identifiable, Equatable {
        let id = UUID()
        var text = ""
    }

    /// Sondage en cours de composition. Vide = pas de sondage.
    @Published var pollQuestion = ""
    @Published var pollOptions: [PollOptionDraft] = [PollOptionDraft(), PollOptionDraft()]
    @Published var pollAllowMultiple = false
    @Published var pollEnabled = false

    /// Sondage prêt à l'envoi, ou `nil`. La validation est faite AVANT l'appel :
    /// un 400 sur le sondage coûterait tout le post, pièce jointe comprise.
    var preparedPoll: CreatePostPoll? {
        guard pollEnabled else { return nil }
        return CreatePostPoll.make(
            question: pollQuestion, options: pollOptions.map(\.text), allowMultiple: pollAllowMultiple
        )
    }

    /// Sondage activé mais pas envoyable (moins de deux options différentes) :
    /// sans ce blocage, la publication partait en simple texte, sans sondage.
    var hasIncompletePoll: Bool {
        !isEditing && pollEnabled && preparedPoll == nil
    }

    /// Post en cours d'édition. `nil` = création.
    ///
    /// Le composer sert les deux cas plutôt qu'un second écran : la saisie, la
    /// visibilité, les mentions et la limite de longueur sont identiques, et
    /// deux écrans divergeraient dès la première évolution.
    private(set) var editingPost: UnifiedSocialFeedItem?
    var isEditing: Bool { editingPost != nil }
    /// Citation (social-quotes r3 §A-1) : le post cité, en encart sous le texte. Le texte est
    /// obligatoire et rien n'est gardé en brouillon : le brouillon d'un post ordinaire reste intact.
    @Published private(set) var quotedPost: UnifiedSocialFeedItem?
    var isQuoting: Bool { quotedPost != nil }

    /// Jeton `@…` en cours de frappe et suggestions associées.
    @Published private(set) var mentionToken: MentionAutocomplete.Token?
    @Published private(set) var mentionSuggestions: [SocialUserSearchResult] = []
    /// Hashtags proposés pendant la frappe de `#…` (tendances, suivis, repli), comme sur
    /// Twitter : ils remplacent la rangée de pastilles fixe (Alexandre, 26/11).
    @Published private(set) var hashtagSuggestions: [MentionAutocomplete.HashtagSuggestion] = []
    /// Tendances du fil, passées par l'écran qui ouvre le composeur ; relues au premier `#` sinon.
    var trending: [TrendingHashtag] = []
    private var followedTags: [String] = []
    private var didLoadHashtagSources = false
    private var suggestionTask: Task<Void, Never>?
    @Published var visibility: SocialVisibility = .friends {
        didSet {
            saveDraft()
        }
    }
    /// Audience par défaut du compte (PRIVACY-DPV v1, §8) : amis tant qu'elle
    /// n'est pas connue.
    private var defaultAudience: SocialVisibility = .friends
    /// Un brouillon, ou un choix fait dans le menu, garde son audience.
    private var keepsAudience = false
    /// Relire le brouillon n'écrit rien : chaque `didSet` réenregistrait l'état
    /// à moitié relu.
    private var isRestoringDraft = false
    @Published var selectedItem: PhotosPickerItem? {
        didSet {
            // Le retour de caméra ou le retrait invalide la lecture iCloud précédente.
            if selectedItem == nil { isLoadingPhoto = false }
        }
    }
    @Published var previewImage: UIImage?
    @Published private(set) var keepsPhotoForLater = false

    /// Une observation n’envoie pas la photo du format précédent. Conserver
    /// les retouches dans ce brouillon pour pouvoir revenir à Photo.
    var postImage: UIImage? { keepsPhotoForLater ? nil : previewImage }

    func chooseFormat(_ format: ComposerFormat) {
        switch format {
        case .observation:
            keepsPhotoForLater = previewImage != nil
            if attachedSpeedtest != nil { detachSpeedtest() }
        case .photo:
            keepsPhotoForLater = false
        case .speedtest:
            break
        }
    }
    @Published private(set) var isLoadingPhoto = false
    /// Données brutes de la photo choisie : `publishPost` les ré-encode (1600 px,
    /// sans métadonnées) hors du main thread AVANT de les mettre en file.
    private var pickedImageData: Data?
    /// Photo choisie avant retouche, et ses octets : rouvrir « Modifier » repart d'elle.
    private(set) var editSource: UIImage?
    private var originalImageData: Data?
    private(set) var photoEdits = PhotoEdits()
    @Published var isBusy = false
    @Published var errorMessage: String?
    @Published var didPublish = false
    /// Envoi resté dans la file après un échec temporaire : il partira tout seul
    /// au prochain chargement du fil, il ne faut donc pas le republier.
    @Published var isQueued = false

    // Speedtest joint au post (targetType=speedtest côté backend).
    @Published var attachedSpeedtest: SocialShareableSpeedtest?
    /// Lieu que montrera le post joint à un speedtest : `city` ou `none` (planche commune du
    /// 25/11). Par défaut, aucun lieu pour un test privé ou hors carte, la commune sinon (D-1).
    @Published var locationPrecision = "city"
    @Published var isLoadingSpeedtest = false

    /// Note vocale du post, 60 s au plus comme Android : l'enregistreur de la messagerie. Seuls ses
    /// changements d'état redessinent le composeur, pas chaque niveau du micro.
    let voiceRecorder = VoiceNoteRecorder(limit: 60)
    private var voiceStateObservation: AnyCancellable?
    private var draftRestoredObservation: AnyCancellable?
    private(set) var restoredWhileBusy: [(text: String, visibility: String)] = []

    // Current user profile loaded for live preview
    @Published var currentUser: AuthUser? = nil

    private let service: SocialFeedServicing
    private let userService: UserServicing?

    init(service: SocialFeedServicing, userService: UserServicing? = nil) {
        self.service = service
        self.userService = userService
        loadDraft()
        // Un texte rendu pendant que le composeur est ouvert lui est remis : sans cela, son prochain
        // enregistrement automatique effacerait le brouillon que la restauration vient d'écrire.
        draftRestoredObservation = NotificationCenter.default.publisher(for: Self.draftRestored)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                MainActor.assumeIsolated { self?.receiveRestoredDraft(note) }
            }
        voiceStateObservation = voiceRecorder.$state.dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.objectWillChange.send() }
        }
    }

    /// Note vocale terminée, prête à partir avec le post.
    var finishedVoiceNote: (url: URL, duration: TimeInterval)? {
        if case let .finished(url, duration) = voiceRecorder.state { return (url, duration) }
        return nil
    }

    /// Retire la note, enregistrement en cours compris, et son fichier.
    func discardVoiceNote() {
        voiceRecorder.cancel()
    }

    /// Recalcule le jeton actif et relance les suggestions.
    ///
    /// Le curseur d'un `TextField` SwiftUI n'est pas exposé : on suppose la
    /// frappe en fin de texte, ce qui couvre le cas courant. Éditer au milieu
    /// ne propose simplement rien, plutôt que de proposer à tort.
    private func refreshMentionToken() {
        mentionToken = MentionAutocomplete.activeToken(in: text, cursor: text.endIndex)
        scheduleMentionSuggestions()
    }

    /// Débounce 250 ms. Sans lui, « @nora » produirait cinq requêtes dont quatre inutiles.
    /// Mentions et hashtags interrogent le serveur (contrat social-hashtag-mention-search,
    /// servi le 29/11) ; une nouvelle frappe annule la requête précédente.
    private func scheduleMentionSuggestions() {
        suggestionTask?.cancel()
        guard let token = mentionToken else {
            mentionSuggestions = []
            hashtagSuggestions = []
            return
        }
        switch token.kind {
        case .hashtag:
            mentionSuggestions = []
            scheduleHashtagSuggestions(for: token)
        case .mention:
            hashtagSuggestions = []
            guard token.query.count >= MentionAutocomplete.minimumQueryLength else {
                mentionSuggestions = []
                return
            }
            suggestionTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, let self else { return }
                let found = AppEnvironment.usesDemoData
                    ? Self.demoMentionCandidates.filter { ($0.handle ?? "").lowercased().hasPrefix(token.query.lowercased())
                        || $0.displayName.lowercased().hasPrefix(token.query.lowercased()) }
                    : ((try? await self.service.searchMentionCandidates(query: token.query, limit: 6)) ?? [])
                guard !Task.isCancelled else { return }
                // Sans @pseudo, la mention ne désignerait personne : elle n'est pas proposée.
                self.mentionSuggestions = found.filter { $0.handle?.isEmpty == false }
            }
        }
    }

    /// Hashtags du jeton `#…`. La recherche servie est la seule source quand elle répond (D-H1 :
    /// posts publics seulement) ; vide, elle laisse le repli générique ; en échec, la fusion
    /// locale (tendances, suivis, repli) prend le relais. Pendant le délai, la liste affichée
    /// est seulement resserrée au nouveau préfixe, pour ne pas clignoter.
    private func scheduleHashtagSuggestions(for token: MentionAutocomplete.Token) {
        if AppEnvironment.usesDemoData {
            hashtagSuggestions = localHashtagSuggestions(for: token.query)
            return
        }
        let narrowed = hashtagSuggestions.filter {
            MentionAutocomplete.fold($0.tag).hasPrefix(MentionAutocomplete.fold(token.query))
                && MentionAutocomplete.fold($0.tag) != MentionAutocomplete.fold(token.query)
        }
        hashtagSuggestions = narrowed.isEmpty && hashtagSuggestions.isEmpty
            ? localHashtagSuggestions(for: token.query)
            : narrowed
        suggestionTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            do {
                let served = try await self.service.searchHashtags(query: token.query, limit: 6)
                guard !Task.isCancelled else { return }
                self.hashtagSuggestions = MentionAutocomplete.hashtagSuggestions(served: served, query: token.query)
            } catch {
                guard !Task.isCancelled else { return }
                await self.loadHashtagSourcesIfNeeded()
                guard !Task.isCancelled else { return }
                self.hashtagSuggestions = self.localHashtagSuggestions(for: token.query)
            }
        }
    }

    private func localHashtagSuggestions(for query: String) -> [MentionAutocomplete.HashtagSuggestion] {
        MentionAutocomplete.hashtagSuggestions(query: query, trending: trending, followed: followedTags)
    }

    /// Hashtags suivis, et tendances si l'écran ne les a pas fournies : une seule lecture, au
    /// premier échec de la recherche servie. Un échec ici laisse le repli, sans message.
    private func loadHashtagSourcesIfNeeded() async {
        guard !didLoadHashtagSources else { return }
        didLoadHashtagSources = true
        let loadedFollowed = try? await service.followedHashtags()
        let loadedTrends = trending.isEmpty ? (try? await service.trendingHashtags()) : nil
        if let loadedFollowed { followedTags = loadedFollowed.map(\.hashtag) }
        if let loadedTrends { trending = loadedTrends }
    }

    /// Complète le `#…` en cours par le hashtag choisi.
    func applyHashtag(_ tag: String) {
        guard let token = mentionToken, token.kind == .hashtag else { return }
        text = MentionAutocomplete.apply(tag, to: text, token: token).text
        mentionToken = nil
        hashtagSuggestions = []
    }

    /// Membres de démo (`--mock-auth`) : la recherche réelle n'a pas de compte à interroger.
    static let demoMentionCandidates = [
        SocialUserSearchResult(id: "demo-camille", name: "Camille", handle: "camille", avatarUrl: nil, isFriend: true),
        SocialUserSearchResult(id: "demo-nora", name: "Nora", handle: "nora", avatarUrl: nil, isFriend: false),
        SocialUserSearchResult(id: "demo-nicolas", name: "Nicolas", handle: "nico_5g", avatarUrl: nil, isFriend: true),
    ]

    /// Applique une suggestion. Le jeton est remplacé ENTIER, préfixe compris —
    /// sinon on obtient « @@nora ».
    func applyMention(_ handle: String) {
        guard let token = mentionToken else { return }
        text = MentionAutocomplete.apply(handle, to: text, token: token).text
        mentionToken = nil
        mentionSuggestions = []
    }

    func loadUserProfile() async {
        guard let userService else { return }
        if AppEnvironment.usesDemoData {
            currentUser = .mock
            return
        }
        do {
            currentUser = try await userService.profile()
        } catch {
            sqDebugLog("Error loading user profile: \(error)")
        }
    }

    /// N'écrit que ce qui change : chaque écriture dans `UserDefaults` notifie
    /// SwiftUI, et réécrire le brouillon qu'on vient de lire relançait la vue
    /// parente en boucle.
    private func saveDraft() {
        guard !isEditing, !isQuoting, !isRestoringDraft else { return }
        let defaults = UserDefaults.standard
        if defaults.string(forKey: draftTextKey) != text {
            defaults.set(text, forKey: draftTextKey)
        }
        if defaults.string(forKey: draftVisibilityKey) != visibility.rawValue {
            defaults.set(visibility.rawValue, forKey: draftVisibilityKey)
        }
    }

    /// Texte et audience sont lus ensemble, sans rien réécrire : le `didSet` du
    /// texte enregistrait l'audience courante et effaçait celle du brouillon.
    /// Sans texte, il n'y a pas de brouillon : un nouveau post part de
    /// l'audience par défaut (§8).
    private func loadDraft() {
        let defaults = UserDefaults.standard
        let savedText = defaults.string(forKey: draftTextKey) ?? ""
        let savedVisibility = defaults.string(forKey: draftVisibilityKey).flatMap(SocialVisibility.init(rawValue:))
        isRestoringDraft = true
        defer { isRestoringDraft = false }
        if !savedText.isEmpty, let savedVisibility {
            keepsAudience = true
            self.visibility = savedVisibility
        }
        if !savedText.isEmpty { self.text = savedText }
    }

    /// Prend le texte rendu par `restoreDraft` (même règle d'ajout, sans doublon). Pendant une
    /// modification ou une citation, le champ n'est pas le brouillon : le texte reste dans le stockage.
    private func receiveRestoredDraft(_ note: Notification) {
        guard let namespace = note.userInfo?["namespace"] as? String,
              namespace == LocalAccountScope.storageNamespace else { return }
        if let reason = note.userInfo?["reason"] as? String, isQueued {
            isQueued = false
            errorMessage = reason
        }
        guard !isEditing, !isQuoting,
              let returned = note.userInfo?["text"] as? String,
              let visibilityRaw = note.userInfo?["visibility"] as? String else { return }
        // Publication en cours : sa réussite vide le brouillon, le texte rendu est repris juste après.
        if isBusy {
            restoredWhileBusy.append((returned, visibilityRaw))
            return
        }
        takeRestored(returned, visibilityRaw: visibilityRaw)
    }

    func takeRestoredWhileBusy() {
        let waiting = restoredWhileBusy
        restoredWhileBusy = []
        for item in waiting { takeRestored(item.text, visibilityRaw: item.visibility) }
    }

    private func takeRestored(_ returned: String, visibilityRaw: String) {
        guard let merged = Self.mergedDraft(existing: text, returned: returned) else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let restoredVisibility = SocialVisibility(rawValue: visibilityRaw) {
            keepsAudience = true
            visibility = restoredVisibility
        }
        text = merged
    }

    func clearDraft() {
        UserDefaults.standard.removeObject(forKey: draftTextKey)
        UserDefaults.standard.removeObject(forKey: draftVisibilityKey)
        keepsAudience = false
        self.text = ""
        self.visibility = defaultAudience
    }

    /// Choix fait dans le menu du composer : il prime sur l'audience par défaut.
    func chooseVisibility(_ value: SocialVisibility) {
        keepsAudience = true
        visibility = value
    }

    /// Préremplit un nouveau post avec l'audience par défaut du compte (§8).
    /// Une modification, un brouillon ou un choix déjà fait gardent la leur.
    func applyDefaultAudience(_ value: SocialVisibility) {
        defaultAudience = value
        guard !isEditing, !keepsAudience, visibility != value else { return }
        visibility = value
    }

    private var draftTextKey: String {
        Self.draftTextKey(namespace: LocalAccountScope.storageNamespace)
    }

    private var draftVisibilityKey: String {
        Self.draftVisibilityKey(namespace: LocalAccountScope.storageNamespace)
    }

    nonisolated private static func draftTextKey(namespace: String) -> String {
        "ComposerSheet.draftText.\(namespace)"
    }

    nonisolated private static func draftVisibilityKey(namespace: String) -> String {
        "ComposerSheet.draftVisibility.\(namespace)"
    }

    /// Déconnexion volontaire : le brouillon de publication part avec le compte.
    nonisolated static func eraseDrafts(ownerScopeId: String, defaults: UserDefaults = .standard) {
        let namespace = LocalAccountScope.storageNamespace(for: ownerScopeId)
        defaults.removeObject(forKey: draftTextKey(namespace: namespace))
        defaults.removeObject(forKey: draftVisibilityKey(namespace: namespace))
    }

    /// Une publication gardée hors ligne puis refusée rend son texte au brouillon du compte
    /// qui l'a écrite. Un brouillon déjà commencé garde sa place : le texte rendu s'y ajoute
    /// après une ligne vide. Renvoie false s'il n'y a rien à rendre.
    @discardableResult
    nonisolated static func restoreDraft(
        text: String, visibility: String, ownerScopeId: String, defaults: UserDefaults = .standard
    ) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        defer { announceReturn(text: text, visibility: visibility, ownerScopeId: ownerScopeId) }
        let namespace = LocalAccountScope.storageNamespace(for: ownerScopeId)
        let textKey = draftTextKey(namespace: namespace)
        let existing = defaults.string(forKey: textKey) ?? ""
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            defaults.set(text, forKey: textKey)
            defaults.set(visibility, forKey: draftVisibilityKey(namespace: namespace))
        } else if let merged = mergedDraft(existing: existing, returned: text) {
            defaults.set(merged, forKey: textKey)
        }
        return true
    }

    /// Un envoi gardé n'est pas parti : un composeur resté ouvert reprend le texte et lit la raison,
    /// au lieu d'annoncer encore « Envoi en attente ».
    nonisolated static func announceReturn(
        text: String? = nil, visibility: String? = nil, reason: String? = nil, ownerScopeId: String
    ) {
        var info = ["namespace": LocalAccountScope.storageNamespace(for: ownerScopeId)]
        info["text"] = text
        info["visibility"] = visibility
        info["reason"] = reason
        NotificationCenter.default.post(name: draftRestored, object: nil, userInfo: info)
    }

    nonisolated static let draftRestored = Notification.Name("SignalQuest.ComposerDraftRestored")

    /// Le brouillon après ajout du texte rendu : à la suite après une ligne vide, ou tel quel s'il
    /// était vide. nil quand il n'y a rien à ajouter (texte vide, ou déjà présent).
    nonisolated static func mergedDraft(existing: String, returned: String) -> String? {
        guard !returned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return returned }
        // Par paragraphes entiers : un texte court contenu dans une phrase n'est pas « déjà présent ».
        let trimmed = returned.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\n\n\(existing)\n\n".contains("\n\n\(trimmed)\n\n") ? nil : existing + "\n\n" + returned
    }

    /// Vrai si `text` est le texte de repli qu'une publication sans texte a reçu (`fallbackBody`) :
    /// il n'a jamais été écrit par le membre et ne doit pas revenir dans son brouillon. Les clés
    /// sont les textes français ; la langue courante est testée aussi.
    nonisolated static func isFallbackBody(_ text: String, poll: CreatePostPoll?) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let question = poll?.question?.trimmingCharacters(in: .whitespacesAndNewlines),
           !question.isEmpty, trimmed == question { return true }
        let fallbacks = [
            "Sondage", "Mon dernier speedtest SignalQuest", "Note vocale", "Photo SignalQuest",
            String(localized: "Sondage"), String(localized: "Mon dernier speedtest SignalQuest"),
            String(localized: "Note vocale"), String(localized: "Photo SignalQuest"),
        ]
        return fallbacks.contains(trimmed)
    }

    var characterCount: Int {
        text.count
    }

    var isTextTooLong: Bool {
        text.count > 500
    }

    var canPublish: Bool {
        guard !isLoadingPhoto, !isLoadingSpeedtest, !hasIncompletePoll else { return false }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Un sondage seul suffit, comme dans `publish()` : le bouton restait
        // désactivé alors que l'envoi l'acceptait (SOC-18).
        let hasContent = !body.isEmpty || postImage != nil || attachedSpeedtest != nil || preparedPoll != nil
            || finishedVoiceNote != nil
        // En modification, seuls le texte et la visibilité partent (`saveEdit`) :
        // une photo ajoutée ne rendait pas « Enregistrer » utile (AF-FIL-05).
        if isEditing { return !body.isEmpty && !isTextTooLong && !isBusy }
        if isQuoting { return !body.isEmpty && !isTextTooLong && !isBusy && !isQueued }
        return hasContent && !isTextTooLong && !isBusy && !isQueued && !voiceRecorder.isRecording
    }

    var previewAuthor: SocialFeedAuthor {
        // En modification, l'auteur est celui du post (seul lui peut le modifier) : les écrans qui
        // ouvrent l'édition ne passent pas `userService`, et l'en-tête montrait « Toi » avec un « T ».
        if let editingPost { return editingPost.author }
        if let me = currentUser {
            return SocialFeedAuthor(
                id: me.id,
                name: me.name,
                handle: me.handle,
                avatarUrl: me.avatarUrl,
                isFriend: false,
                isFollowing: false,
                liveRadio: nil
            )
        } else {
            return SocialFeedAuthor(
                id: "preview-user",
                name: String(localized: "Toi"),
                handle: "toi",
                avatarUrl: nil,
                isFriend: false,
                isFollowing: false,
                liveRadio: nil
            )
        }
    }

    /// Contenu partagé depuis une autre app. Le texte s'ajoute au brouillon déjà
    /// là au lieu de l'écraser.
    func prefill(with shared: ComposerSharedContent) {
        guard !isEditing else { return }
        if !shared.text.isEmpty {
            text = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? shared.text : text + "\n\n" + shared.text
        }
        if let data = shared.imageData, let image = ImagePipeline.downsample(data: data, maxPixel: 1600) {
            setPickedImage(image, data: data)
        } else if shared.imageData != nil {
            errorMessage = String(localized: "Photo illisible")
        }
    }

    func loadPickerImage() async {
        guard let item = selectedItem else { return }
        isLoadingPhoto = true
        defer { if selectedItem == item { isLoadingPhoto = false } }
        do {
            // Aperçu décodé réduit : une photo de 48 Mpx pleine taille pour une
            // vignette coûtait des centaines de Mo et figeait l'écran (SOC-36).
            let picked = try await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled, selectedItem == item else { return }
            guard let data = picked, let image = ImagePipeline.downsample(data: data, maxPixel: 1600) else {
                errorMessage = String(localized: "Photo illisible")
                return
            }
            setPickedImage(image, data: data)
        } catch {
            guard !Task.isCancelled, selectedItem == item else { return }
            errorMessage = error.userFacingMessage
        }
    }

    /// Photo prise avec l'appareil (E4) : même chemin qu'une photo choisie dans la photothèque.
    func loadCapturedPhoto(_ data: Data) {
        guard let image = ImagePipeline.downsample(data: data, maxPixel: 1600) else {
            errorMessage = String(localized: "Photo illisible")
            return
        }
        selectedItem = nil
        setPickedImage(image, data: data)
    }

    func attachLatestSpeedtest() async {
        guard attachedSpeedtest == nil, !isLoadingSpeedtest else { return }
        if AppEnvironment.usesDemoData {
            var demo = SocialShareableSpeedtest(
                id: "demo-speedtest",
                downloadSpeed: 412,
                uploadSpeed: 64,
                ping: 18,
                networkType: "5G",
                mobileOperator: "SignalQuest",
                timestamp: Date()
            )
            // Commune et carte servies comme en vrai : le choix du lieu se voit en démo.
            demo.city = "Paris"
            demo.isSharedOnMap = true
            attachedSpeedtest = demo
            locationPrecision = Self.defaultLocationPrecision(for: demo)
            return
        }
        isLoadingSpeedtest = true
        defer { isLoadingSpeedtest = false }
        do {
            if let latest = try await service.myLatestSpeedtest() {
                attachedSpeedtest = latest
                locationPrecision = Self.defaultLocationPrecision(for: latest)
                Haptics.light()
            } else {
                errorMessage = String(localized: "Aucun speedtest enregistré pour le moment.")
            }
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    /// D-1 : un test privé ou hors carte ne montre pas de lieu tant que l'auteur ne le décide pas.
    static func defaultLocationPrecision(for speedtest: SocialShareableSpeedtest) -> String {
        speedtest.isSharedOnMap == true ? "city" : "none"
    }

    /// Le choix ne part que s'il a été proposé (commune connue) ; sinon le serveur applique D-1.
    var locationPrecisionToSend: String? {
        attachedSpeedtest?.city == nil ? nil : locationPrecision
    }

    func detachSpeedtest() {
        attachedSpeedtest = nil
        Haptics.selection()
    }

    /// `publishPost` applique le contrat commun avant la mise en file : orientation
    /// rendue dans les pixels, downscale et suppression EXIF.
    /// Rien sans aperçu : une photo retirée partait encore avec la publication.
    var imageDataForUpload: Data? {
        postImage == nil ? nil : pickedImageData
    }

    func removeImage() {
        keepsPhotoForLater = false
        previewImage = nil
        selectedItem = nil
        pickedImageData = nil
        editSource = nil
        originalImageData = nil
        photoEdits = PhotoEdits()
    }

    private func setPickedImage(_ image: UIImage, data: Data) {
        keepsPhotoForLater = false
        previewImage = image
        pickedImageData = data
        editSource = image
        originalImageData = data
        photoEdits = PhotoEdits()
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

    /// Prépare le composer pour une ÉDITION.
    ///
    /// Le brouillon n'est volontairement pas touché : éditer un post existant ne
    /// doit pas écraser ce que l'utilisateur avait commencé à rédiger ailleurs.
    /// `editingPost` est posé AVANT le texte, et `saveDraft()` ne sauve rien
    /// pendant une édition : le `didSet` de `text` écrasait le brouillon (SOC-18).
    /// Ouvre le composeur sur une citation : champ vide, l'audience par défaut ou celle du brouillon.
    func beginQuoting(_ post: UnifiedSocialFeedItem) {
        quotedPost = post
        isRestoringDraft = true
        text = ""
        isRestoringDraft = false
    }

    func beginEditing(_ post: UnifiedSocialFeedItem) {
        editingPost = post
        text = post.text
        if let raw = post.visibility, let parsed = SocialVisibility(rawValue: raw) {
            visibility = parsed
        }
    }

    /// Enregistre les modifications.
    ///
    /// Le serveur valide la propriété et répond 403 : on ne s'appuie pas sur le
    /// seul masquage de l'UI. Le schéma est `.strict()`, donc on n'envoie que
    /// texte et visibilité — une clé inconnue ferait échouer tout le patch.
    func saveEdit() async {
        guard let post = editingPost else { return }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !isTextTooLong else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            _ = try await service.editPost(
                postId: post.id, text: body, visibility: visibility.rawValue
            )
            didPublish = true
            Haptics.success()
        } catch {
            errorMessage = error.userFacingMessage
            Haptics.error()
        }
    }

    /// Texte envoyé quand le post n'en a pas (le serveur en exige un) : la
    /// question d'un sondage seul, sinon une légende traduite. Un sondage seul
    /// partait sous « Photo SignalQuest », en français quelle que soit la
    /// langue (SOC-18).
    var fallbackBody: String {
        if let question = preparedPoll?.question?.trimmingCharacters(in: .whitespacesAndNewlines),
           !question.isEmpty {
            return question
        }
        if preparedPoll != nil { return String(localized: "Sondage") }
        if attachedSpeedtest != nil { return String(localized: "Mon dernier speedtest SignalQuest") }
        if finishedVoiceNote != nil, postImage == nil { return String(localized: "Note vocale") }
        return String(localized: "Photo SignalQuest")
    }

    func publish() async {
        guard !isBusy, !isLoadingPhoto, !isLoadingSpeedtest, !hasIncompletePoll else { return }
        if let quoted = quotedPost {
            await publishQuote(of: quoted)
            return
        }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Un sondage seul suffit : la question porte le message, exiger un
        // texte en plus obligerait à se répéter.
        guard !body.isEmpty || postImage != nil || attachedSpeedtest != nil || preparedPoll != nil
                || finishedVoiceNote != nil else { return }
        guard !isTextTooLong, !voiceRecorder.isRecording else { return }
        isBusy = true
        defer {
            isBusy = false
            takeRestoredWhileBusy()
        }
        do {
            // Le service ré-encode, réduit et retire les EXIF hors du main thread
            // AVANT la mise en file, puis garde l'envoi dans son outbox jusqu'à
            // l'accusé serveur.
            let imageData = imageDataForUpload
            let safeBody = body.isEmpty ? fallbackBody : body
            if let voiceNote = try finishedVoiceNote.map(Self.voiceNoteDraft) {
                // La note part par la même file que la photo : gardée sur disque jusqu'à l'accusé.
                _ = try await service.publishPost(
                    text: safeBody,
                    visibility: visibility.rawValue,
                    imageData: imageData,
                    imageMimeType: "image/jpeg",
                    targetType: attachedSpeedtest != nil ? "speedtest" : nil,
                    targetId: attachedSpeedtest?.id,
                    extraMetadata: attachedSpeedtest.map { ["speedtestId": .string($0.id)] },
                    voiceNote: voiceNote,
                    poll: preparedPoll,
                    locationPrecision: locationPrecisionToSend
                )
            } else {
                _ = try await service.publishPost(
                    text: safeBody,
                    visibility: visibility.rawValue,
                    imageData: imageData,
                    imageMimeType: "image/jpeg",
                    targetType: attachedSpeedtest != nil ? "speedtest" : nil,
                    targetId: attachedSpeedtest?.id,
                    extraMetadata: attachedSpeedtest.map { ["speedtestId": .string($0.id)] },
                    poll: preparedPoll,
                    locationPrecision: locationPrecisionToSend
                )
            }
            didPublish = true
            clearDraft()
            discardVoiceNote()
            Haptics.success()
        } catch where Self.staysQueued(error) {
            // Le post attend dans la file d'envoi : on le dit et on vide le
            // brouillon, sinon un second « Publier » le doublerait.
            isQueued = true
            errorMessage = nil
            clearDraft()
            discardVoiceNote()
        } catch {
            errorMessage = error.userFacingMessage
            Haptics.error()
        }
    }

    /// Citation : `POST /api/social/v2/posts` avec `quotedPostId`, par la file d'envoi (§A-1).
    private func publishQuote(of quoted: UnifiedSocialFeedItem) async {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !isTextTooLong else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            _ = try await service.publishPost(
                text: body, visibility: visibility.rawValue, imageData: imageDataForUpload, imageMimeType: "image/jpeg",
                poll: preparedPoll, locationPrecision: locationPrecisionToSend, quotedPostId: quoted.backendPostId
            )
            didPublish = true
            Haptics.success()
        } catch where Self.staysQueued(error) {
            isQueued = true
            errorMessage = nil
        } catch {
            errorMessage = Self.quoteFailureMessage(error) ?? error.userFacingMessage
            Haptics.error()
        }
    }

    /// Le fichier de la note et sa durée en millisecondes, tels qu'ils partent dans la file.
    nonisolated static func voiceNoteDraft(_ note: (url: URL, duration: TimeInterval)) throws -> SocialVoiceNoteDraft {
        SocialVoiceNoteDraft(data: try Data(contentsOf: note.url), durationMs: Int((note.duration * 1000).rounded()))
    }

    /// Refus propres à une citation (§A-1) ; nil pour les autres erreurs.
    nonisolated static func quoteFailureMessage(_ error: Error) -> String? {
        guard case .http(_, let code, _, _, _) = error as? APIError else { return nil }
        switch code {
        case "QUOTED_POST_NOT_FOUND": return String(localized: "Cette publication n’est plus disponible.")
        case "QUOTE_NOT_ALLOWED": return String(localized: "Cette publication ne peut pas être citée.")
        default: return nil
        }
    }

    /// Réseau absent ou serveur momentanément indisponible : le post reste dans
    /// la file. Un refus définitif l'en retire, et l'erreur reste affichée.
    static func staysQueued(_ error: Error) -> Bool {
        if error is URLError { return true }
        guard error is APIError else { return false }
        return !DraftIdempotencyKey.isFinalRefusal(error)
    }
}

/// Contenu reçu par « Partager vers SignalQuest » et déposé dans le composer :
/// le texte (lien compris) et UNE photo, la seule qu'une publication porte.
struct ComposerSharedContent: Identifiable {
    let id = UUID()
    let text: String
    let imageData: Data?
}

/// Pièce jointe choisie avant d'ouvrir le composer (ligne « Quoi de neuf ? »
/// du fil).
enum ComposerStartAttachment: String {
    case photo
    case speedtest
}

struct ComposerSheet: View {
    @EnvironmentObject private var services: AppServices
    @StateObject private var model: ComposerViewModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dismiss) private var dismiss
    @State private var selectedMode: ComposerMode = .edit
    @State private var format: ComposerFormat = .observation
    @State private var didStart = false
    /// Éditeur « Flouter » de la photo jointe (plan 3, vague 1).
    @State private var showBlurEditor = false
    @State private var confirmsClearDraft = false
    /// Feuille de l'audience par défaut, ouverte depuis le menu de l'audience.
    @State private var editingDefaultAudience: DefaultPostVisibility?
    @FocusState private var isInputFocused: Bool
    private let startingWith: ComposerStartAttachment?
    /// Appelé à la fermeture si une publication (ou une modification) a eu lieu,
    /// ou attend dans la file d'envoi : le fil se recharge alors, pas autrement.
    private let onPublished: () -> Void
    /// Photothèque ouverte d'emblée quand on arrive par le bouton Photo du fil.
    @State private var showStartPhotoPicker = false
    @State private var showsCamera = false
    /// Tendances du fil, pour les suggestions de `#…`.
    private let trendingHashtags: [TrendingHashtag]

    /// `editing` bascule le composer en édition et précharge le post.
    init(
        service: SocialFeedServicing,
        userService: UserServicing? = nil,
        editing: UnifiedSocialFeedItem? = nil,
        quoting: UnifiedSocialFeedItem? = nil,
        startingWith: ComposerStartAttachment? = nil,
        sharing: ComposerSharedContent? = nil,
        trendingHashtags: [TrendingHashtag] = [],
        onPublished: @escaping () -> Void = {}
    ) {
        self.onPublished = onPublished
        self.trendingHashtags = trendingHashtags
        self.startingWith = editing == nil && quoting == nil ? startingWith : nil
        // Créé une seule fois, dans l'autoclosure : la vue parente réévalue
        // cet init à chaque rendu, et un modèle neuf relit puis réécrit le
        // brouillon à chaque fois.
        _model = StateObject(wrappedValue: {
            let model = ComposerViewModel(service: service, userService: userService)
            model.trending = trendingHashtags
            if let editing { model.beginEditing(editing) }
            if let quoting { model.beginQuoting(quoting) }
            if let sharing { model.prefill(with: sharing) }
            return model
        }())
    }

    /// Saisie du sondage.
    private var pollEditor: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            TextField("Ta question (optionnel)", text: $model.pollQuestion)
                .font(SQType.body(.medium))
                .submitLabel(.next)
                .padding(.trailing, 36)

            ForEach($model.pollOptions) { $option in
                let position = (model.pollOptions.firstIndex { $0.id == option.id } ?? 0) + 1
                HStack(spacing: SQSpace.sm) {
                    TextField("Choix \(position)", text: $option.text)
                        .font(SQType.body)
                        .frame(minHeight: 44)
                    // Le retrait n'est offert qu'au-dessus du minimum : le
                    // proposer puis refuser l'action serait pire que l'absence.
                    if model.pollOptions.count > CreatePostPoll.minimumOptions {
                        Button {
                            model.pollOptions.removeAll { $0.id == option.id }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(SQColor.labelTertiary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(Text("Supprimer l'option \(position)"))
                    }
                }
                .padding(.vertical, SQSpace.xs)
            }

            if model.pollOptions.count < CreatePostPoll.maximumOptions {
                Button {
                    model.pollOptions.append(ComposerViewModel.PollOptionDraft())
                } label: {
                    Label("Ajouter une option", systemImage: "plus.circle")
                        .font(SQType.subhead(.semibold))
                        .foregroundStyle(SQColor.accentInk)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
            }

            if model.hasIncompletePoll {
                // Une consigne tant que rien n'est écrit, une erreur ensuite.
                Text("Il faut au moins deux options différentes.")
                    .font(SQType.caption(.medium))
                    .foregroundStyle(model.pollOptions.allSatisfy { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                                     ? SQColor.labelSecondary : SQColor.dangerInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Toggle("Choix multiples", isOn: $model.pollAllowMultiple)
                .font(SQType.subhead(.regular))
                .tint(SQColor.brandRed)
        }
        .padding(SQSpace.md)
        .sqSurface(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
    }

    /// Suggestions pendant la frappe de `@…` ou `#…`, comme sur les réseaux sociaux : une carte
    /// sous le texte, quatre lignes au plus, qui se referme dès que le jeton est fini.
    /// Mentions : avatar, nom, @pseudo, « Ami ». Hashtags : tendances avec leur nombre de
    /// publications, puis ceux qu'on suit (Alexandre, 26/11 : remplace les pastilles fixes).
    @ViewBuilder
    private var typingSuggestions: some View {
        if !model.mentionSuggestions.isEmpty {
            suggestionCard {
                let users = Array(model.mentionSuggestions.prefix(4))
                ForEach(Array(users.enumerated()), id: \.element.id) { index, user in
                    if index > 0 { Divider().padding(.leading, SQSpace.md + 36 + SQSpace.sm2) }
                    Button {
                        Haptics.selection()
                        model.applyMention(user.handle ?? user.displayName)
                    } label: {
                        HStack(spacing: SQSpace.sm2) {
                            SQAvatar(url: user.avatarUrl, name: user.displayName, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(user.displayName)
                                    .font(SQType.subhead(.semibold))
                                    .foregroundStyle(SQColor.label)
                                    .sqSingleLine()
                                if let handle = user.handle {
                                    Text(verbatim: "@\(handle)")
                                        .font(SQType.caption)
                                        .foregroundStyle(SQColor.labelSecondary)
                                        .sqSingleLine()
                                }
                            }
                            Spacer(minLength: 0)
                            if user.isFriend == true { suggestionTag("Ami") }
                        }
                        .padding(.horizontal, SQSpace.md)
                        .frame(minHeight: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Mentionner ") + Text(user.displayName))
                    .accessibilityIdentifier("composer.mention.\(user.id)")
                }
            }
        } else if !model.hashtagSuggestions.isEmpty {
            suggestionCard {
                let tags = Array(model.hashtagSuggestions.prefix(4))
                ForEach(Array(tags.enumerated()), id: \.element.id) { index, suggestion in
                    if index > 0 { Divider().padding(.leading, SQSpace.md + 36 + SQSpace.sm2) }
                    Button {
                        Haptics.selection()
                        model.applyHashtag(suggestion.tag)
                    } label: {
                        HStack(spacing: SQSpace.sm2) {
                            Image(systemName: "number")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(SQColor.chipInk)
                                .frame(width: 36, height: 36)
                                .sqGlassFill(SQColor.chip, in: Circle(), interactive: false)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: "#\(suggestion.tag)")
                                    .font(SQType.subhead(.semibold))
                                    .foregroundStyle(SQColor.label)
                                    .sqSingleLine()
                                if let count = suggestion.postCount, count > 0 {
                                    Text("\(count) publications")
                                        .font(SQType.caption)
                                        .foregroundStyle(SQColor.labelSecondary)
                                } else if suggestion.isFollowed {
                                    Text("Suivi")
                                        .font(SQType.caption)
                                        .foregroundStyle(SQColor.labelSecondary)
                                }
                            }
                            Spacer(minLength: 0)
                            if suggestion.isTrending { suggestionTag("Tendance") }
                        }
                        .padding(.horizontal, SQSpace.md)
                        .frame(minHeight: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Ajouter \("#" + suggestion.tag)"))
                    .accessibilityIdentifier("composer.hashtag.\(suggestion.tag)")
                }
            }
        }
    }

    /// Carte des suggestions : surface claire, coins doux, un liseré pour la détacher du texte.
    private func suggestionCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(.vertical, SQSpace.xs)
            .background(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous)
                    .strokeBorder(SQColor.separator, lineWidth: 1)
            )
            .transition(.opacity.combined(with: .move(edge: .top)))
    }

    /// Petite étiquette à droite d'une suggestion (« Ami », « Tendance »).
    private func suggestionTag(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(SQType.caption(.semibold))
            .foregroundStyle(SQColor.chipInk)
            .padding(.horizontal, SQSpace.sm)
            .padding(.vertical, 3)
            .sqGlassFill(SQColor.chip, in: Capsule(style: .continuous), interactive: false)
    }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                if selectedMode == .edit {
                    authorRow
                    if model.pollEnabled {
                        pollEditor
                            .overlay(alignment: .topTrailing) {
                                removeButton(label: "Retirer le sondage") {
                                    Haptics.selection()
                                    model.pollEnabled = false
                                }
                            }
                    }
                    if isOriginalPost {
                        ComposerFormatBar(selection: format, busy: model.isLoadingSpeedtest, choose: selectFormat)
                            .disabled(model.isBusy || model.isLoadingPhoto)
                        if format == .photo {
                            photoSource.transition(.opacity)
                        }
                    }
                }
                if selectedMode == .edit {
                    VStack(alignment: .leading, spacing: SQSpace.md) {
                        TextField(
                            text: $model.text,
                            prompt: model.isQuoting ? Text("Ajoute ton commentaire…") : Text("Quoi de neuf sur le réseau ?"),
                            axis: .vertical
                        ) {
                            model.isQuoting ? Text("Ton commentaire sur la publication citée") : Text("Quoi de neuf sur le réseau ?")
                        }
                            .lineLimit(3...20)
                            .font(SQFont.body(17, .regular, relativeTo: .body))
                            .textFieldStyle(.plain)
                            .focused($isInputFocused)
                            .padding(isOriginalPost ? SQSpace.md : 0)
                            .background(isOriginalPost ? SQColor.surface : .clear,
                                        in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                            .accessibilityIdentifier("feed.composer.text")

                        typingSuggestions
                            .sqAnimation(SQMotion.snappy, value: model.mentionSuggestions.map(\.id) + model.hashtagSuggestions.map(\.id))

                        // Citation (social-quotes r3) : le post cité, tel qu'il paraîtra en encart.
                        if let quoted = model.quotedPost {
                            FeedQuoteInset(quote: .available(quoted))
                                .accessibilityIdentifier("composer.quote")
                        }

                        // Note vocale : la barre d'enregistrement de la messagerie, puis l'aperçu à réécouter.
                        ComposerVoiceNoteSection(recorder: model.voiceRecorder)

                        if let image = model.postImage {
                            Color.clear.aspectRatio(1.55, contentMode: .fit)
                                .background {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                }
                                .clipShape(RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                                .overlay(alignment: .topTrailing) {
                                    removeButton(label: "Retirer l’image") {
                                        model.removeImage()
                                        format = model.attachedSpeedtest == nil ? .observation : .speedtest
                                        Haptics.medium()
                                    }
                                }
                                .overlay(alignment: .topLeading) {
                                    PhotoEditButton { showBlurEditor = true }
                                        .disabled(model.isLoadingPhoto || model.isBusy)
                                        .accessibilityIdentifier("composer.edit")
                                }
                                .transition(.opacity.combined(with: .scale(scale: 0.98)))
                        }

                        // Même bloc de mesure que dans le fil, avec sa croix.
                        if let speedtest = model.attachedSpeedtest {
                            FeedSpeedReceipt(test: speedtest)
                                .overlay(alignment: .topTrailing) {
                                    removeButton(label: "Retirer le speedtest") {
                                        model.detachSpeedtest()
                                        format = model.postImage == nil ? .observation : .photo
                                    }
                                }
                            speedtestLocation
                            if let date = speedtest.timestamp {
                                // C'est la dernière mesure enregistrée : sa date se voit
                                // avant de publier, surtout si elle n'est pas récente.
                                let isStale = Date().timeIntervalSince(date) > 6 * 3600
                                Text("Speedtest du \(date.sqFormatted(date: .medium))")
                                    .font(SQType.caption(isStale ? .semibold : .regular))
                                    .foregroundStyle(isStale ? SQColor.label : SQColor.labelSecondary)
                                    .accessibilityIdentifier("composer.speedtest.date")
                                if isStale {
                                    Text("Cette mesure n'est pas récente. Lance un nouveau speedtest si tu veux partager l'état actuel de ton réseau.")
                                        .font(SQType.caption)
                                        .foregroundStyle(SQColor.labelSecondary)
                                }
                            }
                            if speedtest.city != nil, model.locationPrecision == "none", speedtest.isSharedOnMap == true {
                                Text("Ton test public reste visible sur la carte des débits.")
                                    .font(SQType.caption)
                                    .foregroundStyle(SQColor.labelSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                } else {
                    PostPreviewCard(
                        author: model.previewAuthor,
                        text: model.text,
                        image: model.postImage,
                        speedtest: model.attachedSpeedtest,
                        visibility: model.visibility,
                        poll: model.preparedPoll,
                        showsCity: model.locationPrecisionToSend == "city",
                        containsVoiceNote: model.finishedVoiceNote != nil,
                        quotedPost: model.quotedPost
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }

                if model.isQueued {
                    Label("Envoi en attente : ta publication partira automatiquement dès que possible.",
                          systemImage: "clock.arrow.circlepath")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .accessibilityIdentifier("composer.queued")
                }
                if let error = model.errorMessage {
                    SQInlineError(message: error)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.top, SQSpace.md)
            .padding(.bottom, SQSpace.xxl)
            .sqReadableWidth()
            .sqAnimation(SQMotion.smooth, value: selectedMode)
            .sqAnimation(SQMotion.snappy, value: format)
            .sqAnimation(SQMotion.standard, value: model.attachedSpeedtest?.id)
            .sqAnimation(SQMotion.standard, value: model.postImage != nil)
            .sqAnimation(SQMotion.snappy, value: model.errorMessage)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    var body: some View {
        // Réserver la hauteur réelle du pied au-dessus du clavier. Les champs
        // du sondage ne défilent jamais sous les outils, y compris au focus.
        VStack(spacing: 0) {
            form
            VStack(spacing: 0) {
                if selectedMode == .edit { bottomToolbar }
                if isOriginalPost {
                    GradientButton("Publier", systemImage: "paperplane", isBusy: model.isBusy, action: submit)
                        .accessibilityIdentifier("composer.publish")
                        .disabled(!readyToSubmit)
                        .padding(.horizontal, SQSpace.lg)
                        .padding(.vertical, SQSpace.sm)
                }
            }
            .sqReadableWidth()
            .background { SQPageSurface(fallback: isOriginalPost ? SQColor.bg : SQColor.surface) }
            .fixedSize(horizontal: false, vertical: true)
        }
        .task {
            await model.loadUserProfile()
        }
        .task { await applyDefaultAudience() }
        .sqPresent(item: $editingDefaultAudience) { current in
            DefaultPostVisibilitySheet(mode: .settings(current: current)) { saved in
                model.applyDefaultAudience(saved.composerVisibility)
            }
        }
        .task {
            if startingWith == .speedtest { await model.attachLatestSpeedtest() }
        }
        .onAppear {
            guard !didStart else { return }
            didStart = true
            if startingWith == .photo {
                format = .photo
                showStartPhotoPicker = true
            } else if startingWith == .speedtest {
                format = .speedtest
            } else if model.previewImage != nil {
                format = .photo
            } else if !isOriginalPost {
                isInputFocused = true
            }
        }
        .photosPicker(isPresented: $showStartPhotoPicker, selection: $model.selectedItem, matching: .images)
        .sqCover(isPresented: $showsCamera) {
            CameraCapturePicker(isPresented: $showsCamera) { model.loadCapturedPhoto($0) }
                .ignoresSafeArea()
        }
        .onChangeCompat(of: model.selectedItem) { _, _ in
            Task { await model.loadPickerImage() }
        }
        .sqConfirmation("Supprimer le brouillon ?", isPresented: $confirmsClearDraft) {
            SQAction("Supprimer", role: .destructive) {
                model.clearDraft()
                Haptics.medium()
            }
        } message: {
            Text("Le texte que tu as écrit sera effacé.")
        }
        .sqCover(isPresented: $showBlurEditor) {
            if let image = model.editSource ?? model.previewImage {
                PhotoEditorView(image: image, edits: model.photoEdits) { edited, edits in
                    guard !model.isLoadingPhoto, model.editSource === image else { return }
                    model.applyEdits(edited, edits)
                }
            }
        }
        .onDisappear {
            // Fermer le composeur coupe le micro : la session audio resterait active (AF-MSG-10).
            if model.voiceRecorder.isRecording { model.discardVoiceNote() }
            if model.didPublish || model.isQueued { onPublished() }
        }
        // Arrière-plan : le micro s'arrête, la note reste en aperçu.
        .onChangeCompat(of: scenePhase) { _, phase in
            if phase == .background, model.voiceRecorder.isRecording { model.voiceRecorder.stop() }
        }
        .sqSheetBar(sheetTitle, closeIdentifier: "composer.close", background: isOriginalPost ? SQColor.bg : SQColor.surface) {
            sheetActions
        }
        .sqSheet(background: isOriginalPost ? SQColor.bg : SQColor.surface)
    }

    /// §8 : la valeur connue d'abord, puis celle du serveur si rien n'est encore
    /// lu ; hors ligne ou ancien serveur, le post reste sur amis.
    private func applyDefaultAudience() async {
        let store = services.defaultPostVisibility
        model.applyDefaultAudience(store.composerPrefill())
        guard !model.isEditing, store.state() == nil, !store.isUnsupported(),
              let owner = LocalAccountScope.sessionSnapshot(),
              (try? await services.privacy.scoped(to: owner).get()) != nil,
              LocalAccountScope.sessionSnapshot() == owner else { return }
        model.applyDefaultAudience(store.composerPrefill())
    }

    /// Titre de l'en-tête : la citation, la modification ou une nouvelle publication.
    private var sheetTitle: Text {
        if model.isQuoting { return Text("Citer") }
        return model.isEditing ? Text("Publication") : Text("Publier")
    }

    /// Avant la croix : brouillon à vider, « Aperçu » et « Publier » (ou « Enregistrer »).
    @ViewBuilder
    private var sheetActions: some View {
        // En modification, le brouillon d'une autre publication n'est pas concerné.
        if !model.isQuoting, !model.isEditing, !model.text.isEmpty {
            SQIconButton("trash", label: "Supprimer le brouillon", identifier: "composer.clearDraft") {
                confirmsClearDraft = true
            }
        }
        SQSheetActionButton(selectedMode == .edit ? "Aperçu" : "Rédiger", prominent: false,
                            identifier: "composer.preview") {
            isInputFocused = false
            selectedMode = selectedMode == .edit ? .preview : .edit
        }
        if !isOriginalPost {
            SQSheetActionButton(model.isEditing ? "Enregistrer" : "Publier", isBusy: model.isBusy,
                                identifier: "composer.publish", action: submit)
                .disabled(!model.canPublish)
        }
    }

    private var readyToSubmit: Bool {
        guard model.canPublish else { return false }
        guard isOriginalPost else { return true }
        switch format {
        case .photo: return model.postImage != nil
        case .speedtest: return model.attachedSpeedtest != nil
        case .observation: return true
        }
    }

    private func submit() {
        guard readyToSubmit else { return }
        isInputFocused = false
        Task {
            let isNewPost = !model.isEditing
            if model.isEditing { await model.saveEdit() } else { await model.publish() }
            guard model.didPublish else { return }
            dismiss()
            if isNewPost {
                Task { await services.notificationPriming.considerPriming(after: .postPublished) }
            }
        }
    }

    private var isOriginalPost: Bool { !model.isEditing && !model.isQuoting }

    private func selectFormat(_ choice: ComposerFormat) {
        format = choice
        isInputFocused = choice == .observation
        model.chooseFormat(choice)
        if choice == .speedtest { Task { await model.attachLatestSpeedtest() } }
    }

    private var photoSource: some View {
        HStack(spacing: SQSpace.sm) {
            Button { showStartPhotoPicker = true } label: {
                Label(model.previewImage == nil ? "Ajouter une photo" : "Changer la photo", systemImage: "photo")
                    .font(SQType.callout(.semibold))
                    .padding(.horizontal, SQSpace.md)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.md))
            }
            .accessibilityIdentifier("composer.photo.library")
            if model.isLoadingPhoto { SQSpinner() }
            if CameraCapturePicker.isAvailable {
                Button { showsCamera = true } label: {
                    Image(systemName: "camera").font(SQType.heading)
                        .frame(width: 48, height: 48)
                        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.md))
                }
                .accessibilityLabel("Prendre une photo")
                .accessibilityIdentifier("composer.feed.camera")
            }
        }
        .foregroundStyle(SQColor.label)
        .buttonStyle(SQPressButtonStyle())
        .disabled(model.isLoadingPhoto || model.isBusy)
    }

    @ViewBuilder private var speedtestLocation: some View {
        if let city = model.attachedSpeedtest?.city {
            let shown = model.locationPrecision == "city"
            Button {
                Haptics.selection()
                model.locationPrecision = shown ? "none" : "city"
            } label: {
                HStack(spacing: SQSpace.md) {
                    Image(systemName: shown ? "mappin.and.ellipse" : "mappin.slash")
                    Text(verbatim: shown ? city : String(localized: "Sans lieu")).font(SQType.callout(.semibold))
                    Spacer()
                    Image(systemName: shown ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(shown ? SQColor.accentInk : SQColor.labelSecondary)
                }
                .padding(.horizontal, SQSpace.md)
                .frame(minHeight: 48)
                .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.md))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Lieu affiché")
            .accessibilityValue(shown ? Text(verbatim: city) : Text("Aucun lieu"))
            .accessibilityHint(shown ? "Masque le lieu aux autres" : "Affiche la commune aux autres")
            .accessibilityAddTraits(shown ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("composer.location")
        }
    }

    /// Ton nom et l'audience, avant d'écrire : on sait qui lira.
    private var authorRow: some View {
        let author = model.previewAuthor
        return HStack(spacing: SQSpace.sm2) {
            SQAvatar(url: author.avatarUrl, name: author.displayName, size: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(author.displayName)
                    .font(SQType.subhead(.bold))
                    .foregroundStyle(SQColor.label)
                    .lineLimit(1)
                SQMenu("Visibilité") {
                    SQActionSection {
                        ForEach(SocialVisibility.allCases) { value in
                            SQActionCheck(value.label, systemImage: value.icon, isOn: model.visibility == value) {
                                model.chooseVisibility(value)
                            }
                        }
                    }
                    // Le réglage n'est proposé que si le serveur le sert (§6).
                    if !model.isEditing, let state = services.defaultPostVisibility.state() {
                        SQActionSection {
                            SQAction("Audience par défaut…", systemImage: "gearshape") { editingDefaultAudience = state.value }
                                .accessibilityIdentifier("composer.defaultAudience")
                        }
                    }
                } label: {
                    HStack(spacing: SQSpace.xs) {
                        Image(systemName: model.visibility.icon)
                            .font(.system(size: 11, weight: .bold))
                        Text(model.visibility.label)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .font(SQType.caption(.bold))
                    .foregroundStyle(SQColor.chipInk)
                    .padding(.horizontal, SQSpace.sm2)
                    .padding(.vertical, SQSpace.xs)
                    .sqGlassFill(SQColor.chip, in: Capsule(style: .continuous), interactive: false)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Visibilité")
                .accessibilityValue(model.visibility.label)
                .accessibilityIdentifier("composer.visibility")
            }
            Spacer(minLength: 0)
        }
    }

    /// Croix ronde posée sur une pièce jointe (cible de 44 pt).
    private func removeButton(label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(SQColor.label)
                .frame(width: 28, height: 28)
                .sqSurface(SQColor.chip, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel(label)
    }

    private var bottomToolbar: some View {
        HStack(spacing: SQSpace.sm) {
            // Modifier un post ne change que son texte et sa visibilité : ces
            // ajouts étaient proposés puis ignorés (AF-FIL-05).
            if !model.isEditing {
                // Libellés tant qu'ils tiennent ; icônes seules sinon.
                ViewThatFits(in: .horizontal) {
                    attachmentTools(showsLabels: true)
                    attachmentTools(showsLabels: false)
                }
                .layoutPriority(1)
            }
            Spacer(minLength: 0)
            characterCounter
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.xs)
        .background { SQPageSurface(fallback: isOriginalPost ? SQColor.bg : SQColor.surface) }
        .overlay(alignment: .top) {
            Rectangle().fill(SQColor.separator).frame(height: 1 / displayScale)
        }
    }

    /// Outils complémentaires et pièces jointes autorisées pour une citation.
    private func attachmentTools(showsLabels: Bool) -> some View {
        // L'étiquette de PhotosPicker est une fermeture `@Sendable` : l'état du modèle
        // (fil principal) est lu avant, pas dedans (IOS-009).
        let photoChip = ComposerToolChip(title: "Photo", systemImage: "photo", isOn: model.previewImage != nil, showsLabel: showsLabels)
        return HStack(spacing: SQSpace.xs2) {
            if model.isQuoting {
                PhotosPicker(selection: $model.selectedItem, matching: .images) { photoChip }
                    .accessibilityLabel("Ajouter une photo")
                if CameraCapturePicker.isAvailable {
                    Button { showsCamera = true } label: {
                        ComposerToolChip(title: "Appareil photo", systemImage: "camera", isOn: false, showsLabel: showsLabels)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Prendre une photo")
                    .accessibilityIdentifier("composer.feed.camera")
                }
            }

            Button {
                Haptics.selection()
                isInputFocused = false
                model.pollEnabled.toggle()
            } label: {
                ComposerToolChip(title: "Sondage", systemImage: "chart.bar.xaxis", isOn: model.pollEnabled, showsLabel: showsLabels)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sondage")
            .accessibilityAddTraits(model.pollEnabled ? [.isButton, .isSelected] : .isButton)

            // Une note vocale (60 s), comme Android ; pas dans une citation, qui reste un commentaire écrit.
            if !model.isQuoting {
                let hasVoice = model.finishedVoiceNote != nil
                Button {
                    Haptics.selection()
                    if hasVoice { model.discardVoiceNote() } else { Task { await model.voiceRecorder.start() } }
                } label: {
                    ComposerToolChip(title: "Note vocale", systemImage: "mic", isOn: hasVoice, showsLabel: showsLabels)
                }
                .buttonStyle(.plain)
                .disabled(model.voiceRecorder.isRecording)
                .accessibilityLabel(hasVoice ? "Retirer la note vocale" : "Enregistrer une note vocale")
                .accessibilityIdentifier("composer.voiceNote")
            }
        }
    }

    /// Caractères restants, à l'encre secondaire ; encre carmin puis rouge à l'approche de la limite.
    private var characterCounter: some View {
        let limit = 500
        let remaining = limit - model.text.count
        let ink = remaining < 0 ? SQColor.dangerInk : (remaining <= 100 ? SQColor.label : SQColor.labelSecondary)
        // Près de la limite, une icône s'ajoute à l'encre : l'alerte ne tient pas qu'à la couleur.
        return HStack(spacing: SQSpace.xs) {
            if remaining <= 100 {
                Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
            }
            Text(verbatim: remaining.formatted())
                .monospacedDigit()
                .contentTransition(.numericText())
        }
            .font(SQType.caption(.semibold))
            .foregroundStyle(ink)
            .sqAnimation(SQMotion.snappy, value: remaining)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(remaining) caractères restants"))
            .accessibilityIdentifier("composer.remaining")
    }

}

struct PostPreviewCard: View {
    let author: SocialFeedAuthor
    let text: String
    let image: UIImage?
    let speedtest: SocialShareableSpeedtest?
    let visibility: SocialVisibility
    /// Sondage prêt à l'envoi : l'aperçu le montre, il part avec la publication.
    var poll: CreatePostPoll? = nil
    var showsCity = false
    var containsVoiceNote = false
    var quotedPost: UnifiedSocialFeedItem? = nil

    private var displayText: String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty { return value }
        if let question = poll?.question, !question.isEmpty { return question }
        if poll != nil { return String(localized: "Sondage") }
        if speedtest != nil { return String(localized: "Mon dernier speedtest SignalQuest") }
        if image != nil { return String(localized: "Photo SignalQuest") }
        if containsVoiceNote { return String(localized: "Note vocale") }
        return String(localized: "Quoi de neuf sur le réseau ?")
    }

    private var byline: some View {
        HStack(spacing: SQSpace.sm) {
            SQAvatar(url: author.avatarUrl, name: author.displayName, size: 40)
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text(author.displayName).font(SQType.rowTitle)
                Label(visibility.label, systemImage: visibility.icon)
                    .font(SQType.caption(.semibold))
            }
            Spacer(minLength: SQSpace.sm)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            if let image {
                FeedPhotoFrame {
                    VStack(alignment: .leading, spacing: 0) {
                        byline
                            .padding(.horizontal, SQSpace.lg)
                            .padding(.top, SQSpace.md)
                            .padding(.bottom, SQSpace.xs)
                            .background { FeedPhotoScrim(top: true) }
                        Spacer(minLength: 94)
                        VStack(alignment: .leading, spacing: SQSpace.sm) {
                            if showsCity, let city = speedtest?.city {
                                Label(city, systemImage: "mappin").font(SQType.subhead(.semibold))
                            }
                            Text(verbatim: displayText)
                                .font(SQFont.display(20, .semibold, relativeTo: .title2))
                                .tracking(-0.75)
                                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: SQSpace.xl) {
                                Image(systemName: "heart")
                                Image(systemName: "bubble.right")
                                if visibility == .publicWorld { Image(systemName: "paperplane") }
                                Spacer()
                                Image(systemName: "bookmark")
                            }
                            .frame(minHeight: 44)
                            .accessibilityHidden(true)
                        }
                        .padding(.horizontal, SQSpace.lg)
                        .padding(.bottom, SQSpace.sm)
                        .background { FeedPhotoScrim(top: false) }
                    }
                }
                .foregroundStyle(SQColor.onGlass)
                .frame(maxWidth: .infinity)
                .background {
                    GeometryReader { proxy in
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                    }
                }
                .padding(.horizontal, -SQSpace.lg)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("composer.preview.photo")
                if displayText.count > 88 || displayText.contains(where: \.isNewline) {
                    Text(verbatim: displayText).font(SQType.body).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                byline
                Text(verbatim: displayText).font(SQType.body).fixedSize(horizontal: false, vertical: true)
                if showsCity, let city = speedtest?.city {
                    Label(city, systemImage: "mappin").font(SQType.caption(.semibold))
                }
            }
            if let quotedPost { FeedQuoteInset(quote: .available(quotedPost)) }
            if let speedtest { FeedSpeedReceipt(test: speedtest) }
            if containsVoiceNote {
                Label("Note vocale", systemImage: "waveform")
                    .font(SQType.callout(.semibold)).padding(SQSpace.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.md))
            }
            // Sondage : question et choix, sans vote possible dans l'aperçu.
            if let poll {
                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    if let question = poll.question, !question.isEmpty {
                        Text(verbatim: question)
                            .font(SQType.body(.semibold))
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(Array(poll.options.enumerated()), id: \.offset) { _, option in
                        Text(verbatim: option)
                            .font(SQType.subhead)
                            .foregroundStyle(SQColor.label)
                            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                            .padding(.horizontal, SQSpace.md)
                            .overlay(
                                RoundedRectangle(cornerRadius: SQRadius.sm, style: .continuous)
                                    .stroke(SQColor.separator, lineWidth: 1)
                            )
                    }
                }
                .padding(SQSpace.md)
                .sqSurface(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
            }

        }
        .foregroundStyle(SQColor.label)
    }
}

/// Outil de la barre du compositeur : nom visible, plein encre quand actif.
private struct ComposerToolChip: View {
    let title: LocalizedStringKey
    let systemImage: String
    let isOn: Bool
    let showsLabel: Bool
    var isLoading = false

    var body: some View {
        HStack(spacing: SQSpace.xs2) {
            if isLoading {
                SQSpinner().controlSize(.mini).tint(SQColor.label)
            } else {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
            }
            if showsLabel {
                Text(title)
                    .font(SQType.subhead(.semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .foregroundStyle(isOn ? SQColor.onInk : SQColor.label)
        .padding(.horizontal, SQSpace.sm2)
        .frame(minHeight: 36)
        .background(isOn ? SQColor.label : SQColor.surface, in: Capsule(style: .continuous))
        .overlay {
            Capsule(style: .continuous).strokeBorder(isOn ? Color.clear : SQColor.separator, lineWidth: 1)
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// Note vocale dans le composeur : l'enregistrement en cours, puis l'aperçu à réécouter ou retirer.
struct ComposerVoiceNoteSection: View {
    @ObservedObject var recorder: VoiceNoteRecorder
    @ObservedObject private var player = VoiceNotePlayer.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch recorder.state {
        case .recording:
            VoiceNoteRecordingBar(recorder: recorder, onCancel: { recorder.cancel() }, onStop: { _ = recorder.stop() })
        case let .finished(url, duration):
            finished(url: url, duration: duration)
        case .permissionDenied:
            failure(String(localized: "Autorise le micro dans les Réglages pour enregistrer."), showsSettings: true)
        case let .failed(message):
            failure(message, showsSettings: false)
        case .idle:
            EmptyView()
        }
    }

    private func finished(url: URL, duration: TimeInterval) -> some View {
        let active = player.isActive(url)
        return HStack(spacing: SQSpace.sm) {
            Button {
                Haptics.selection()
                player.toggle(url: url)
            } label: {
                Image(systemName: player.isPlaying(url) ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(SQColor.onAccent)
                    .frame(width: 34, height: 34)
                    .background(SQColor.brandRed, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying(url) ? "Mettre en pause" : (active ? "Reprendre la lecture" : "Toucher pour écouter"))
            .accessibilityValue(Text(verbatim: VoiceNotePlayer.formatted(duration)))
            .accessibilityIdentifier("composer.voiceNote.play")
            VoiceWaveform(levels: VoiceNoteRecorder.waveform(from: recorder.levels), progress: active ? player.progress : 0)
                .frame(height: 26)
            Text(verbatim: VoiceNotePlayer.formatted(active ? player.elapsed : duration))
                .font(SQType.caption)
                .monospacedDigit()
                .foregroundStyle(SQColor.labelSecondary)
                .accessibilityHidden(true)
            Button {
                Haptics.medium()
                recorder.cancel()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(SQColor.dangerInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Retirer la note vocale")
            .accessibilityIdentifier("composer.voiceNote.delete")
        }
        .padding(.horizontal, SQSpace.xs)
        .padding(.vertical, SQSpace.xxs)
        .background(SQColor.chip.opacity(0.6), in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.voiceNote.ready")
    }

    private func failure(_ message: String, showsSettings: Bool) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Text(verbatim: message)
                .font(SQType.caption)
                .foregroundStyle(SQColor.dangerInk)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("composer.voiceNote.error")
            HStack(spacing: SQSpace.md) {
                Button("Réessayer") { Task { await recorder.start() } }
                    .frame(minHeight: 44)
                if showsSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("Ouvrir les Réglages") { openURL(url) }
                        .frame(minHeight: 44)
                }
                Button("Annuler") { recorder.cancel() }
                    .frame(minHeight: 44)
            }
            .font(SQType.caption(.semibold))
            .foregroundStyle(SQColor.brandRed)
        }
    }
}
