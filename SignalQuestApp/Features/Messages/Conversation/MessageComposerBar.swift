import SwiftUI
import PhotosUI
import UIKit

/// Barre de saisie isolée (PERF-MSG-01) : possède son propre `@State text` afin que la
/// frappe n'invalide PAS le corps de `ConversationDetailView` (et donc la liste des
/// messages) à chaque caractère. Le parent POUSSE du texte (pré-remplissage édition,
/// vidage après envoi) via `seedText`/`seedToken` (appliqué au seul changement de
/// token) ; il REÇOIT le texte courant via les closures d'action.
struct MessageComposerBar: View {
    let canSend: Bool
    let isSending: Bool
    let isSharingLocation: Bool
    let isE2EE: Bool
    /// Faux dans une conversation v2 (§13) : « Programmer l'envoi » disparaît.
    var canSchedule = true
    /// Vrai en clair et dans une conversation v2 : « Partager en direct » reste au menu.
    var canLiveShare = true
    /// Vrai pendant la modification d'un message : une photo jointe partirait
    /// comme un message à part, sans rapport avec l'édition.
    var isEditing = false
    /// Des pièces jointes attendent dans le plateau au-dessus : envoyer reste
    /// possible sans texte, et le micro cède la place au bouton d'envoi.
    var hasStagedAttachments = false
    /// Conversation chiffrée en v2 : photos, vidéos et fichiers partent en blobs chiffrés (E2EE-AUTO §7.7).
    var encryptedMedia = false
    let seedText: String
    let seedToken: Int
    /// Change quand le parent demande le clavier (« Répondre », « Modifier »).
    var focusToken = 0
    @Binding var ephemeralEnabled: Bool
    /// Durée des messages éphémères de la conversation, annoncée dans le menu « + ».
    var ephemeralSeconds = ConversationSecretPolicy.defaultEphemeralSeconds
    let onTyping: (String) -> Void
    let onSend: (String) -> Void
    let onPoll: () -> Void
    let onSchedule: (String) -> Void
    let onShareLocation: () -> Void
    let onLiveShare: () -> Void
    /// Photos choisies dans la photothèque (10 au plus), avec le texte déjà tapé en légende.
    let onPickPhotos: ([PhotosPickerItem], String) -> Void
    /// Document choisi dans Fichiers, avec le texte déjà tapé en légende.
    var onPickFile: (URL, String) -> Void = { _, _ in }
    /// Fichier demandé dans une conversation chiffrée : le parent explique pourquoi c'est impossible.
    var onFilesUnavailable: () -> Void = {}
    /// « Coller » du menu « + » : le parent lit alors le presse-papiers, sur ce geste seulement.
    var onPaste: () -> Void = {}
    /// ↑ dans un champ vide (clavier de l'iPad) : modifier le dernier message envoyé.
    var onEditLast: () -> Void = {}
    /// Photo prise avec l'appareil (JPEG), avec le texte déjà tapé en légende.
    let onCapturePhoto: (Data, String) -> Void
    /// Note vocale enregistrée : fichier m4a et durée mesurée.
    let onVoiceNote: (URL, TimeInterval) -> Void
    /// Membres à proposer après « @ » (plan 3, vague 2) ; `nil` hors des
    /// groupes non chiffrés.
    var mentionSuggestions: ((String) async -> [MentionCandidate])? = nil

    var conversationID: String?
    var split = false
    @Environment(\.sqConversationContinuity) private var continuity
    @State private var text = ""
    /// Texte posé par le parent (brouillon, début d'édition) : le `onChange` qu'il
    /// déclenche ne doit pas passer pour de la frappe, sinon l'autre voit un faux « écrit… ».
    @State private var seededValue: String?
    /// Le champ UIKit derrière `TextField`, relu après un vidage (voir `settleClearedField`).
    @State private var fieldLink = ComposerFieldLink()
    @State private var settling: Task<Void, Never>?
    @State private var mentionCandidates: [MentionCandidate] = []
    @State private var mentionTask: Task<Void, Never>?
    @FocusState private var fieldFocused: Bool
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showsCamera = false
    @State private var showsFileImporter = false
    @StateObject private var recorder = VoiceNoteRecorder()
    /// Un appel en cours garde le micro : pas de note vocale tant qu'il dure.
    @EnvironmentObject private var callManager: CallManager
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        bar
            // Quitter la conversation abandonne l'enregistrement en cours : la
            // session audio restait active (autres apps atténuées) et le fichier
            // temporaire orphelin (AF-MSG-10). Une note déjà enregistrée, pas encore envoyée,
            // est gardée pour le retour (comme le brouillon de texte).
            .onDisappear {
                if recorder.isRecording { recorder.cancel() }
                if case .finished = recorder.state {
                    if let conversationID, let parked = recorder.parkFinished() {
                        VoiceNoteDraftStore.shared.keep(
                            .init(url: parked.url, duration: parked.duration, levels: parked.levels),
                            for: conversationID
                        )
                    } else {
                        recorder.cancel()
                    }
                }
            }
            .onAppear {
                guard let conversationID, recorder.state == .idle,
                      let draft = VoiceNoteDraftStore.shared.take(for: conversationID) else { return }
                recorder.restoreFinishedDraft(url: draft.url, duration: draft.duration, levels: draft.levels)
            }
            // Arrière-plan : le micro s'arrête, la note reste en brouillon.
            .onChangeCompat(of: scenePhase) { _, phase in
                if phase == .background, recorder.isRecording { recorder.stop() }
            }
    }

    @ViewBuilder
    private var bar: some View {
        // Pendant l'enregistrement, la barre est REMPLACÉE : garder le champ de
        // saisie inviterait à taper alors que le micro tourne, et laisserait
        // croire qu'on peut faire les deux.
        if recorder.isRecording {
            VoiceNoteRecordingBar(
                recorder: recorder,
                onCancel: { recorder.cancel() },
                onStop: { _ = recorder.stop() }
            )
            .transition(.opacity)
        } else if case let .finished(url, duration) = recorder.state {
            VoiceNoteDraftBar(
                url: url,
                duration: duration,
                levels: recorder.levels,
                onDelete: { recorder.cancel() },
                onSend: {
                    guard let draft = recorder.takeFinished() else { return }
                    onVoiceNote(draft.url, draft.duration)
                }
            )
        } else if recorder.state == .permissionDenied {
            voiceNoteFailure(String(localized: "Autorise le micro dans les Réglages pour enregistrer."), showSettings: true)
        } else if case let .failed(message) = recorder.state {
            voiceNoteFailure(message, showSettings: false)
        } else {
            standardBar
        }
    }

    private func voiceNoteFailure(_ message: String, showSettings: Bool) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text(message)
                .font(SQType.caption)
                .foregroundStyle(SQColor.dangerInk)
                .accessibilityIdentifier("voiceNote.error")
            VStack(alignment: .leading, spacing: 0) {
                Button("Réessayer") { Task { await recorder.start() } }
                    .frame(minHeight: 44)
                if showSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("Ouvrir les Réglages") { openURL(url) }
                        .frame(minHeight: 44)
                }
                Button("Annuler") { recorder.cancel() }
                    .frame(minHeight: 44)
            }
            .font(SQType.caption)
            .foregroundStyle(SQColor.brandRed)
        }
        .padding(SQSpace.md)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        .padding(.horizontal, SQSpace.md)
    }

    private var standardBar: some View {
        VStack(spacing: 0) {
            if !mentionCandidates.isEmpty { mentionStrip }
            if showsMic && callManager.activeCall != nil {
                Text("Indisponible pendant un appel")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, SQSpace.md)
                    .accessibilityIdentifier("voiceNote.unavailable")
            }
            inputRow
        }
    }

    /// Le micro prend la place du bouton d'envoi tant qu'il n'y a rien à envoyer.
    private var showsMic: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasStagedAttachments && !isSending
            && (!isE2EE || encryptedMedia)
    }

    /// « + » rond, champ blanc avec le trombone dedans, puis micro rond ou
    /// envoi encre dès qu'il y a du texte.
    /// Actions du « + » (feuille d'actions Halo, lot UI 4b), sorties du corps : imbriquées
    /// dans la rangée, elles saturaient le vérificateur de types.
    @ViewBuilder
    private var addActions: some View {
        SQActionSection {
            if canSchedule {
                SQAction("Programmer l'envoi", systemImage: "clock") { onSchedule(text) }
            }
            // Les contenus structurés et médias v1 exposeraient encore
            // leurs métadonnées : ils restent masqués jusqu'au runtime v2.
            if !isE2EE || encryptedMedia {
                SQAction("Créer un sondage", systemImage: "chart.bar") { onPoll() }
            }
            if !isE2EE {
                SQAction("Partager ma position", systemImage: "location.fill") { onShareLocation() }
            }
            if canLiveShare {
                SQAction("Partager en direct", systemImage: "dot.radiowaves.left.and.right") { onLiveShare() }
            }
            // Documents et vidéos : en clair par la route des pièces jointes, chiffrés en blobs en v2.
            SQAction("Joindre un fichier", systemImage: "doc") {
                if isE2EE && !encryptedMedia { onFilesUnavailable() } else { showsFileImporter = true }
            }
            .disabled(isEditing)
            // Photo ou texte du presse-papiers : lu seulement à cet appui.
            SQAction("Coller", systemImage: "doc.on.clipboard") { onPaste() }
                .disabled(isEditing)
        }
        SQActionSection {
            SQActionToggle(Text(String(localized: "Messages éphémères (\(ProtectedConversationSheet.durationLabel(ephemeralSeconds)))")),
                           systemImage: "timer", isOn: $ephemeralEnabled)
        }
    }

    private var addButtonLabel: some View {
        Image(systemName: "plus")
            .font(.system(size: 17, weight: .semibold))
            // Grisé tant que le chiffrement est verrouillé : la couleur
            // imposée masquait l'état désactivé du menu.
            .foregroundStyle(canSend && !isSending && !isSharingLocation ? SQColor.label : SQColor.labelTertiary)
            .frame(width: 44, height: 44)
            .sqGlassSurface(SQColor.chip, in: Circle(), interactive: true)
            .contentShape(Circle())
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: SQSpace.sm) {
            SQMenu("Ajouter au message") {
                addActions
            } label: {
                addButtonLabel
            }
            .disabled(!canSend || isSending || isSharingLocation)
            .accessibilityLabel("Plus d'actions")

            HStack(alignment: .bottom, spacing: 0) {
                TextField(canSend ? "Message…" : "Chiffrement à déverrouiller", text: $text,
                          prompt: SQFormPrompt.text(canSend ? "Message…" : "Chiffrement à déverrouiller"),
                          axis: .vertical)
                    .lineLimit(1...4)
                    .font(SQType.body)
                    .foregroundStyle(SQColor.label)
                    .focused($fieldFocused)
                    .onAppear {
                        if let conversationID, continuity?.shouldRestoreFocus(id: conversationID, split: split) == true {
                            fieldFocused = true
                        }
                    }
                    .onChangeCompat(of: fieldFocused) { _, active in
                        if let conversationID { continuity?.focus(active, id: conversationID, split: split) }
                    }
                    .padding(.leading, SQSpace.cardPadding)
                    .padding(.trailing, isE2EE && !encryptedMedia ? SQSpace.cardPadding : SQSpace.xs)
                    .padding(.vertical, SQSpace.sm)
                    .frame(minHeight: 44)
                    .disabled(!canSend)
                    .accessibilityIdentifier("composer.field")
                    .background(ComposerFieldAnchor(link: fieldLink).accessibilityHidden(true))

                // Le trombone vit dans le champ ; la photo part avec le texte
                // déjà tapé en légende.
                if !isE2EE || encryptedMedia {
                    // Absent sur simulateur et sur les appareils sans caméra.
                    if Self.cameraAvailable {
                        Button { showsCamera = true } label: {
                            Image(systemName: "camera")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(SQColor.labelSecondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSend || isSending || isEditing)
                        .accessibilityLabel("Prendre une photo")
                        .accessibilityIdentifier("composer.camera")
                    }
                    PhotosPicker(selection: $pickerItems, maxSelectionCount: 10, matching: .any(of: [.images, .videos])) {
                        Image(systemName: "paperclip")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(SQColor.labelSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .disabled(!canSend || isSending || isEditing)
                    .accessibilityLabel("Joindre des photos ou des vidéos")
                }
            }
            // Toute la capsule ouvre le clavier, pas seulement la ligne de
            // texte qu'elle entoure : le fond reçoit les touchers autour.
            .background {
                // Le champ garde son fond et son filet Halo dans les deux apparences : il est posé
                // sur le papier opaque du compositeur, où un verre se confondait avec le fond
                // (relecture du 17/12). Les boutons ronds, eux, sont en verre.
                Color.clear
                    .sqGlassFill(SQColor.surface, outline: SQColor.separator,
                                 in: RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: false,
                                 glassWhenEnabled: false)
                    .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .onTapGesture { if canSend { fieldFocused = true } }
            }

            // Micro OU envoi, selon qu'il y a du texte : c'est la convention de
            // toutes les messageries, et ça évite un bouton de plus dans une
            // barre déjà dense.
            if showsMic {
                let inCall = callManager.activeCall != nil
                Button {
                    Haptics.selection()
                    Task { await recorder.start() }
                } label: {
                    Image(systemName: "mic")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(inCall ? SQColor.labelTertiary : SQColor.label)
                        .frame(width: 44, height: 44)
                        .sqGlassSurface(SQColor.chip, in: Circle(), interactive: true)
                        .contentShape(Circle())
                }
                .disabled(!canSend || inCall)
                .accessibilityLabel(inCall ? "Indisponible pendant un appel" : "Enregistrer une note vocale")
            } else {
            let sendable = (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasStagedAttachments)
                && !isSending && canSend
            Button {
                onSend(text)
            } label: {
                Image(systemName: isSending ? "hourglass" : "paperplane.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(sendable ? SQColor.onInk : SQColor.labelTertiary)
                    .frame(width: 44, height: 44)
                    // Liquid Glass (lot 4) : verre teinté d'encre quand l'envoi est possible.
                    .sqGlassFill(sendable ? SQColor.label : SQColor.chip, tint: sendable ? SQColor.label : SQColor.chip,
                                 in: Circle())
                    .contentShape(Circle())
            }
            .disabled(!sendable)
            // ⌘↩ au clavier de l'iPad ; Retour seul garde le saut de ligne.
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityLabel(isSending ? "Envoi en cours" : "Envoyer le message")
            }
        }
        .padding(.horizontal, SQSpace.md)
        .padding(.vertical, SQSpace.sm)
        .onChangeCompat(of: text) { _, newValue in
            let wasSeeded = seededValue == newValue
            seededValue = nil
            // Un champ vidé se dit toujours : une correction tardive du clavier a pu refaire un brouillon du message envoyé.
            if !wasSeeded || newValue.isEmpty { onTyping(newValue) }
            refreshMentions()
        }
        .onChangeCompat(of: seedToken) { _, _ in
            seededValue = seedText
            text = seedText
            if seedText.isEmpty { settleClearedField() }
        }
        .onChangeCompat(of: focusToken) { _, _ in if canSend { fieldFocused = true } }
        .onChangeCompat(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            onPickPhotos(items, text)
            pickerItems = []
        }
        .sqCover(isPresented: $showsCamera) {
            CameraCapturePicker(isPresented: $showsCamera) { data in onCapturePhoto(data, text) }
                .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { onPickFile(url, text) }
        }
        // ↑ dans un champ vide : modifier le dernier message. Désactivé dès qu'il y a du texte,
        // pour que la flèche reste celle du curseur.
        .background {
            Button("") { onEditLast() }
                .keyboardShortcut(.upArrow, modifiers: [])
                .disabled(!text.isEmpty || isEditing || !canSend)
                .opacity(0)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// Toucher « Envoyer » fait appliquer la correction automatique d'iOS. Quand elle arrive pendant le vidage, SwiftUI croit
    /// le champ vide et y laisse le message entier : on relit le vrai champ une demi-seconde, sauf si l'on écrit déjà la suite.
    private func settleClearedField() {
        settling?.cancel()
        settling = Task {
            for _ in 0..<10 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled, text.isEmpty else { return }
                if let field = fieldLink.field, !field.text.isEmpty { field.text = "" }
            }
        }
    }

    private static var cameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    /// Suggestions au-dessus du champ, une pastille par membre.
    private var mentionStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: SQSpace.sm) {
                ForEach(mentionCandidates) { candidate in
                    Button { applyMention(candidate) } label: {
                        HStack(spacing: SQSpace.xs2) {
                            SQAvatar(url: candidate.avatarUrl, name: candidate.displayName, size: 26)
                                .accessibilityHidden(true)
                            Text(verbatim: candidate.displayName)
                                .font(SQType.subhead(.semibold))
                                .foregroundStyle(SQColor.label)
                            Text(verbatim: "@\(candidate.handle)")
                                .font(SQType.micro(.regular))
                                .foregroundStyle(SQColor.labelSecondary)
                        }
                        .padding(.horizontal, SQSpace.md)
                        .frame(minHeight: 44)
                        .sqGlassSurface(SQColor.chip, in: Capsule(), interactive: true)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Mentionner \(candidate.displayName), @\(candidate.handle)"))
                    .accessibilityIdentifier("composer.mention.\(candidate.handle)")
                }
            }
            .padding(.horizontal, SQSpace.md2)
            .padding(.top, SQSpace.sm)
        }
    }

    /// Relance les suggestions sur le « @… » en fin de texte, après 250 ms :
    /// taper « @cam » ne part pas en quatre requêtes.
    private func refreshMentions() {
        mentionTask?.cancel()
        guard let mentionSuggestions,
              let token = MentionAutocomplete.activeToken(in: text, cursor: text.endIndex),
              token.kind == .mention,
              token.query.count >= MentionAutocomplete.minimumQueryLength else {
            mentionCandidates = []
            return
        }
        mentionTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            let found = await mentionSuggestions(token.query)
            guard !Task.isCancelled else { return }
            mentionCandidates = found
        }
    }

    private func applyMention(_ candidate: MentionCandidate) {
        guard let token = MentionAutocomplete.activeToken(in: text, cursor: text.endIndex) else { return }
        Haptics.selection()
        mentionTask?.cancel()
        text = MentionAutocomplete.apply(candidate.handle, to: text, token: token).text
        mentionCandidates = []
    }
}

/// Retrouve le `UITextView` que `TextField(axis: .vertical)` affiche : SwiftUI ne le donne pas.
@MainActor
private final class ComposerFieldLink {
    weak var anchor: UIView?
    private weak var known: UITextView?

    var field: UITextView? {
        if let known, known.window != nil { return known }
        guard let anchor, anchor.window != nil else { return nil }
        let frame = anchor.convert(anchor.bounds, to: nil)
        var parent = anchor.superview
        known = nil
        while let view = parent, known == nil {
            known = Self.field(in: view, inside: frame)
            parent = view.superview
        }
        return known
    }

    /// Seulement le champ posé sur l'ancre : une bulle peut aussi contenir un `UITextView`.
    private static func field(in view: UIView, inside frame: CGRect) -> UITextView? {
        if let field = view as? UITextView {
            let own = field.convert(field.bounds, to: nil)
            return frame.contains(CGPoint(x: own.midX, y: own.midY)) ? field : nil
        }
        for child in view.subviews {
            if let found = field(in: child, inside: frame) { return found }
        }
        return nil
    }
}

/// Vue vide de la taille du champ, pour le retrouver dans la fenêtre.
private struct ComposerFieldAnchor: UIViewRepresentable {
    let link: ComposerFieldLink

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { link.anchor = view }
}

/// Appareil photo du système (`UIImagePickerController`) : une photo, rendue en JPEG, puis la feuille se ferme.
/// Partagé par la messagerie et les éditeurs du fil et des stories (E4).
struct CameraCapturePicker: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onCapture: (Data) -> Void

    /// Faux au simulateur et sur un appareil sans caméra : le bouton ne s'affiche pas.
    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: CameraCapturePicker

        init(parent: CameraCapturePicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.9) {
                parent.onCapture(data)
            }
            parent.isPresented = false
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.isPresented = false
        }
    }
}
