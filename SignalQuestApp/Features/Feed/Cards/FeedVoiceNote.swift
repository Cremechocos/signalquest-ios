import SwiftUI

// Notes vocales du fil (pièce jointe `audio`, publiée par Android et le Web) : iOS les écartait,
// le post n'en montrait que le texte. Le lecteur est celui de la messagerie (`VoiceNotePlayer`,
// une seule note à la fois, session audio rendue après) ; le fichier n'est téléchargé qu'au
// premier toucher, pour ne pas tirer 5 Mo par post qui défile.

/// La note vocale d'une publication, telle que le serveur la sert.
struct FeedVoiceNote: Equatable, Sendable {
    /// Identifiant de la pièce jointe : la clé du fichier dans le cache des notes.
    let key: String
    let url: URL
    /// Durée mesurée par l'appareil qui a enregistré (`metadata.durationMs`), si elle est servie.
    let durationMs: Int?
    /// WebM et Ogg (Opus, enregistrés par Chrome et Firefox) : AVFoundation ne les ouvre pas.
    let isPlayableOnIOS: Bool

    /// La première pièce jointe `audio` avec une adresse ; un chemin relatif se lit sur l'API.
    init?(item: UnifiedSocialFeedItem, apiBaseURL: URL = AppConfig.current.apiBaseURL) {
        guard let attachment = item.attachments.first(where: { $0.kind.lowercased() == "audio" && $0.url != nil }),
              let served = attachment.url else { return nil }
        let url: URL
        if served.scheme == nil {
            guard served.relativeString.hasPrefix("/"),
                  let absolute = URL(string: served.relativeString, relativeTo: apiBaseURL)?.absoluteURL else { return nil }
            url = absolute
        } else {
            url = served
        }
        key = attachment.id
        self.url = url
        if case .number(let value)? = attachment.metadata?["durationMs"], value.isFinite, value > 0 {
            durationMs = Int(value.rounded())
        } else {
            durationMs = nil
        }
        let contentType: String?
        if case .string(let type)? = attachment.metadata?["contentType"] { contentType = type.lowercased() } else { contentType = nil }
        let ext = url.pathExtension.lowercased()
        isPlayableOnIOS = !(["webm", "ogg", "oga", "opus"].contains(ext)
            || contentType?.hasPrefix("audio/webm") == true || contentType?.hasPrefix("audio/ogg") == true)
    }

    /// « 0:12 », ou nil sans durée servie.
    var durationText: String? {
        durationMs.map { VoiceNotePlayer.formatted(TimeInterval($0) / 1000) }
    }

    /// Barres de repos, stables pour une même note : la vraie forme d'onde arrive avec le fichier.
    var placeholderLevels: [Float] {
        let scalars = Array(key.unicodeScalars.map(\.value))
        return (0..<32).map { index in
            let seed = scalars.isEmpty ? UInt32(index) : scalars[index % scalars.count] &+ UInt32(index) &* 31
            return 0.22 + Float(seed % 60) / 100
        }
    }
}

/// Mémoire des notes du fil, hors des cartes : le fil recycle ses cartes en défilant, et une carte
/// recréée doit retrouver sa note (et son état réel) au lieu de se montrer au repos pendant que le
/// son joue encore.
@MainActor
enum FeedVoiceNoteSession {
    /// Délai avant de couper une note dont la carte a quitté l'écran : un va-et-vient de quelques
    /// points au bord de l'écran ne l'interrompt pas.
    static let stopDelay: Duration = .milliseconds(800)

    private static var files: [String: VoiceNoteFile] = [:]
    private static var pendingStops: [String: Task<Void, Never>] = [:]

    static func remember(_ file: VoiceNoteFile, for key: String) { files[key] = file }
    /// Le fichier n'est rendu que s'il existe encore (cache vidé, autre compte).
    static func file(for key: String) -> VoiceNoteFile? {
        guard let file = files[key] else { return nil }
        guard FileManager.default.fileExists(atPath: file.url.path) else {
            files[key] = nil
            return nil
        }
        return file
    }

    /// Le lecteur joue (ou garde en pause) la note de cette carte, pas une autre.
    static func owns(key: String, playingURL: URL?) -> Bool {
        guard let playingURL, let file = files[key] else { return false }
        return file.url == playingURL
    }

    /// La carte quitte l'écran : la note qui lui appartient s'arrête après le délai, sauf retour.
    static func scheduleStop(key: String, player: VoiceNotePlayer = .shared) {
        guard owns(key: key, playingURL: player.playingURL) else { return }
        pendingStops[key]?.cancel()
        pendingStops[key] = Task {
            try? await Task.sleep(for: stopDelay)
            guard !Task.isCancelled else { return }
            pendingStops[key] = nil
            if owns(key: key, playingURL: player.playingURL) { player.stop() }
        }
    }

    /// La carte est revenue à l'écran à temps.
    static func cancelStop(key: String) {
        pendingStops[key]?.cancel()
        pendingStops[key] = nil
    }
}

/// Le lecteur dans la carte : au repos, le bouton, des barres et la durée servie ; au premier
/// toucher, le fichier est téléchargé puis lu par le lecteur de la messagerie.
struct FeedVoiceNoteView: View {
    let note: FeedVoiceNote
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var prepared: VoiceNoteFile?
    @State private var isLoading = false
    @State private var failed = false
    @State private var isOnScreen = true

    init(note: FeedVoiceNote) {
        self.note = note
        _prepared = State(initialValue: FeedVoiceNoteSession.file(for: note.key))
    }

    var body: some View {
        Group {
            if let prepared {
                VoiceNoteBubble(url: prepared.url, levels: prepared.levels, duration: prepared.duration, mine: false)
            } else {
                idle
            }
        }
        .padding(SQSpace.sm2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        .sqAnimation(SQMotion.snappy, value: isLoading)
        .sqAnimation(SQMotion.standard, value: prepared != nil)
        .accessibilityIdentifier("feed.voiceNote")
        .onAppear {
            isOnScreen = true
            FeedVoiceNoteSession.cancelStop(key: note.key)
        }
        .onDisappear {
            isOnScreen = false
            FeedVoiceNoteSession.scheduleStop(key: note.key)
        }
    }

    private var idle: some View {
        Button {
            guard note.isPlayableOnIOS, !isLoading else { return }
            Haptics.selection()
            Task { await loadAndPlay() }
        } label: {
            // Très grand texte : le statut passe sous l'onde ; à côté, « Format non pris en charge »
            // tenait dans une colonne étroite et se coupait au milieu des mots (IOS-109).
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                HStack(spacing: SQSpace.md) {
                    ZStack {
                        Circle()
                            .fill(note.isPlayableOnIOS ? SQColor.brandRed : SQColor.labelTertiary)
                            .frame(width: 34, height: 34)
                        if isLoading {
                            SQSpinner()
                                .controlSize(.small)
                                .tint(SQColor.onAccent)
                        } else {
                            Image(systemName: failed ? "arrow.clockwise" : "play.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(SQColor.onAccent)
                        }
                    }
                    .frame(width: 44, height: 44)
                    // Au repos, aucune barre en accent : rien n'est encore lu.
                    VoiceWaveform(levels: note.placeholderLevels, tint: SQColor.labelTertiary, inactive: SQColor.labelTertiary)
                        .frame(height: 26)
                    if !dynamicTypeSize.isAccessibilitySize { status }
                }
                if dynamicTypeSize.isAccessibilitySize { status }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!note.isPlayableOnIOS)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Note vocale"))
        .accessibilityValue(Text(verbatim: accessibilityValue))
        .accessibilityHint(note.isPlayableOnIOS ? Text(failed ? "Toucher pour réessayer" : "Toucher pour écouter") : Text(verbatim: ""))
        .accessibilityAddTraits(.isButton)
    }

    private var status: some View {
        Text(verbatim: statusText)
            .font(SQType.caption)
            .monospacedDigit()
            .foregroundStyle(SQColor.labelSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var statusText: String {
        if !note.isPlayableOnIOS { return String(localized: "Format non pris en charge") }
        if failed { return String(localized: "Note vocale indisponible") }
        return note.durationText ?? String(localized: "Note vocale")
    }

    private var accessibilityValue: String {
        if !note.isPlayableOnIOS || failed { return statusText }
        return note.durationText ?? ""
    }

    private func loadAndPlay() async {
        isLoading = true
        failed = false
        defer { isLoading = false }
        do {
            let file = try await VoiceNoteCache.shared.file(for: note.url, key: note.key)
            prepared = file
            FeedVoiceNoteSession.remember(file, for: note.key)
            // La carte a quitté l'écran pendant le téléchargement : la note attend un nouveau toucher.
            guard isOnScreen else { return }
            // Déjà en lecture (carte recréée entre-temps) : un toucher de plus la mettrait en pause.
            if !VoiceNotePlayer.shared.isPlaying(file.url) { VoiceNotePlayer.shared.toggle(url: file.url) }
        } catch {
            if !error.isCancellation { failed = true }
        }
    }
}
