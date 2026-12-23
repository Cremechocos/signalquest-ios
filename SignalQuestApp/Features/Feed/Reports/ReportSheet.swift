import SwiftUI
import PhotosUI
import CoreTransferable
import AVKit
@preconcurrency import AVFoundation

/// Ce que propose la bannière après un signalement réussi : masquer ce qui vient d'être
/// signalé, par un masquage qui existe déjà (sourdine…). Sans proposition, rien de plus.
struct ReportHideOffer {
    let label: String
    let perform: @MainActor () -> Void
}

/// « Précisions » d'un signalement : le serveur refuse au-delà de 1 000 caractères, comptés
/// comme JavaScript, en unités UTF-16.
enum ReportDetails {
    nonisolated static let maxLength = 1_000
    /// À partir de là, le compteur s'affiche.
    nonisolated static let counterThreshold = 900

    nonisolated static func clamped(_ value: String) -> String { value.sqPrefix(utf16: maxLength) }
}

struct ReportSheet: View {
    private let reasons: [ReportReason]
    private let notice: String?
    /// Sans champ libre : le signalement d'un message chiffré v2 ne porte que
    /// son motif en clair (§11, D.10).
    private let allowsComment: Bool
    private let submit: @MainActor (ReportReason, String?) async throws -> Void
    /// Proposé dans la bannière de confirmation (voir `ReportHideOffer`).
    private let hideOffer: ReportHideOffer?
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var inAppNotifications: SQInAppNotificationCenter
    /// Aucun motif d'avance : « Spam » présélectionné partait sur un simple appui (F-38).
    @State private var reason: ReportReason?
    /// Libellés propres à certains motifs (post automatique : « mesure erronée »).
    private let labels: [ReportReason: String]
    @State private var note: String = ""
    @State private var isBusy = false
    @State private var error: String?

    init(target: ReportTarget, service: ReportsServicing, hideOffer: ReportHideOffer? = nil) {
        self.init(reasons: ReportReason.allCases, hideOffer: hideOffer) { reason, comment in
            try await service.report(target, reason: reason, comment: comment)
        }
    }

    /// Signalement d'une publication. Un post automatique (speedtest, session,
    /// validation…) se trompe plutôt qu'il n'offense : son motif le plus
    /// probable vient en tête, sous un libellé qui parle de mesure. Le serveur
    /// ne connaît que six motifs : c'est `misleading` qui part (F-38).
    init(post item: UnifiedSocialFeedItem, service: ReportsServicing, hideOffer: ReportHideOffer? = nil) {
        let target = ReportTarget.post(item.backendPostId)
        let isAutomatic = item.generated == true || item.kind.lowercased() != "post"
        let reasons: [ReportReason] = isAutomatic
            ? [.misleading] + ReportReason.allCases.filter { $0 != .misleading }
            : ReportReason.allCases
        self.init(
            reasons: reasons,
            labels: isAutomatic ? [.misleading: String(localized: "Mesure ou information erronée")] : [:],
            hideOffer: hideOffer
        ) { reason, comment in
            try await service.report(target, reason: reason, comment: comment)
        }
    }

    /// Signalement hors `/api/social/reports` (messages) : l'appelant fournit
    /// l'envoi, les motifs proposés et, au besoin, ce qu'il faut savoir avant.
    init(
        reasons: [ReportReason],
        notice: String? = nil,
        allowsComment: Bool = true,
        labels: [ReportReason: String] = [:],
        hideOffer: ReportHideOffer? = nil,
        submit: @escaping @MainActor (ReportReason, String?) async throws -> Void
    ) {
        self.hideOffer = hideOffer
        self.reasons = reasons
        self.notice = notice
        self.allowsComment = allowsComment
        self.labels = labels
        self.submit = submit
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                Text("Choisis ce qui ne va pas.")
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)

                if let notice {
                    Label(notice, systemImage: "lock")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("report.notice")
                }

                reasonsCard

                if allowsComment {
                    VStack(alignment: .leading, spacing: SQSpace.sm) {
                        Text("Précisions (optionnel)")
                            .sqKicker()
                            .padding(.leading, SQSpace.xs)
                        TextField("Décris ce qui te pose problème", text: $note, axis: .vertical)
                            .font(SQType.body)
                            .lineLimit(3...6)
                            .padding(SQSpace.md)
                            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                            .accessibilityIdentifier("report.comment")
                            .onChangeCompat(of: note) { _, value in
                                let clamped = ReportDetails.clamped(value)
                                if clamped != value { note = clamped }
                            }
                        if note.utf16.count >= ReportDetails.counterThreshold {
                            Text(verbatim: "\(note.utf16.count) / \(ReportDetails.maxLength)")
                                .font(SQType.caption)
                                .monospacedDigit()
                                .foregroundStyle(note.utf16.count >= ReportDetails.maxLength ? SQColor.dangerInk : SQColor.labelSecondary)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .accessibilityLabel(Text("\(note.utf16.count) caractères sur \(ReportDetails.maxLength)"))
                        }
                    }
                }

                if let error {
                    Text(error)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.dangerInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("report.error")
                }

                GradientButton("Envoyer le signalement", isBusy: isBusy) {
                    Task { await send() }
                }
                .disabled(isBusy || reason == nil)
                .accessibilityIdentifier("report.send")
            }
            .padding(SQSpace.lg)
        }
        .scrollDismissesKeyboard(.interactively)
        .sqSheetBar("Signaler", closeIdentifier: "report.cancel", closeLabel: "Annuler")
        .sqSheet(background: SQColor.bg)
    }

    /// Motifs en boutons radio sur une carte : un seul choix, visible d'un coup d'œil.
    private var reasonsCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(reasons.enumerated()), id: \.element.id) { index, value in
                if index > 0 { Divider().padding(.leading, SQSpace.md) }
                let isSelected = value == reason
                Button {
                    reason = value
                } label: {
                    HStack(spacing: SQSpace.md) {
                        Text(labels[value] ?? value.label)
                            .font(SQType.body(.semibold))
                            .foregroundStyle(SQColor.label)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                            .font(.system(size: 22))
                            .foregroundStyle(isSelected ? SQColor.accentInk : SQColor.labelTertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, SQSpace.md)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("report.reason.\(value.rawValue)")
            }
        }
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }

    private func send() async {
        guard let reason else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let comment = note.trimmingCharacters(in: .whitespacesAndNewlines)
            try await submit(reason, allowsComment && !comment.isEmpty ? note : nil)
            Haptics.success()
            dismiss()
            // La feuille se ferme : sans ce message, rien ne dit que le signalement est parti.
            inAppNotifications.show(SQInAppNotificationItem(
                body: String(localized: "Signalement envoyé. Merci, nous allons l'examiner."),
                variant: .success,
                // Le temps de lire la proposition de masquer.
                duration: hideOffer == nil ? .seconds(3) : .seconds(8),
                actionLabel: hideOffer?.label,
                action: hideOffer?.perform
            ))
        } catch {
            self.error = error.userFacingMessage
            Haptics.error()
        }
    }
}

// MARK: - Bugs et idées

/// Pastille d'un signalement : bug en rouge doux, idée en ambre, terminé en vert.
struct BugReportPastille: View {
    let report: BugReport

    var body: some View {
        let style = Self.style(for: report)
        Image(systemName: style.icon)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(style.tint)
            .frame(width: 38, height: 38)
            .background(style.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)
    }

    private static func style(for report: BugReport) -> (icon: String, tint: Color, fill: Color) {
        let icon = report.isIdea ? "lightbulb" : "ladybug"
        switch report.status {
        case .resolved: return (icon, SQColor.success, SQColor.successSoft)
        case .closed, .wontFix: return (icon, SQColor.ink2, SQColor.chip)
        case .open, .inProgress:
            return report.isIdea ? (icon, SQColor.warning, SQColor.warningSoft) : (icon, SQColor.dangerInk, SQColor.dangerSoft)
        }
    }
}

/// Capsule de statut d'un signalement ; la gêne utilise la même capsule, neutre.
struct BugStatusPill: View {
    let text: String
    var systemImage: String? = nil
    var tint: Color = SQColor.label
    var fill: Color = SQColor.chip

    init(status: BugStatus) {
        text = status.label
        switch status {
        case .open: break
        case .inProgress: tint = SQColor.warning; fill = SQColor.warningSoft
        case .resolved: tint = SQColor.success; fill = SQColor.successSoft; systemImage = "checkmark"
        case .closed, .wontFix: systemImage = "lock"
        }
    }

    init(text: String) { self.text = text }

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .bold))
                    .accessibilityHidden(true)
            }
            Text(verbatim: text)
                .font(SQFont.body(12, .semibold, relativeTo: .caption))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, SQSpace.sm2)
        .padding(.vertical, 5)
        .frame(minHeight: 26)
        .background(fill, in: Capsule(style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

extension PendingReportImage {
    /// Réduit et ré-encode en JPEG hors du fil principal (métadonnées retirées),
    /// puis fabrique la data-URL attendue par `/api/bugs`.
    static func prepare(_ item: PhotosPickerItem) async -> PendingReportImage? {
        guard let raw = try? await item.loadTransferable(type: Data.self) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard let jpeg = PhotoUploadPreparation.downscaledJPEG(from: raw, maxSide: 1400, quality: 0.8),
                  let image = UIImage(data: jpeg) else { return nil }
            return PendingReportImage(image: image, dataURL: "data:image/jpeg;base64,\(jpeg.base64EncodedString())")
        }.value
    }
}

/// Le fichier fourni par Photos n'existe que pendant le transfert. Sa copie
/// temporaire et toutes les sorties de compression sont supprimées à la fin.
private struct BugPickedVideo: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(UUID().uuidString).\(received.file.pathExtension)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return BugPickedVideo(url: copy)
        }
    }

    static func prepare(_ item: PhotosPickerItem) async throws -> BugReportVideo {
        guard let file = try await item.loadTransferable(type: Self.self) else {
            throw BugAttachmentError.invalidVideo
        }
        defer { try? FileManager.default.removeItem(at: file.url) }
        return try await compress(file.url)
    }

    static func compress(_ url: URL) async throws -> BugReportVideo {
        // Contrôler le conteneur fourni, même si sa déclaration MIME est générique.
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 12), header.count == 12,
              header[4..<8] == Data("ftyp".utf8),
              ["qt  ", "isom", "mp41", "mp42", "M4V ", "avc1", "iso2", "iso4", "iso5", "iso6"]
                .contains(String(decoding: header[8..<12], as: UTF8.self))
        else { throw BugAttachmentError.invalidVideo }
        let source = AVURLAsset(url: url)
        try BugReportVideo.validateDuration(try await source.load(.duration).seconds)
        let tracks = try await source.loadTracks(withMediaType: .video)
        guard !tracks.isEmpty else {
            throw BugAttachmentError.invalidVideo
        }

        // Pas de fileLengthLimit qui risquerait de couper la fin de la vidéo.
        for preset in [AVAssetExportPreset1280x720, AVAssetExportPresetMediumQuality] {
            try Task.checkCancellation()
            guard let exporter = AVAssetExportSession(asset: source, presetName: preset),
                  exporter.supportedFileTypes.contains(.mp4) else { continue }
            let target = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: target) }
            exporter.metadata = []
            exporter.shouldOptimizeForNetworkUse = true
            if #available(iOS 18.0, *) {
                try await exporter.export(to: target, as: .mp4)
            } else {
                exporter.outputURL = target
                exporter.outputFileType = .mp4
                await exporter.export()
                guard exporter.status == .completed else { throw BugAttachmentError.invalidVideo }
            }
            guard let size = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                throw BugAttachmentError.invalidVideo
            }
            if size > BugReportVideo.maxBytes, preset == AVAssetExportPreset1280x720 { continue }
            try BugReportVideo.validateSize(size)
            let output = AVURLAsset(url: target)
            try BugReportVideo.validateDuration(try await output.load(.duration).seconds)
            let data = try Data(contentsOf: target)
            try BugReportVideo.validateSize(data.count)
            return BugReportVideo(data: data)
        }
        throw BugAttachmentError.invalidVideo
    }
}

/// Le formulaire et les réponses partagent le même cycle d'import. Un élément
/// illisible reste en attente d'une nouvelle tentative ou d'un retrait explicite.
@MainActor
final class BugAttachmentDraft: ObservableObject {
    @Published var photos: [PhotosPickerItem] = []
    @Published var movie: PhotosPickerItem?
    @Published var images: [PendingReportImage] = []
    @Published var video: BugReportVideo?
    @Published private(set) var preparing = false
    @Published private(set) var failure: String?
    private var failedPhotos: [PhotosPickerItem] = []
    private var failedMovie: PhotosPickerItem?

    var ready: Bool { photos.isEmpty && movie == nil && !preparing && failure == nil }
    var hasItems: Bool { !ready || !images.isEmpty || video != nil }

    func processSelection() {
        guard !preparing, !photos.isEmpty || movie != nil else { return }
        let pendingPhotos = photos
        let pendingMovie = movie
        preparing = true
        photos = []
        movie = nil
        Task {
            defer { preparing = false }
            for item in pendingPhotos {
                guard let image = await PendingReportImage.prepare(item) else {
                    failedPhotos.append(item)
                    failure = String(localized: "Image illisible.")
                    continue
                }
                images.append(image)
            }
            if let pendingMovie {
                do {
                    video = try await BugPickedVideo.prepare(pendingMovie)
                } catch {
                    failedMovie = pendingMovie
                    failure = (error as? BugAttachmentError ?? .invalidVideo).errorDescription
                }
            }
        }
    }

    func retry() {
        photos = failedPhotos
        movie = failedMovie
        discardFailures()
        processSelection()
    }

    /// Reprise d'un signalement refusé : ses captures (data-URL) et sa vidéo reviennent dans le formulaire.
    func restore(dataURLs: [String], video: BugReportVideo?) {
        for raw in dataURLs {
            guard let comma = raw.firstIndex(of: ","),
                  let data = Data(base64Encoded: String(raw[raw.index(after: comma)...])),
                  let image = UIImage(data: data) else { continue }
            images.append(PendingReportImage(image: image, dataURL: raw))
        }
        self.video = video
    }

    func discardFailures() {
        failedPhotos = []
        failedMovie = nil
        failure = nil
    }
}

private struct BugAttachmentPickers: View {
    @ObservedObject var draft: BugAttachmentDraft
    let reply: Bool
    @State private var choosingPhotos = false
    @State private var choosingMovie = false
    private var limit: Int { reply ? BugReportDetailViewModel.maxImages : BugReportSubmission.maxImages }

    var body: some View {
        HStack(spacing: SQSpace.sm) {
            if draft.images.count < limit {
                Button {
                    dismissKeyboard()
                    choosingPhotos = true
                } label: { icon("photo.badge.plus") }
                .photosPicker(isPresented: $choosingPhotos, selection: $draft.photos,
                              maxSelectionCount: limit - draft.images.count, matching: .images)
                .accessibilityLabel("Ajouter des captures")
                .accessibilityIdentifier(reply ? "bugs.detail.reply.addImages" : "bugs.composer.addImages")
            }
            if draft.video == nil {
                Button {
                    dismissKeyboard()
                    choosingMovie = true
                } label: { icon("video.badge.plus") }
                .photosPicker(isPresented: $choosingMovie, selection: $draft.movie,
                              matching: .videos, preferredItemEncoding: .current)
                .accessibilityLabel("Ajouter une vidéo")
                .accessibilityHint("Une vidéo privée de 60 s et 25 Mo maximum après compression.")
                .accessibilityIdentifier(reply ? "bugs.detail.reply.addVideo" : "bugs.composer.addVideo")
            }
        }
        .disabled(!draft.ready)
        .onChangeCompat(of: draft.photos) { _, _ in draft.processSelection() }
        .onChangeCompat(of: draft.movie) { _, _ in draft.processSelection() }
    }

    // Photos restaure le clavier qui était actif à l'ouverture. Garder visibles
    // l'état de la préparation et les actions de reprise au retour du sélecteur.
    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: reply ? 17 : 22, weight: .semibold))
            .foregroundStyle(SQColor.label)
            .frame(width: reply ? 44 : 64, height: reply ? 44 : 64)
            .sqSurface(SQColor.chip, in: RoundedRectangle(cornerRadius: reply ? SQRadius.pill : SQRadius.md))
    }
}

private struct BugAttachmentStatus: View {
    @ObservedObject var draft: BugAttachmentDraft

    var body: some View {
        if !draft.images.isEmpty || draft.video != nil {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: SQSpace.sm) {
                    ForEach(draft.images) { pending in
                        Image(uiImage: pending.image).resizable().scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: SQRadius.md))
                            .overlay(alignment: .topTrailing) {
                                Button { draft.images.removeAll { $0.id == pending.id } } label: { removeIcon }
                                    .accessibilityLabel("Retirer la capture")
                            }
                    }
                    if draft.video != nil {
                        Button { draft.video = nil } label: {
                            HStack(spacing: SQSpace.sm) {
                                Label("Vidéo privée", systemImage: "video.fill").padding(.leading, SQSpace.md)
                                removeIcon
                            }
                            .frame(minHeight: 44)
                            .sqSurface(SQColor.chip, in: Capsule())
                        }
                        .accessibilityLabel("Retirer la vidéo")
                        .accessibilityIdentifier("bugs.attachments.removeVideo")
                    }
                }
            }
        }
        if draft.preparing {
            ProgressView("Préparation des pièces jointes…").font(SQType.caption)
        } else if let failure = draft.failure {
            Text(failure).font(SQType.caption).foregroundStyle(SQColor.dangerInk)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("bugs.attachments.error")
            HStack(spacing: SQSpace.md) {
                Button("Réessayer") { draft.retry() }.frame(minHeight: 44)
                Button("Retirer les éléments en erreur") { draft.discardFailures() }.frame(minHeight: 44)
            }
            .font(SQType.callout)
            .foregroundStyle(SQColor.accentInk)
        }
    }

    private var removeIcon: some View {
        Image(systemName: "xmark.circle.fill")
            .font(.system(size: 20)).foregroundStyle(SQColor.onGlass, SQColor.glass)
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

/// Lecture explicite uniquement, sans placer le lien temporaire dans le cache d'images.
private struct BugVideoButton: View {
    let raw: String
    let bugID: String
    var commentID: String?
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: {
            Label("Lire la vidéo", systemImage: "play.circle.fill")
                .font(SQType.callout)
                .foregroundStyle(SQColor.accentInk)
                .padding(.horizontal, SQSpace.md)
                .frame(minHeight: 44)
                .sqSurface(SQColor.chip, in: Capsule())
        }
        .accessibilityIdentifier("bugs.attachments.playVideo")
        .sqPresent(isPresented: $presented) {
            BugVideoPlayer(raw: raw, bugID: bugID, commentID: commentID)
        }
    }
}

private struct BugVideoPlayer: View {
    let raw: String
    let bugID: String
    let commentID: String?
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        Group {
            if failed {
                Text("Vidéo indisponible. Actualise le signalement puis réessaie.").padding()
            } else if let player, let item = player.currentItem {
                VideoPlayer(player: player)
                    .onReceive(item.publisher(for: \.status)) { status in
                        if status == .failed { failed = true }
                    }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sqSheetBar("Vidéo privée", closeIdentifier: "bugs.attachments.closeVideo")
        .task {
            let url: URL?
            if AppEnvironment.usesDemoData, let local = URL(string: raw), local.isFileURL,
               local.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL,
               local.lastPathComponent.hasPrefix("sq-demo-bug-") {
                url = local
            } else {
                url = BugCaptureImageScope.current == nil ? nil : BugReportVideo.signedURL(raw, bugID: bugID, commentID: commentID)
            }
            guard let url else { failed = true; return }
            let newPlayer = AVPlayer(url: url)
            player = newPlayer
            newPlayer.play()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }
}

/// Cache des captures d'un signalement : celui du compte, jamais le cache public
/// partagé. Les captures sont privées (auteur et admins) et servies en URL signées
/// d'une heure (cadrage bug-photos r0 de Backend, choix d'Alexandre du 21/11) ; le
/// cache du compte les range sans les paramètres de signature et part à la déconnexion.
/// `nil` sans session locale : aucune capture distante n'est chargée.
enum BugCaptureImageScope {
    static var current: ImageCacheScope? {
        LocalAccountScope.sessionSnapshot().map { .privateAccount($0) }
    }
}

/// « Bugs et idées » : mes signalements et les réponses de l'équipe, les mêmes
/// que sur le site (`/api/bugs?myBugs=true`).
struct BugReportsListView: View {
    enum Filter: Hashable { case all, open, inProgress, finished }

    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var session: AuthSessionViewModel
    @EnvironmentObject private var router: AppRouter
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var reports: [BugReport] = []
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var filter: Filter = .all
    @State private var composer: ComposerRequest?
    @State private var showSignup = false
    /// Ouvert par « Voir mon signalement », une fois le formulaire refermé.
    @State private var pendingOpen: BugReport?
    @State private var opened: BugReport?
    /// Écrits hors connexion, pas encore partis.
    @State private var pendingCount = 0
    /// Refusés par le serveur : gardés sur l'appareil, à reprendre ou à supprimer.
    @State private var returned: [BugReportOutboxStore.Record] = []
    @State private var discarding: BugReportOutboxStore.Record?

    /// Formulaire à ouvrir : neuf, ou rempli par un signalement refusé.
    private struct ComposerRequest: Identifiable {
        let id = UUID()
        var resume: BugReportOutboxStore.Record?
    }

    private var isSignedOut: Bool {
        if case .loggedOut = session.state { return true }
        return false
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                SQPageTitle(title: "Bugs et idées",
                            subtitle: Text("Tes signalements et les réponses de l'équipe, sur l'app comme sur le site."))
                if isSignedOut {
                    guestCard
                } else {
                    GradientButton("Nouveau signalement", systemImage: "plus") { composer = ComposerRequest() }
                        .accessibilityIdentifier("bugs.new")
                    if pendingCount > 0 { pendingCard }
                    ForEach(returned, id: \.submissionID) { returnedCard($0) }
                    content
                }
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.vertical, SQSpace.sm)
        }
        .sqReadableWidth()
        .signalQuestBackground()
        .navigationTitle("Bugs et idées")
        .sqPageBar(title: "Bugs et idées", backIdentifier: "bugs.back")
        .task { if !isSignedOut { await load() } }
        // Le chargement part dans sa propre tâche : SwiftUI annule celle du geste, et la
        // réponse reçue était jetée sans bruit (IOS-090, comme le fil).
        .refreshable { await Task { await load() }.value }
        .sqPresent(item: $composer, onDismiss: {
            opened = pendingOpen
            pendingOpen = nil
            Task { await refreshQueue() }
        }) { request in
            BugReportComposerSheet(resume: request.resume, onSent: { report in
                reports.removeAll { $0.id == report.id }
                reports.insert(report, at: 0)
            }, onOpen: { pendingOpen = $0 })
        }
        .sqPresent(isPresented: $showSignup) {
            NavigationStack { SignupView() }
        }
        .sqConfirmation(
            "Supprimer ce signalement ?",
            isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } })
        ) {
            SQAction("Supprimer", role: .destructive) {
                guard let record = discarding else { return }
                discarding = nil
                Task {
                    await services.bugReports.discardReturned(record.submissionID)
                    await refreshQueue()
                }
            }
        } message: {
            Text("Son texte et ses pièces jointes seront effacés de cet appareil.")
        }
        .navigationDestination(isPresented: Binding(get: { opened != nil }, set: { if !$0 { opened = nil } })) {
            if let opened {
                BugReportDetailView(service: services.bugReports, report: opened, onDeleted: { id in
                    reports.removeAll { $0.id == id }
                })
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && reports.isEmpty {
            SQSpinner().tint(SQColor.brandRed).frame(maxWidth: .infinity).padding(.top, SQSpace.xl)
        } else if let loadError, reports.isEmpty {
            ErrorStateView(title: "Signalements indisponibles", message: loadError) { Task { await load() } }
        } else if reports.isEmpty {
            EmptyStateView(title: "Aucun signalement pour l'instant",
                           message: "Un bug, un écran qui gêne, une idée ? Chaque signalement est lu par l'équipe, et tu suis sa réponse ici.",
                           systemImage: "bubble.left.and.bubble.right")
                .frame(maxWidth: .infinity)
                .padding(.top, SQSpace.lg)
                .accessibilityIdentifier("bugs.empty")
        } else {
            // Un rafraîchissement raté garde la liste affichée : on le dit au lieu de l'avaler.
            if let loadError { SQInlineError(message: loadError) }
            filterChips
            let visible = reports.filter(matches)
            if visible.isEmpty {
                Text("Aucun signalement dans ce filtre.")
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, SQSpace.lg)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, report in
                        if index > 0 { Divider() }
                        NavigationLink {
                            BugReportDetailView(service: services.bugReports, report: report, onDeleted: { id in
                                reports.removeAll { $0.id == id }
                            })
                        } label: {
                            row(report)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("bugs.row.\(report.id)")
                    }
                }
                .padding(.horizontal, SQSpace.lg)
                .sqCardBackground()
            }
        }
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: SQSpace.sm) {
                chip(.all, String(localized: "Tous · \(reports.count)"))
                chip(.open, String(localized: "Ouverts · \(count(.open))"))
                chip(.inProgress, String(localized: "En cours · \(count(.inProgress))"))
                chip(.finished, String(localized: "Terminés · \(count(.finished))"))
            }
        }
    }

    private func chip(_ value: Filter, _ label: String) -> some View {
        SQChip(label: label, isSelected: filter == value, selectedFill: SQColor.label, selectedInk: SQColor.onInk) {
            filter = value
        }
        .accessibilityIdentifier("bugs.filter.\(String(describing: value))")
    }

    private func count(_ value: Filter) -> Int {
        reports.filter { report in Self.matches(report, value) }.count
    }

    private func matches(_ report: BugReport) -> Bool { Self.matches(report, filter) }

    private static func matches(_ report: BugReport, _ filter: Filter) -> Bool {
        switch filter {
        case .all: return true
        case .open: return report.status == .open
        case .inProgress: return report.status == .inProgress
        case .finished: return report.status.isFinished
        }
    }

    private func row(_ report: BugReport) -> some View {
        HStack(alignment: .top, spacing: SQSpace.md) {
            BugReportPastille(report: report)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: report.title)
                    .font(SQFont.body(15, .semibold, relativeTo: .body))
                    .foregroundStyle(SQColor.label)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Text(verbatim: Self.subtitle(report))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                if report.adminResponse?.isEmpty == false, !report.status.isFinished {
                    Label("Réponse de l'équipe", systemImage: "bubble.left.fill")
                        .font(SQFont.body(12, .semibold, relativeTo: .caption))
                        .foregroundStyle(SQColor.ink2)
                }
                if dynamicTypeSize.isAccessibilitySize {
                    BugStatusPill(status: report.status)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !dynamicTypeSize.isAccessibilitySize {
                BugStatusPill(status: report.status)
            }
        }
        .padding(.vertical, SQSpace.md)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// « Affichage · résolu le 2 oct. », « Idée · envoyée le 9 oct. »…
    static func subtitle(_ report: BugReport) -> String {
        let day: (Date) -> String = { $0.formatted(.dateTime.day().month(.abbreviated)) }
        let detail: String?
        switch report.status {
        case .resolved:
            detail = (report.resolvedAt ?? report.updatedAt).map { String(localized: "résolu le \(day($0))") }
        case .closed, .wontFix:
            detail = report.updatedAt.map { String(localized: "clos le \(day($0))") }
        case .inProgress:
            detail = (report.updatedAt ?? report.createdAt).map {
                String(localized: "mis à jour \($0.formatted(.relative(presentation: .named)))")
            }
        case .open:
            detail = report.createdAt.map {
                report.isIdea ? String(localized: "envoyée le \(day($0))") : String(localized: "envoyé le \(day($0))")
            }
        }
        return [report.category.label, detail].compactMap { $0 }.joined(separator: " · ")
    }

    private var guestCard: some View {
        VStack(spacing: SQSpace.md) {
            SQIconPastille(systemImage: "person", size: 46, tint: SQColor.chipInk, fill: SQColor.chip,
                           font: SQFont.body(22, .medium, relativeTo: .title3))
            Text("Connecte-toi pour envoyer un signalement")
                .font(SQType.stateTitle)
                .foregroundStyle(SQColor.label)
                .multilineTextAlignment(.center)
            Text("Ton compte permet à l'équipe de te répondre et de te prévenir quand c'est corrigé.")
                .font(SQType.callout)
                .foregroundStyle(SQColor.labelSecondary)
                .multilineTextAlignment(.center)
            GradientButton("Se connecter") { router.openAccountSpace() }
                .accessibilityIdentifier("bugs.guest.login")
            GradientButton("Créer un compte", style: .secondary) { showSignup = true }
                .accessibilityIdentifier("bugs.guest.signup")
        }
        .frame(maxWidth: .infinity)
        .padding(SQSpace.lg)
        .sqCardBackground()
    }

    private var pendingCard: some View {
        HStack(spacing: SQSpace.md) {
            SQIconPastille(systemImage: "tray.and.arrow.up", size: 40, tint: SQColor.warning, fill: SQColor.warningSoft)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(pendingCount) signalement en attente du réseau")
                    .font(SQType.rowTitle)
                    .foregroundStyle(SQColor.label)
                Text("Gardé sur l'iPhone : l'envoi se fait tout seul au retour de la connexion.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(SQSpace.md)
        .sqCardBackground()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("bugs.pending")
    }

    private func returnedCard(_ record: BugReportOutboxStore.Record) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            HStack(alignment: .top, spacing: SQSpace.md) {
                SQIconPastille(systemImage: "exclamationmark.triangle", size: 40, tint: SQColor.dangerInk, fill: SQColor.dangerSoft)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Signalement non envoyé")
                        .font(SQType.rowTitle)
                        .foregroundStyle(SQColor.label)
                    Text(verbatim: record.submission.title)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.label)
                        .lineLimit(2)
                    if let reason = record.refusal {
                        Text(verbatim: reason)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: SQSpace.sm) {
                GradientButton("Reprendre", style: .secondary) { composer = ComposerRequest(resume: record) }
                .accessibilityIdentifier("bugs.returned.resume")
                GradientButton("Supprimer", style: .destructive) { discarding = record }
                    .accessibilityIdentifier("bugs.returned.delete")
            }
        }
        .padding(SQSpace.md)
        .sqCardBackground()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bugs.returned")
    }

    private func refreshQueue() async {
        pendingCount = await services.bugReports.pendingCount()
        returned = await services.bugReports.returnedReports()
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        // Ce qui attendait part d'abord : la liste le montre aussitôt.
        if services.networkPath.isOnline { await services.bugReports.retryPending() }
        await refreshQueue()
        do {
            reports = try await services.bugReports.myReports()
                .sorted { ($0.updatedAt ?? $0.createdAt ?? .distantPast) > ($1.updatedAt ?? $1.createdAt ?? .distantPast) }
            loadError = nil
        } catch {
            if error.isCancellation { return }
            loadError = error.userFacingMessage
        }
    }
}

// MARK: Formulaire

/// Nouveau signalement : un bug (type, titre, ce qui s'est passé, captures,
/// détails facultatifs) ou une idée. L'appareil, le système, la version et la
/// connexion partent d'office et sont montrés ; le dernier speedtest et la
/// position approximative seulement si l'auteur les coche.
struct BugReportComposerSheet: View {
    enum Kind: Hashable { case bug, idea }

    let onSent: (BugReport) -> Void
    let onOpen: (BugReport) -> Void
    /// Signalement refusé repris : le formulaire s'ouvre rempli, l'ancien quitte la file une fois renvoyé.
    private let resume: BugReportOutboxStore.Record?

    @EnvironmentObject private var services: AppServices
    @Environment(\.dismiss) private var dismiss
    @State private var kind: Kind
    @State private var category: BugCategory?
    @State private var title: String
    @State private var details: String
    @State private var showsMore: Bool
    @State private var steps: String
    @State private var expected: String
    @State private var severity: BugSeverity
    @StateObject private var attachments = BugAttachmentDraft()
    @State private var includeSpeedtest = false
    @State private var includeLocation = false
    @State private var lastSpeedtest: SpeedtestRunResult?
    @State private var device: BugReportDevice?
    @State private var isSending = false
    @State private var error: String?
    @State private var sent: BugReport?
    /// Écrit hors connexion : gardé sur l'iPhone, il part au retour du réseau.
    @State private var queued = false
    /// Créée une fois par formulaire : un renvoi reste un seul signalement.
    @State private var submissionID = UUID()
    @State private var restoredAttachments = false
    /// « Abandonner ce signalement ? » : demandé par la croix quand il y a du texte ou une capture.
    @State private var confirmDiscard = false

    init(resume: BugReportOutboxStore.Record? = nil,
         onSent: @escaping (BugReport) -> Void, onOpen: @escaping (BugReport) -> Void) {
        self.resume = resume
        self.onSent = onSent
        self.onOpen = onOpen
        let draft = resume?.submission
        let isIdea = draft?.category == BugCategory.feature.rawValue
        _kind = State(initialValue: isIdea ? .idea : .bug)
        _category = State(initialValue: isIdea ? nil : draft.flatMap { BugCategory(rawValue: $0.category) })
        _title = State(initialValue: draft?.title ?? "")
        _details = State(initialValue: draft?.description ?? "")
        _steps = State(initialValue: draft?.steps ?? "")
        _expected = State(initialValue: draft?.expectedResult ?? "")
        _showsMore = State(initialValue: !(draft?.steps ?? "").isEmpty || !(draft?.expectedResult ?? "").isEmpty)
        _severity = State(initialValue: draft.flatMap { BugSeverity(rawValue: $0.severity) } ?? .medium)
    }

    private var canSend: Bool {
        !isSending && device != nil && attachments.ready
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasDraft: Bool {
        !title.isEmpty || !details.isEmpty || attachments.hasItems || !steps.isEmpty || !expected.isEmpty
    }

    var body: some View {
        Group {
            if let sent {
                success(sent)
            } else if queued {
                queuedConfirmation
            } else {
                form
            }
        }
        .sqSheet(background: SQColor.bg)
        .interactiveDismissDisabled(sent == nil && !queued && hasDraft)
        // Alerte plutôt que feuille d'actions, comme l'éditeur de photo : « Continuer » reste visible.
        .alert("Abandonner ce signalement ?", isPresented: $confirmDiscard) {
            Button("Abandonner", role: .destructive) { dismiss() }
            Button("photoEditor.keepEditing", role: .cancel) {}
        }
        .task {
            if let resume, !restoredAttachments {
                restoredAttachments = true
                attachments.restore(dataURLs: resume.submission.images ?? [], video: resume.submission.video)
            }
            device = .current(network: services.networkPath.status.displayName)
            lastSpeedtest = await services.speedtest.history().first
        }
    }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                MapSegmented(selection: $kind, options: [(.bug, "Un bug"), (.idea, "Une idée")],
                             identifier: "bugs.composer.kind")

                if kind == .bug {
                    VStack(alignment: .leading, spacing: SQSpace.sm) {
                        fieldTitle("Ce qui ne va pas")
                        FlowLayout(spacing: SQSpace.sm) {
                            ForEach(BugCategory.bugKinds) { value in
                                SQChip(label: value.label, isSelected: category == value,
                                       selectedFill: SQColor.label, selectedInk: SQColor.onInk) {
                                    category = category == value ? nil : value
                                }
                                // Taille idéale imposée : sans elle, « Autre » se coupait en deux lignes.
                                .fixedSize()
                                .accessibilityIdentifier("bugs.composer.category.\(value.rawValue)")
                            }
                        }
                    }
                }

                field(kind == .bug ? "Titre" : "Ton idée en une phrase",
                      placeholder: kind == .bug ? "Ex. La carte reste blanche après la veille"
                                                : "Ex. Comparer deux speedtests côte à côte",
                      text: $title, limit: BugReportSubmission.titleLimit, lines: 1...3, identifier: "bugs.composer.title")
                field(kind == .bug ? "Que s'est-il passé ?" : "En quoi ce serait utile ?",
                      placeholder: kind == .bug ? "Décris ce que tu faisais et ce que tu as vu…"
                                                : "Explique ce que ça changerait pour toi…",
                      text: $details, limit: BugReportSubmission.descriptionLimit, lines: 4...10,
                      identifier: "bugs.composer.details")

                captures

                if kind == .idea {
                    Label("Les idées sont lues par l'équipe ; tu es prévenu si elle est retenue.", systemImage: "lightbulb")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    moreDetails
                }

                attachedContext

                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.dangerInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("bugs.composer.error")
                }
            }
            .padding(SQSpace.lg)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            GradientButton(kind == .idea ? String(localized: "Envoyer l'idée") : String(localized: "Envoyer"),
                           systemImage: "paperplane.fill", isBusy: isSending) {
                Task { await send() }
            }
            .disabled(!canSend)
            .accessibilityIdentifier("bugs.composer.send")
            .padding(.horizontal, SQSpace.lg)
            .padding(.vertical, SQSpace.sm)
            .background { SQPageSurface() }
        }
        .disabled(isSending)
        .sqSheetBar("Nouveau signalement", closeIdentifier: "bugs.composer.close",
                    onClose: { if hasDraft { confirmDiscard = true } else { dismiss() } }, closeDisabled: isSending)
    }

    private func fieldTitle(_ title: LocalizedStringKey, note: String? = nil) -> some View {
        HStack(spacing: 0) {
            Text(title)
                .font(SQFont.body(13, .bold, relativeTo: .subheadline))
                .foregroundStyle(SQColor.label)
            if let note {
                Text(verbatim: " · \(note)")
                    .font(SQFont.body(13, .medium, relativeTo: .subheadline))
                    .foregroundStyle(SQColor.labelSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func field(_ title: LocalizedStringKey, placeholder: LocalizedStringKey, text: Binding<String>, limit: Int,
                       lines: ClosedRange<Int>, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            fieldTitle(title)
            TextField(placeholder, text: text, axis: .vertical)
                .font(SQType.body)
                .foregroundStyle(SQColor.label)
                .lineLimit(lines)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(minHeight: 48, alignment: .topLeading)
                .sqFieldSurface(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityIdentifier(identifier)
                .onChangeCompat(of: text.wrappedValue) { _, value in
                    if value.count > limit { text.wrappedValue = String(value.prefix(limit)) }
                }
            Text(verbatim: "\(text.wrappedValue.count) / \(limit)")
                .font(SQFont.body(11, .regular, relativeTo: .caption2))
                .monospacedDigit()
                .foregroundStyle(SQColor.labelSecondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private var captures: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            fieldTitle("Captures", note: "\(attachments.images.count) / \(BugReportSubmission.maxImages)")
            BugAttachmentPickers(draft: attachments, reply: false)
            Text("Une vidéo privée de 60 s et 25 Mo maximum après compression.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
            BugAttachmentStatus(draft: attachments)
        }
        .disabled(isSending)
    }

    private var moreDetails: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            Button {
                withAnimation(SQMotion.resolve(SQMotion.snappy, UIAccessibility.isReduceMotionEnabled)) { showsMore.toggle() }
            } label: {
                HStack(spacing: SQSpace.sm) {
                    Text("Plus de détails")
                        .font(SQFont.body(15, .semibold, relativeTo: .body))
                        .foregroundStyle(SQColor.label)
                    Text("facultatif")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(SQColor.labelSecondary)
                        .rotationEffect(.degrees(showsMore ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsMore ? Text("Ouvert") : Text("Fermé"))
            .accessibilityIdentifier("bugs.composer.more")

            if showsMore {
                field("Étapes pour reproduire", placeholder: "1. Ouvrir la carte · 2. …", text: $steps,
                      limit: BugReportSubmission.stepsLimit, lines: 2...6, identifier: "bugs.composer.steps")
                field("Ce que tu attendais", placeholder: "Ex. La carte s'affiche", text: $expected,
                      limit: BugReportSubmission.expectedLimit, lines: 1...4, identifier: "bugs.composer.expected")
                VStack(alignment: .leading, spacing: 6) {
                    fieldTitle("Gêne")
                    MapSegmented(selection: $severity, options: BugSeverity.allCases.map { ($0, $0.label) },
                                 identifier: "bugs.composer.severity")
                }
            }
        }
    }

    private var attachedContext: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text("Joint au signalement").sqKicker()
            VStack(alignment: .leading, spacing: SQSpace.sm2) {
                if let device {
                    SQFactRow(label: "Appareil", value: device.model)
                    SQFactRow(label: "Système", value: device.osVersion)
                    SQFactRow(label: "Application", value: device.appVersion)
                    SQFactRow(label: String(localized: "bug.context.connection", defaultValue: "Connexion"), value: device.network)
                }
                Divider()
                Toggle(isOn: $includeSpeedtest) {
                    toggleLabel("Mon dernier speedtest", detail: speedtestSummary)
                }
                .disabled(lastSpeedtest == nil)
                .accessibilityIdentifier("bugs.composer.speedtest")
                Divider()
                Toggle(isOn: $includeLocation) {
                    toggleLabel("Position approximative",
                                detail: approximateLocation == nil
                                    ? String(localized: "Position indisponible pour l'instant")
                                    : String(localized: "À 1 km près, pour un bug lié au lieu"))
                }
                .disabled(approximateLocation == nil && !includeLocation)
                .accessibilityIdentifier("bugs.composer.location")
            }
            .tint(SQColor.brandRed)
            .padding(SQSpace.lg)
            .sqCardBackground()
            Label("Rien d’autre n’est envoyé. L’équipe voit ton nom d’utilisateur, jamais ta position exacte.", systemImage: "lock")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func toggleLabel(_ title: LocalizedStringKey, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(SQFont.body(15, .semibold, relativeTo: .body))
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: detail)
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var speedtestSummary: String {
        guard let result = lastSpeedtest else { return String(localized: "Aucun test sur cet iPhone pour l'instant") }
        let speed = result.downloadMbps.formatted(.number.precision(.fractionLength(0)))
        return "\(speed) Mbit/s · \(result.createdAt.formatted(.relative(presentation: .named)))"
    }

    private var approximateLocation: BugReportContext.Location? {
        services.location.cachedLocation().map {
            BugReportContext.Location(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
        }
    }

    private func success(_ report: BugReport) -> some View {
        VStack(spacing: SQSpace.lg) {
            Spacer(minLength: SQSpace.xl)
            SQIconPastille(systemImage: "checkmark", size: 72, tint: SQColor.success, fill: SQColor.successSoft,
                           font: .system(size: 30, weight: .bold))
            Text("Merci, c'est envoyé")
                .font(SQFont.display(26, .bold, relativeTo: .title))
                .foregroundStyle(SQColor.label)
                .multilineTextAlignment(.center)
                .sqHeader()
            Text("L'équipe te répond ici et par notification. Un bug confirmé te rapporte des points.")
                .font(SQType.callout)
                .foregroundStyle(SQColor.labelSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: SQSpace.xl)
            GradientButton("Voir mon signalement") {
                onOpen(report)
                dismiss()
            }
            .accessibilityIdentifier("bugs.composer.open")
            GradientButton("Fermer", style: .secondary) { dismiss() }
                .accessibilityIdentifier("bugs.composer.done")
        }
        .padding(SQSpace.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var queuedConfirmation: some View {
        VStack(spacing: SQSpace.lg) {
            Spacer(minLength: SQSpace.xl)
            SQIconPastille(systemImage: "tray.and.arrow.up", size: 72, tint: SQColor.warning, fill: SQColor.warningSoft,
                           font: .system(size: 28, weight: .bold))
            Text("Gardé sur l'iPhone")
                .font(SQFont.display(26, .bold, relativeTo: .title))
                .foregroundStyle(SQColor.label)
                .multilineTextAlignment(.center)
                .sqHeader()
            Text("Pas de connexion pour l'instant. Ton signalement part tout seul au retour du réseau, puis apparaît dans ta liste.")
                .font(SQType.callout)
                .foregroundStyle(SQColor.labelSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: SQSpace.xl)
            GradientButton("Fermer") { dismiss() }
                .accessibilityIdentifier("bugs.composer.queuedDone")
        }
        .padding(SQSpace.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Le signalement repris est renvoyé ou remis en file : l'ancien exemplaire refusé s'efface.
    private func dropResumed() async {
        if let resume { await services.bugReports.discardReturned(resume.submissionID) }
    }

    private func send() async {
        guard canSend, let device else { return }
        isSending = true
        error = nil
        defer { isSending = false }
        let speedtest = includeSpeedtest ? lastSpeedtest.map {
            BugReportContext.Speedtest(downloadMbps: $0.downloadMbps, uploadMbps: $0.uploadMbps, pingMs: $0.primaryPingMs,
                                       connectionType: $0.connectionType.rawValue, network: $0.networkDisplayName,
                                       measuredAt: ISO8601DateFormatter().string(from: $0.createdAt))
        } : nil
        var submission = BugReportSubmission(
            category: kind == .idea ? .feature : (category ?? .other),
            title: title,
            description: details,
            severity: kind == .bug ? severity : .medium,
            steps: kind == .bug ? steps : nil,
            expectedResult: kind == .bug ? expected : nil,
            images: attachments.images.map(\.dataURL),
            device: device,
            speedtest: speedtest,
            location: includeLocation ? approximateLocation : nil
        )
        submission.video = attachments.video
        // Hors connexion, la requête ne partirait pas : le signalement attend,
        // chiffré, et la file l'envoie au retour du réseau avec la même clé.
        if !services.networkPath.isOnline, !AppEnvironment.usesDemoData {
            do {
                try await services.bugReports.stage(submission, submissionID: submissionID)
                await dropResumed()
                Haptics.success()
                withAnimation(SQMotion.resolve(SQMotion.snappy, UIAccessibility.isReduceMotionEnabled)) { queued = true }
            } catch {
                Haptics.error()
                self.error = (error as? BugAttachmentError)?.errorDescription
                    ?? String(localized: "Pas de connexion. Réessaie quand le réseau revient : ton texte reste ici.")
            }
            return
        }
        do {
            let report = try await services.bugReports.submit(submission, submissionID: submissionID)
            await dropResumed()
            Haptics.success()
            onSent(report)
            withAnimation(SQMotion.resolve(SQMotion.snappy, UIAccessibility.isReduceMotionEnabled)) { sent = report }
        } catch {
            if error.isCancellation { return }
            Haptics.error()
            if let apiError = error as? APIError, case .transport = apiError {
                self.error = String(localized: "Pas de connexion. Réessaie quand le réseau revient : ton texte reste ici.")
            } else {
                self.error = error.userFacingMessage
            }
        }
    }
}

// MARK: Page d'un signalement

@MainActor
final class BugReportDetailViewModel: ObservableObject {
    @Published var report: BugReport?
    @Published var comments: [BugComment] = []
    @Published var isLoading = false
    @Published var loadFailed = false
    /// Le signalement est déjà affiché mais son rafraîchissement ou celui de la
    /// conversation a échoué : sans ce drapeau, « Pas encore de message » mentirait.
    @Published var refreshFailed = false
    @Published var errorMessage: String?
    @Published var draft = ""
    private var submissionID = UUID()
    @Published var isSending = false
    @Published var isDeleting = false

    let reportId: String
    private let service: BugReportsServicing
    static let maxImages = 3

    init(service: BugReportsServicing, report: BugReport?, reportId: String) {
        self.service = service
        self.report = report
        self.reportId = report?.id ?? reportId
    }

    /// Le serveur exige un texte : une image seule ne part pas.
    var canSend: Bool { !isSending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func load() async {
        isLoading = true
        loadFailed = false
        defer { isLoading = false }
        async let fetchedReport = try? service.report(id: reportId)
        async let fetchedComments = try? service.comments(bugId: reportId)
        let loadedReport = await fetchedReport
        let loadedComments = await fetchedComments
        if let value = loadedReport {
            report = value
            BugReportsSeenStore.markSeen(value)
        }
        if let value = loadedComments {
            comments = value.sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
        }
        if Task.isCancelled { return }
        loadFailed = report == nil
        refreshFailed = report != nil && (loadedReport == nil || loadedComments == nil)
    }

    func send(attachments: BugAttachmentDraft) async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, attachments.ready else { return }
        isSending = true
        errorMessage = nil
        defer { isSending = false }
        do {
            let comment = try await service.addComment(
                bugId: reportId, content: text, images: attachments.images.map(\.dataURL),
                video: attachments.video, submissionID: submissionID
            )
            withAnimation(SQMotion.resolve(SQMotion.bouncy, UIAccessibility.isReduceMotionEnabled)) { comments.append(comment) }
            draft = ""
            attachments.images = []
            attachments.video = nil
            submissionID = UUID()
            Haptics.success()
            // Une réponse rouvre un signalement résolu : le statut affiché suit,
            // et sa propre activité n'allume pas le badge du Profil.
            if let refreshed = try? await service.report(id: reportId) {
                report = refreshed
                BugReportsSeenStore.markSeen(refreshed)
            }
        } catch {
            errorMessage = (error as? BugAttachmentError)?.errorDescription ?? error.userFacingMessage
            Haptics.error()
        }
    }

    func delete() async -> Bool {
        isDeleting = true
        errorMessage = nil
        defer { isDeleting = false }
        do {
            try await service.delete(bugId: reportId)
            Haptics.success()
            return true
        } catch {
            errorMessage = String(localized: "Suppression impossible. Réessaie.")
            Haptics.error()
            return false
        }
    }
}

/// Un signalement : réponse de l'équipe, description et captures, puis la
/// conversation. Poussée depuis la liste, ou présentée en feuille depuis une
/// notification (`onClose`).
struct BugReportDetailView: View {
    @StateObject private var model: BugReportDetailViewModel
    @StateObject private var attachments = BugAttachmentDraft()
    var onDeleted: ((String) -> Void)?
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewerImage: AntennaReportImage?
    @State private var confirmDelete = false

    init(service: BugReportsServicing, report: BugReport? = nil, reportId: String? = nil,
         onClose: (() -> Void)? = nil, onDeleted: ((String) -> Void)? = nil) {
        _model = StateObject(wrappedValue: BugReportDetailViewModel(service: service, report: report,
                                                                    reportId: report?.id ?? reportId ?? ""))
        self.onClose = onClose
        self.onDeleted = onDeleted
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: SQSpace.lg) {
                        topBar
                        if let report = model.report {
                            header(report)
                            if let response = report.adminResponse?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !response.isEmpty {
                                teamReply(response)
                            }
                            if report.status == .resolved, let fix = report.fixVersion, !fix.isEmpty {
                                VStack(spacing: SQSpace.sm2) { SQFactRow(label: "Corrigé dans", value: fix) }
                                    .padding(SQSpace.lg)
                                    .sqCardBackground()
                            }
                            descriptionCard(report)
                            conversation
                        } else if model.isLoading {
                            SQSpinner().tint(SQColor.brandRed).frame(maxWidth: .infinity).padding(.top, SQSpace.xl)
                        } else if model.loadFailed {
                            ErrorStateView(title: "Signalement indisponible",
                                           message: String(localized: "Impossible de charger ce signalement.")) {
                                Task { await model.load() }
                            }
                        }
                    }
                    .padding(.horizontal, SQSpace.lg)
                    .padding(.vertical, SQSpace.sm)
                }
                .onChangeCompat(of: model.comments.count) { _, _ in
                    guard let last = model.comments.last else { return }
                    withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.dangerInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, SQSpace.lg)
                    .padding(.vertical, SQSpace.sm)
                    .background(SQColor.dangerSoft)
            }
            if let report = model.report {
                footer(report)
            }
        }
        .sqReadableWidth()
        .signalQuestBackground()
        .navigationTitle(model.report?.title ?? "")
        .toolbar(.hidden, for: .navigationBar)
        .sqKeepsSwipeBack()
        .task { await model.load() }
        .sqCover(item: $viewerImage) { image in
            AntennaReportImageViewer(image: image, cacheScope: BugCaptureImageScope.current)
        }
        .sqConfirmation("Supprimer ce signalement ?", isPresented: $confirmDelete) {
            SQAction("Supprimer", role: .destructive) {
                Task {
                    guard await model.delete() else { return }
                    onDeleted?(model.reportId)
                    close()
                }
            }
        } message: {
            Text("Il disparaît aussi du site, et l'équipe ne pourra plus te répondre.")
        }
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    private var topBar: some View {
        HStack {
            // Page poussée : retour à gauche ; en feuille, la croix passe à droite après le menu.
            if onClose == nil {
                SQIconButton("chevron.left", label: "Retour", identifier: "bugs.detail.back") { close() }
            }
            Spacer()
            if model.report != nil {
                SQMenu(Text(verbatim: model.report?.title ?? "")) {
                    SQActionSection {
                        SQAction("Supprimer le signalement", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    }
                } label: {
                    SQIconButtonLabel(systemImage: "ellipsis")
                }
                .disabled(model.isDeleting)
                .accessibilityLabel("Plus d'actions")
                .accessibilityIdentifier("bugs.detail.more")
            }
            if onClose != nil {
                SQIconButton("xmark", label: "Fermer", identifier: "bugs.detail.back") { close() }
            }
        }
    }

    private func header(_ report: BugReport) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text(verbatim: report.isIdea ? String(localized: "Idée") : String(localized: "Bug · \(report.category.label)"))
                .sqKicker()
            Text(verbatim: report.title)
                .font(SQFont.display(26, .bold, relativeTo: .title))
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .sqHeader()
            FlowLayout(spacing: SQSpace.sm) {
                BugStatusPill(status: report.status)
                if !report.isIdea {
                    BugStatusPill(text: report.severity.pillLabel)
                }
            }
            let meta = [report.createdAt?.formatted(.dateTime.day().month(.abbreviated).year()), report.deviceModel,
                        report.appVersion].compactMap { $0 }.filter { !$0.isEmpty }
            if !meta.isEmpty {
                Text(verbatim: meta.joined(separator: " · "))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
        }
        .accessibilityIdentifier("bugs.detail.header")
    }

    private func teamReply(_ response: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Réponse de l'équipe", systemImage: "checkmark.seal.fill")
                .font(SQFont.body(12, .semibold, relativeTo: .caption))
                .foregroundStyle(SQColor.ink2)
            Text(verbatim: response)
                .font(SQType.body)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SQColor.chip, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("bugs.detail.reply")
    }

    private func descriptionCard(_ report: BugReport) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            Text(verbatim: report.description)
                .font(SQType.body)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
            if let steps = report.steps, !steps.isEmpty {
                labelled("Étapes pour reproduire", steps)
            }
            if let expected = report.expectedResult, !expected.isEmpty {
                labelled("Ce que tu attendais", expected)
            }
            if let clip = report.images.first(where: BugReportVideo.isVideo) {
                BugVideoButton(raw: clip, bugID: report.id)
            }
            let images = report.images.filter { !BugReportVideo.isVideo($0) }.compactMap(AntennaReportImage.parse)
            if !images.isEmpty {
                imageRow(images, side: 74)
            }
        }
        .padding(SQSpace.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqCardBackground()
    }

    private func labelled(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(SQFont.body(13, .semibold, relativeTo: .subheadline))
                .foregroundStyle(SQColor.labelSecondary)
            Text(verbatim: value)
                .font(SQType.callout)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func imageRow(_ images: [AntennaReportImage], side: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: SQSpace.sm) {
                ForEach(images) { image in
                    Button { viewerImage = image } label: {
                        Group {
                            switch image {
                            case .remote(let url):
                                let scope = BugCaptureImageScope.current
                                RemoteImage(url: scope == nil ? nil : url, maxDimension: side * 2, contentMode: .fill,
                                            cacheScope: scope ?? .publicContent) { SQColor.surfaceMuted }
                            case .inline(let uiImage):
                                Image(uiImage: uiImage).resizable().scaledToFill()
                            }
                        }
                        .frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Capture jointe, toucher pour agrandir")
                }
            }
        }
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            Text("Conversation").sqKicker()
            if model.refreshFailed {
                SQInlineError(message: String(localized: "Impossible d'actualiser ce signalement. Vérifie ta connexion."))
                Button("Réessayer") { Task { await model.load() } }
                    .font(SQFont.body(14, .semibold, relativeTo: .callout))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44, alignment: .leading)
                    .accessibilityIdentifier("bugs.detail.retry")
            }
            if model.comments.isEmpty && !model.refreshFailed {
                Text("Pas encore de message. L'équipe te répond ici, et tu peux ajouter des précisions.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(model.comments) { comment in
                    bubble(comment).id(comment.id)
                }
            }
        }
    }

    /// L'équipe à gauche sur la carte, moi à droite à l'encre. Un membre de
    /// l'équipe est nommé, avec la pastille « Équipe ».
    private func bubble(_ comment: BugComment) -> some View {
        let isTeam = comment.isAdmin
        return HStack {
            if !isTeam { Spacer(minLength: SQSpace.xxl) }
            VStack(alignment: .leading, spacing: 3) {
                if isTeam { author(comment) }
                if !comment.content.isEmpty {
                    Text(verbatim: comment.content)
                        .font(SQType.callout)
                        .foregroundStyle(isTeam ? SQColor.label : SQColor.onInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let clip = comment.images.first(where: BugReportVideo.isVideo) {
                    BugVideoButton(raw: clip, bugID: model.reportId, commentID: comment.id)
                }
                let images = comment.images.filter { !BugReportVideo.isVideo($0) }.compactMap(AntennaReportImage.parse)
                if !images.isEmpty { imageRow(images, side: 96) }
                if let date = comment.createdAt {
                    Text(date, format: .dateTime.day().month(.abbreviated).hour().minute())
                        .font(SQFont.body(11, .regular, relativeTo: .caption2))
                        .foregroundStyle(isTeam ? SQColor.labelSecondary : SQColor.onInk)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background {
                if isTeam {
                    UnevenRoundedRectangleCompat(bottomLeading: true)
                        .fill(SQColor.surface)
                        .overlay { UnevenRoundedRectangleCompat(bottomLeading: true).strokeBorder(SQOledPalette.cardStroke, lineWidth: 1) }
                } else {
                    UnevenRoundedRectangleCompat(bottomLeading: false).fill(SQColor.label)
                }
            }
            .accessibilityElement(children: comment.images.isEmpty ? .combine : .contain)
            if isTeam { Spacer(minLength: SQSpace.xxl) }
        }
    }

    @ViewBuilder
    private func author(_ comment: BugComment) -> some View {
        let name = comment.user?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if comment.isAdmin {
            HStack(spacing: 6) {
                if name.isEmpty {
                    Text("Équipe SignalQuest")
                } else {
                    Text(verbatim: name)
                    Label("Équipe", systemImage: "checkmark.seal.fill")
                        .labelStyle(.titleAndIcon)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(SQColor.chip, in: Capsule())
                }
            }
            .font(SQFont.body(11, .bold, relativeTo: .caption2))
            .foregroundStyle(SQColor.ink2)
        } else if !name.isEmpty {
            Text(verbatim: name)
                .font(SQFont.body(11, .bold, relativeTo: .caption2))
                .foregroundStyle(SQColor.labelSecondary)
        }
    }

    @ViewBuilder
    private func footer(_ report: BugReport) -> some View {
        if report.status.acceptsReplies {
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                BugAttachmentStatus(draft: attachments)
                    .disabled(model.isSending)
                HStack(spacing: SQSpace.sm2) {
                    BugAttachmentPickers(draft: attachments, reply: true)
                        .disabled(model.isSending)
                    TextField(report.status == .resolved ? "Le problème revient ? Réponds ici…" : "Écrire une réponse…",
                              text: $model.draft, axis: .vertical)
                        .font(SQType.body)
                        .foregroundStyle(SQColor.label)
                        .lineLimit(1...4)
                        .padding(.horizontal, SQSpace.lg)
                        .padding(.vertical, SQSpace.sm2)
                        .frame(minHeight: 44)
                        .sqFieldSurface(in: RoundedRectangle(cornerRadius: SQRadius.pill, style: .continuous))
                        .accessibilityIdentifier("bugs.detail.reply.field")
                        .disabled(model.isSending)
                    Button { Task { await model.send(attachments: attachments) } } label: {
                        ReportSendDisc(isSending: model.isSending, isActive: model.canSend && attachments.ready)
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .disabled(!model.canSend || !attachments.ready)
                    .accessibilityLabel("Envoyer")
                    .accessibilityIdentifier("bugs.detail.reply.send")
                }
                if report.status == .resolved {
                    Text("Répondre rouvre le signalement.")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .padding(.leading, 44 + SQSpace.sm2)
                }
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.vertical, SQSpace.sm2)
            .background { SQPageSurface() }
            .overlay(alignment: .top) { Divider() }
        } else {
            Label("Ce signalement est clos, les réponses sont fermées. Tu peux en ouvrir un nouveau.", systemImage: "lock")
                .font(SQType.callout)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(SQSpace.lg)
                .sqCardBackground()
                .padding(SQSpace.lg)
                .accessibilityIdentifier("bugs.detail.closed")
        }
    }
}

/// Bulle à un coin resserré (celui de l'auteur), compatible iOS 16 :
/// `UnevenRoundedRectangle` n'existe qu'à partir d'iOS 17.
private struct UnevenRoundedRectangleCompat: InsettableShape {
    let bottomLeading: Bool
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let big: CGFloat = 18, small: CGFloat = 6
        let bl = bottomLeading ? small : big, br = bottomLeading ? big : small
        var path = Path()
        path.move(to: CGPoint(x: r.minX + big, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - big, y: r.minY))
        path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY + big), radius: big)
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - br))
        path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX - br, y: r.maxY), radius: br)
        path.addLine(to: CGPoint(x: r.minX + bl, y: r.maxY))
        path.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY - bl), radius: bl)
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + big))
        path.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + big, y: r.minY), radius: big)
        path.closeSubpath()
        return path
    }

    func inset(by amount: CGFloat) -> UnevenRoundedRectangleCompat {
        var copy = self
        copy.inset += amount
        return copy
    }
}

// MARK: - Espace Admin

/// Admin · « Bugs et retours » : tous les signalements, pour l'équipe, comme la page
/// d'admin du site. L'entrée n'apparaît qu'aux comptes administrateurs ; le serveur
/// garde la porte (403 pour tout autre compte).
struct AdminBugsView: View {
    let service: AdminBugsServicing

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var filters = AdminBugFilters()
    @State private var loadedFilters: AdminBugFilters?
    @State private var page: AdminBugsPage?
    @State private var bugs: [AdminBug] = []
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var loadError: String?
    /// « Voir plus » a échoué : « Réessayer » relance cette page, pas toute la liste.
    @State private var loadMoreFailed = false
    /// Un statut ou un assigné a changé dans le détail : la ligne a pu changer de
    /// segment. On recharge au retour sur la liste, pas pendant que le détail est ouvert.
    @State private var needsRefresh = false
    @State private var search = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                header
                searchField
                SQSegmentedFilter(
                    selection: $filters.segment,
                    options: AdminBugSegment.allCases.map { (value: $0, label: segmentLabel($0), icon: String?.none) }
                )
                // Le segment ajoute sa propre marge latérale : on la compense.
                .padding(.horizontal, -SQSpace.lg)
                .accessibilityIdentifier("admin.bugs.segments")
                content
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.vertical, SQSpace.sm)
        }
        .sqReadableWidth()
        .signalQuestBackground()
        .navigationTitle("Bugs et retours")
        .toolbar(.hidden, for: .navigationBar)
        .sqKeepsSwipeBack()
        .task(id: filters) { await load() }
        .task(id: search) {
            // La recherche part une fois la frappe posée, pas à chaque lettre.
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            filters.query = search
        }
        // Le chargement part dans sa propre tâche : SwiftUI annule celle du geste, et la
        // réponse reçue était jetée sans bruit (IOS-090, comme le fil).
        .refreshable { await Task { await load() }.value }
        .onAppear {
            guard needsRefresh else { return }
            needsRefresh = false
            Task { await load() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            HStack {
                SQIconButton("chevron.left", label: "Retour", identifier: "admin.back") { dismiss() }
                Spacer()
                filterMenu
            }
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text("Admin").sqKicker()
                Text("Bugs et retours")
                    .font(SQFont.display(28, .bold, relativeTo: .largeTitle))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .sqHeader()
                Text("Tous les signalements de l'app iPhone, d'Android et du site. Seule l'équipe voit cet espace.")
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let summary {
                    Text(verbatim: summary)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.ink2)
                        .accessibilityIdentifier("admin.bugs.summary")
                }
            }
        }
    }

    /// « 4 à trier · 1 bloquant », avec la source et « à moi » appliqués.
    private var summary: String? {
        guard let page else { return nil }
        var parts: [String] = []
        if let triage = page.count(.triage) { parts.append(String(localized: "\(triage) à trier")) }
        if let critical = page.counts["critical"], critical > 0 {
            parts.append(critical == 1 ? String(localized: "1 bloquant") : String(localized: "\(critical) bloquants"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func segmentLabel(_ segment: AdminBugSegment) -> String {
        guard let count = page?.count(segment) else { return segment.label }
        return "\(segment.label) \(count.formatted())"
    }

    private var searchField: some View {
        HStack(spacing: SQSpace.sm) {
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.semibold))
                .foregroundStyle(SQColor.labelSecondary)
                .accessibilityHidden(true)
            TextField("Titre, appareil, version, signaleur…", text: $search)
                .font(SQType.body)
                .foregroundStyle(SQColor.label)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { filters.query = search }
                .accessibilityIdentifier("admin.bugs.search")
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(SQColor.labelTertiary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Effacer la recherche")
            }
        }
        .padding(.leading, SQSpace.lg)
        .frame(minHeight: 48)
        .sqFieldSurface(in: RoundedRectangle(cornerRadius: SQRadius.pill, style: .continuous))
    }

    /// Source, « à moi » et « bloquants » : dans un menu, pour garder la page aux seuls segments.
    private var filterMenu: some View {
        SQMenu("Filtres") {
            SQActionSection("Source") {
                ForEach(AdminBugSource.allCases) { source in
                    SQActionCheck(source.label, isOn: filters.source == source) { filters.source = source }
                }
            }
            SQActionSection {
                SQActionToggle("Assignés à moi", isOn: $filters.onlyMine)
                SQActionToggle("Bloquants seulement", isOn: $filters.onlyCritical)
            }
            if filters.activeCount > 0 {
                SQActionSection {
                    SQAction("Effacer les filtres", systemImage: "xmark.circle", role: .destructive) {
                        filters.source = .all
                        filters.onlyMine = false
                        filters.onlyCritical = false
                    }
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(filters.activeCount > 0 ? SQColor.onInk : SQColor.label)
                .frame(width: 44, height: 44)
                .sqSurface(filters.activeCount > 0 ? SQColor.label : SQColor.chip, in: Circle())
                .contentShape(Circle())
        }
        .accessibilityLabel("Filtres")
        .accessibilityValue(filters.activeCount > 0 ? String(localized: "\(filters.activeCount) actifs") : "")
        .accessibilityIdentifier("admin.filters")
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && bugs.isEmpty {
            SQSpinner().tint(SQColor.brandRed).frame(maxWidth: .infinity).padding(.top, SQSpace.xl)
        } else if let loadError, bugs.isEmpty {
            ErrorStateView(title: "Signalements indisponibles", message: loadError) { Task { await load() } }
        } else if bugs.isEmpty {
            EmptyStateView(title: "Rien dans ce segment",
                           message: "Change de segment ou de filtres pour voir les autres signalements.",
                           systemImage: "tray")
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("admin.bugs.empty")
        } else {
            // Une liste déjà affichée garde ses lignes quand un rafraîchissement ou « Voir plus » échoue : on le dit.
            if let loadError {
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    SQInlineError(message: loadError)
                    Button("Réessayer") {
                        Task { if loadMoreFailed { await loadMore() } else { await load() } }
                    }
                    .font(SQFont.body(14, .semibold, relativeTo: .callout))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44, alignment: .leading)
                    .accessibilityIdentifier("admin.bugs.retry")
                }
            }
            VStack(spacing: 0) {
                ForEach(Array(bugs.enumerated()), id: \.element.id) { index, bug in
                    if index > 0 { Divider() }
                    NavigationLink {
                        AdminBugDetailView(service: service, bug: bug, onChange: { updated in
                            guard let position = bugs.firstIndex(where: { $0.id == updated.id }) else { return }
                            let previous = bugs[position]
                            bugs[position] = updated
                            if previous.report.status != updated.report.status || previous.assignee?.id != updated.assignee?.id {
                                needsRefresh = true
                            }
                        })
                    } label: {
                        row(bug)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("admin.bugs.row.\(bug.id)")
                }
            }
            .padding(.horizontal, SQSpace.lg)
            .sqCardBackground()
            if page?.hasMore == true {
                Button { Task { await loadMore() } } label: {
                    HStack(spacing: SQSpace.sm) {
                        if isLoadingMore { SQSpinner() }
                        Text("Voir plus")
                    }
                    .font(SQFont.body(15, .semibold, relativeTo: .body))
                    .foregroundStyle(SQColor.label)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .sqSurface(SQColor.chip, in: Capsule(style: .continuous))
                }
                .buttonStyle(SQPressButtonStyle())
                .disabled(isLoadingMore)
                .accessibilityIdentifier("admin.bugs.more")
            }
        }
    }

    private func row(_ bug: AdminBug) -> some View {
        let report = bug.report
        return HStack(alignment: .top, spacing: SQSpace.md) {
            BugReportPastille(report: report)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: report.title.isEmpty ? String(localized: "Sans titre") : report.title)
                    .font(SQFont.body(15, .semibold, relativeTo: .body))
                    .foregroundStyle(SQColor.label)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Text(verbatim: Self.subtitle(bug))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.ink2)
                FlowLayout(spacing: SQSpace.sm2) {
                    if report.severity == .critical {
                        fact(String(localized: "Bloquant"), "exclamationmark.octagon.fill", tint: SQColor.dangerInk)
                    }
                    if bug.commentCount > 0 { fact(bug.commentCount.formatted(), "bubble.left") }
                    if let assignee = bug.assignee {
                        fact(assignee.isMe ? String(localized: "À moi") : assignee.displayName,
                             assignee.isMe ? "person.fill" : "person")
                    }
                    if bug.similarCount > 0 {
                        fact(String(localized: "+\(bug.similarCount) similaires"), "square.on.square")
                    }
                }
                if dynamicTypeSize.isAccessibilitySize {
                    BugStatusPill(status: report.status)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !dynamicTypeSize.isAccessibilitySize {
                BugStatusPill(status: report.status)
            }
        }
        .padding(.vertical, SQSpace.md)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func fact(_ text: String, _ icon: String, tint: Color = SQColor.ink2) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(verbatim: text)
        }
        .font(SQFont.body(12, .semibold, relativeTo: .caption))
        .foregroundStyle(tint)
    }

    /// « iOS · Plantage · Alex · il y a 2 h ».
    static func subtitle(_ bug: AdminBug) -> String {
        let when = bug.report.createdAt?.formatted(.relative(presentation: .named))
        return [bug.sourceLabel, bug.report.category.label, bug.reporter?.displayName, when]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func load() async {
        isLoading = true
        loadError = nil
        loadMoreFailed = false
        defer { isLoading = false }
        // Un autre segment ou d'autres filtres : la liste d'avant ne doit pas rester à l'écran.
        if loadedFilters != filters { bugs = [] }
        do {
            let result = try await service.list(filters, page: 1)
            guard !Task.isCancelled else { return }
            page = result
            bugs = result.bugs
            loadedFilters = filters
        } catch {
            guard !error.isCancellation else { return }
            loadError = error.userFacingMessage
        }
    }

    private func loadMore() async {
        guard let page, page.hasMore, !isLoadingMore else { return }
        isLoadingMore = true
        loadError = nil
        loadMoreFailed = false
        defer { isLoadingMore = false }
        do {
            let next = try await service.list(filters, page: page.currentPage + 1)
            let known = Set(bugs.map(\.id))
            bugs.append(contentsOf: next.bugs.filter { !known.contains($0.id) })
            self.page = next
        } catch {
            guard !error.isCancellation else { return }
            loadError = error.userFacingMessage
            loadMoreFailed = true
        }
    }
}

@MainActor
final class AdminBugDetailModel: ObservableObject {
    @Published private(set) var detail: AdminBugDetail?
    @Published private(set) var isLoading = false
    @Published private(set) var loadError: String?
    @Published var actionError: String?
    @Published var draft = ""
    /// Une note interne par défaut : une réponse publique prévient le signaleur.
    @Published var draftIsInternal = true
    @Published var fixVersionDraft = ""
    @Published private(set) var isSending = false
    @Published private(set) var isSaving = false

    let bugId: String
    private let initial: AdminBug?
    private let service: AdminBugsServicing
    static let fixVersionLimit = 50

    /// `bug` absent : ouvert depuis une notification, qui ne porte que l'identifiant.
    init(service: AdminBugsServicing, bug: AdminBug?, bugId: String) {
        self.service = service
        self.initial = bug
        self.bugId = bug?.id ?? bugId
        self.fixVersionDraft = bug?.report.fixVersion ?? ""
    }

    var bug: AdminBug? { detail?.bug ?? initial }
    var comments: [AdminBugComment] { detail?.comments ?? [] }
    var canSend: Bool { !isSending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var fixVersionChanged: Bool {
        let value = fixVersionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return value != (bug?.report.fixVersion ?? "") && value.count <= Self.fixVersionLimit
    }

    func load() async {
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            let value = try await service.detail(id: bugId)
            guard !Task.isCancelled else { return }
            detail = value
            fixVersionDraft = value.bug.report.fixVersion ?? ""
        } catch {
            guard !error.isCancellation else { return }
            loadError = error.userFacingMessage
        }
    }

    /// Écrit, puis relit : c'est le serveur qui décide (assignation refusée, statut voisin…).
    @discardableResult
    func apply(_ patch: AdminBugPatch) async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        actionError = nil
        defer { isSaving = false }
        do {
            try await service.update(id: bugId, patch)
            await load()
            Haptics.success()
            return true
        } catch {
            actionError = error.userFacingMessage
            Haptics.error()
            return false
        }
    }

    func saveFixVersion() async {
        let value = fixVersionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fixVersionChanged else { return }
        await apply(AdminBugPatch(fixVersion: value))
    }

    func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSending, !text.isEmpty else { return }
        isSending = true
        actionError = nil
        defer { isSending = false }
        do {
            try await service.comment(id: bugId, content: text, isInternal: draftIsInternal)
            draft = ""
            await load()
            Haptics.success()
        } catch {
            actionError = String(localized: "Échec de l'envoi. Réessaie.")
            Haptics.error()
        }
    }
}

/// Un signalement vu par l'équipe : tri (statut, gêne, assignation, version corrigée,
/// réponse affichée), contexte et trace, puis la discussion, publique ou interne.
struct AdminBugDetailView: View {
    @StateObject private var model: AdminBugDetailModel
    var onChange: ((AdminBug) -> Void)?
    /// Présenté en feuille depuis une notification : une croix plutôt qu'un retour.
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewerImage: AntennaReportImage?
    @State private var editingResponse = false
    @State private var showsFullTrace = false
    /// Défile jusqu'au dernier message après un envoi, pas à l'ouverture : on lit d'abord le tri.
    @State private var scrollsToLatest = false

    private static let statuses: [BugStatus] = [.open, .inProgress, .resolved, .closed, .wontFix]

    /// Même forme que la version envoyée avec un signalement, avec celle de l'app en cours.
    private static var currentVersionExample: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    init(service: AdminBugsServicing, bug: AdminBug? = nil, bugId: String? = nil,
         onClose: (() -> Void)? = nil, onChange: ((AdminBug) -> Void)? = nil) {
        _model = StateObject(wrappedValue: AdminBugDetailModel(service: service, bug: bug,
                                                               bugId: bug?.id ?? bugId ?? ""))
        self.onClose = onClose
        self.onChange = onChange
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: SQSpace.lg) {
                        // Page poussée : retour à gauche ; en feuille, la croix ronde est à droite.
                        HStack {
                            if let onClose {
                                Spacer()
                                SQIconButton("xmark", label: "Fermer", identifier: "admin.detail.back") { onClose() }
                            } else {
                                SQIconButton("chevron.left", label: "Retour",
                                                  identifier: "admin.detail.back") { dismiss() }
                            }
                        }
                        if let bug = model.bug {
                            header(bug)
                            triage(bug)
                            descriptionCard(bug.report)
                            context(bug)
                            if let trace = bug.stackTrace?.trimmingCharacters(in: .whitespacesAndNewlines), !trace.isEmpty {
                                traceCard(trace)
                            }
                            if let notes = bug.legacyAdminNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                                section("Anciennes notes") {
                                    Text(verbatim: notes)
                                        .font(SQType.callout)
                                        .foregroundStyle(SQColor.label)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(SQSpace.lg)
                                        .sqCardBackground()
                                }
                            }
                            discussion
                        }
                        if model.bug == nil, model.loadError == nil {
                            SQSpinner().tint(SQColor.brandRed).frame(maxWidth: .infinity).padding(.top, SQSpace.xl)
                        }
                        if model.detail == nil, let error = model.loadError {
                            ErrorStateView(title: "Signalement indisponible", message: error) { Task { await model.load() } }
                        }
                    }
                    .padding(.horizontal, SQSpace.lg)
                    .padding(.vertical, SQSpace.sm)
                }
                .onChangeCompat(of: model.comments.count) { _, _ in
                    guard scrollsToLatest, let last = model.comments.last else { return }
                    scrollsToLatest = false
                    withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            if let error = model.actionError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.dangerInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, SQSpace.lg)
                    .padding(.vertical, SQSpace.sm)
                    .background(SQColor.dangerSoft)
                    .accessibilityIdentifier("admin.detail.error")
            }
            if model.bug != nil { composer }
        }
        .sqReadableWidth()
        .signalQuestBackground()
        .navigationTitle(model.bug?.report.title ?? "")
        .toolbar(.hidden, for: .navigationBar)
        .sqKeepsSwipeBack()
        .task { await model.load() }
        .onChangeCompat(of: model.detail) { _, detail in
            if let bug = detail?.bug { onChange?(bug) }
        }
        .sqCover(item: $viewerImage) { image in
            AntennaReportImageViewer(image: image, cacheScope: BugCaptureImageScope.current)
        }
        .sqPresent(isPresented: $editingResponse) {
            AdminBugResponseSheet(initial: model.bug?.report.adminResponse ?? "", errorMessage: model.actionError) { text in
                await model.apply(AdminBugPatch(adminResponse: text))
            }
        }
    }

    private func header(_ bug: AdminBug) -> some View {
        let report = bug.report
        return VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text(verbatim: [report.isIdea ? String(localized: "Idée") : String(localized: "Bug · \(report.category.label)"),
                            bug.sourceLabel].compactMap { $0 }.joined(separator: " · "))
                .sqKicker()
            Text(verbatim: report.title.isEmpty ? String(localized: "Sans titre") : report.title)
                .font(SQFont.display(26, .bold, relativeTo: .title))
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .sqHeader()
            FlowLayout(spacing: SQSpace.sm) {
                BugStatusPill(status: report.status)
                if !report.isIdea { BugStatusPill(text: report.severity.pillLabel) }
            }
            let meta = [bug.reporter?.displayName,
                        report.createdAt?.formatted(.dateTime.day().month(.abbreviated).year().hour().minute())]
                .compactMap { $0 }.filter { !$0.isEmpty }
            if !meta.isEmpty {
                Text(verbatim: meta.joined(separator: " · "))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.ink2)
            }
        }
        .accessibilityIdentifier("admin.detail.header")
    }

    // MARK: Tri

    private func triage(_ bug: AdminBug) -> some View {
        let report = bug.report
        return section("Tri") {
            VStack(spacing: 0) {
                SQMenu("Statut") {
                    SQActionSection {
                        ForEach(Self.statuses, id: \.self) { status in
                            SQActionCheck(status.label, isOn: report.status == status) {
                                Task { await model.apply(AdminBugPatch(status: status)) }
                            }
                        }
                    }
                } label: {
                    triageRow("Statut", value: report.status.label, icon: "flag")
                }
                .accessibilityIdentifier("admin.detail.status")
                Divider()
                SQMenu("Gêne") {
                    SQActionSection {
                        ForEach(BugSeverity.allCases) { severity in
                            SQActionCheck(severity.label, isOn: report.severity == severity) {
                                Task { await model.apply(AdminBugPatch(severity: severity)) }
                            }
                        }
                    }
                } label: {
                    triageRow("Gêne", value: report.severity.label, icon: "gauge.with.dots.needle.33percent")
                }
                .accessibilityIdentifier("admin.detail.severity")
                Divider()
                Button {
                    Task { await model.apply(AdminBugPatch(assignment: bug.assignee?.isMe == true ? .nobody : .me)) }
                } label: {
                    triageRow("Assigné à",
                              value: bug.assignee.map { $0.isMe ? String(localized: "Moi") : $0.displayName }
                                ?? String(localized: "Personne"),
                              icon: "person",
                              action: bug.assignee?.isMe == true ? String(localized: "Retirer") : String(localized: "M'assigner"))
                }
                .accessibilityIdentifier("admin.detail.assign")
                Divider()
                fixVersionRow
                Divider()
                Button {
                    model.actionError = nil
                    editingResponse = true
                } label: {
                    triageRow("Réponse affichée",
                              value: report.adminResponse.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Aucune"),
                              icon: "checkmark.seal",
                              action: String(localized: "Modifier"))
                }
                .accessibilityIdentifier("admin.detail.response")
            }
            .buttonStyle(.plain)
            .disabled(model.isSaving)
            .padding(.horizontal, SQSpace.lg)
            .sqCardBackground()
            Text("Le signaleur est prévenu quand le statut change.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.ink2)
        }
    }

    private func triageRow(_ title: LocalizedStringKey, value: String, icon: String, action: String? = nil) -> some View {
        HStack(spacing: SQSpace.md) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(SQColor.labelSecondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(SQFont.body(13, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(SQColor.ink2)
                Text(verbatim: value)
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.label)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let action {
                Text(verbatim: action)
                    .font(SQFont.body(14, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(SQColor.accentInk)
            } else {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, SQSpace.sm2)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var fixVersionRow: some View {
        HStack(spacing: SQSpace.md) {
            Image(systemName: "shippingbox")
                .font(.body.weight(.semibold))
                .foregroundStyle(SQColor.labelSecondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Corrigé dans")
                    .font(SQFont.body(13, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(SQColor.ink2)
                TextField(Self.currentVersionExample, text: $model.fixVersionDraft)
                    .font(SQType.callout)
                    .keyboardType(.numbersAndPunctuation)
                    .foregroundStyle(SQColor.label)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { Task { await model.saveFixVersion() } }
                    .accessibilityLabel("Corrigé dans")
                    .accessibilityIdentifier("admin.detail.fixVersion")
            }
            if model.fixVersionChanged {
                Button("Enregistrer") { Task { await model.saveFixVersion() } }
                    .font(SQFont.body(14, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("admin.detail.fixVersion.save")
            }
        }
        .padding(.vertical, SQSpace.sm2)
        .frame(minHeight: 52)
    }

    // MARK: Contenu

    private func descriptionCard(_ report: BugReport) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            if !report.description.isEmpty {
                Text(verbatim: report.description)
                    .font(SQType.body)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let steps = report.steps, !steps.isEmpty { labelled("Étapes pour reproduire", steps) }
            if let expected = report.expectedResult, !expected.isEmpty { labelled("Résultat attendu", expected) }
            if let clip = report.images.first(where: BugReportVideo.isVideo) {
                BugVideoButton(raw: clip, bugID: report.id)
            }
            let images = report.images.filter { !BugReportVideo.isVideo($0) }.compactMap(AntennaReportImage.parse)
            if !images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: SQSpace.sm) {
                        ForEach(images) { image in
                            Button { viewerImage = image } label: {
                                Group {
                                    switch image {
                                    case .remote(let url):
                                        let scope = BugCaptureImageScope.current
                                        RemoteImage(url: scope == nil ? nil : url, maxDimension: 148, contentMode: .fill,
                                                    cacheScope: scope ?? .publicContent) { SQColor.surfaceMuted }
                                    case .inline(let uiImage):
                                        Image(uiImage: uiImage).resizable().scaledToFill()
                                    }
                                }
                                .frame(width: 74, height: 74)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Capture jointe, toucher pour agrandir")
                        }
                    }
                }
            }
        }
        .padding(SQSpace.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqCardBackground()
    }

    private func labelled(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(SQFont.body(13, .semibold, relativeTo: .subheadline))
                .foregroundStyle(SQColor.ink2)
            Text(verbatim: value)
                .font(SQType.callout)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func context(_ bug: AdminBug) -> some View {
        let report = bug.report
        let rows: [(String, String?)] = [
            ("Appareil", report.deviceModel),
            ("Système", report.osVersion),
            ("Version", report.appVersion),
            ("Build", bug.build),
            ("Corrigé dans", bug.fixReleaseVersion),
            ("Signalements similaires", bug.similarCount > 0 ? bug.similarCount.formatted() : nil),
            ("Identifiant", report.id)
        ]
        let visible = rows.compactMap { label, value in value.flatMap { $0.isEmpty ? nil : (label, $0) } }
        return section("Contexte") {
            VStack(spacing: SQSpace.sm2) {
                ForEach(visible, id: \.0) { label, value in SQFactRow(label: label, value: value) }
            }
            .padding(SQSpace.lg)
            .sqCardBackground()
        }
    }

    private func traceCard(_ trace: String) -> some View {
        section("Trace de plantage") {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                Text(verbatim: trace)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(SQColor.label)
                    .lineLimit(showsFullTrace ? nil : 12)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("admin.detail.trace")
                if trace.split(separator: "\n").count > 12 {
                    Button(showsFullTrace ? String(localized: "admin.trace.collapse", defaultValue: "Réduire")
                           : String(localized: "Tout afficher")) { showsFullTrace.toggle() }
                        .font(SQFont.body(14, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(SQColor.accentInk)
                        .frame(minHeight: 44)
                }
            }
            .padding(SQSpace.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sqCardBackground()
        }
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text(title).sqKicker().accessibilityAddTraits(.isHeader)
            content()
        }
    }

    // MARK: Discussion

    private var discussion: some View {
        section("admin.discussion") {
            if model.comments.isEmpty {
                Text(model.detail == nil
                     ? String(localized: "Chargement de la discussion…")
                     : String(localized: "Pas encore de message. Une note interne reste entre membres de l'équipe."))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(model.comments) { entry($0).id($0.id) }
            }
        }
    }

    /// Note interne sur fond ambre avec un cadenas, réponse publique sur fond carmin
    /// doux, message du signaleur sur la carte.
    private func entry(_ item: AdminBugComment) -> some View {
        let comment = item.comment
        let kind: (label: String, icon: String, ink: Color, fill: Color?) =
            item.isInternal ? (String(localized: "Note interne"), "lock.fill", SQColor.ink2, SQColor.warningSoft)
            : comment.isAdmin ? (String(localized: "Réponse publique"), "checkmark.seal.fill", SQColor.ink2, SQColor.chip)
            : (String(localized: "Signaleur"), "person.fill", SQColor.ink2, nil)
        let name = item.authorName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: SQSpace.xs) {
            HStack(spacing: SQSpace.xs) {
                Image(systemName: kind.icon).accessibilityHidden(true)
                Text(verbatim: [name.flatMap { $0.isEmpty ? nil : $0 }, kind.label].compactMap { $0 }.joined(separator: " · "))
                Spacer(minLength: SQSpace.sm)
                if let date = comment.createdAt {
                    Text(date, format: .dateTime.day().month(.abbreviated).hour().minute())
                }
            }
            .font(SQFont.body(12, .semibold, relativeTo: .caption))
            .foregroundStyle(kind.ink)
            if !comment.content.isEmpty {
                Text(verbatim: comment.content)
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let clip = comment.images.first(where: BugReportVideo.isVideo) {
                BugVideoButton(raw: clip, bugID: model.bugId, commentID: comment.id)
            }
        }
        .padding(SQSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if let fill = kind.fill {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(fill)
            } else {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(SQColor.surface)
                    .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(SQOledPalette.cardStroke, lineWidth: 1) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(item.isInternal ? "admin.comment.internal" : "admin.comment.public")
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            SQSegmentedFilter(
                selection: $model.draftIsInternal,
                options: [(value: true, label: "Note interne", icon: "lock"),
                          (value: false, label: "Réponse au signaleur", icon: "bubble.left")]
            )
            .padding(.horizontal, -SQSpace.lg)
            .accessibilityIdentifier("admin.composer.kind")
            if !model.draftIsInternal {
                Text("Le signaleur la voit dans l'app et sur le site, et en est prévenu.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: SQSpace.sm2) {
                TextField(model.draftIsInternal ? "Note pour l'équipe…" : "Réponse au signaleur…",
                          text: $model.draft, axis: .vertical)
                    .font(SQType.body)
                    .foregroundStyle(SQColor.label)
                    .lineLimit(1...5)
                    .padding(.horizontal, SQSpace.lg)
                    .padding(.vertical, SQSpace.sm2)
                    .frame(minHeight: 44)
                    .sqFieldSurface(in: RoundedRectangle(cornerRadius: SQRadius.pill, style: .continuous))
                    .accessibilityIdentifier("admin.composer.field")
                Button {
                    scrollsToLatest = true
                    Task { await model.send() }
                } label: {
                    ReportSendDisc(isSending: model.isSending, isActive: model.canSend)
                }
                .buttonStyle(SQPressButtonStyle())
                .disabled(!model.canSend)
                .accessibilityLabel(model.draftIsInternal ? "Publier la note interne" : "Envoyer la réponse")
                .accessibilityIdentifier("admin.composer.send")
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.sm2)
        .background { SQPageSurface() }
        .overlay(alignment: .top) { Divider() }
    }
}

/// La réponse affichée en tête du signalement, sur l'app et sur le site.
private struct AdminBugResponseSheet: View {
    let initial: String
    /// L'échec d'enregistrement se lit ici : la barre d'erreur de la page est cachée derrière la feuille.
    let errorMessage: String?
    let save: (String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isSaving = false

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.lg) {
            Text("Elle apparaît en tête du signalement, dans l'app et sur le site.")
                .font(SQType.callout)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(SQType.body)
                .foregroundStyle(SQColor.label)
                .scrollContentBackground(.hidden)
                .padding(SQSpace.sm)
                .frame(minHeight: 160)
                .sqFieldSurface(in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                .accessibilityLabel("Réponse affichée")
                .accessibilityIdentifier("admin.response.field")
            if let errorMessage {
                SQInlineError(message: errorMessage)
                    .accessibilityIdentifier("admin.response.error")
            }
            GradientButton("Enregistrer", systemImage: "checkmark") {
                Task {
                    isSaving = true
                    defer { isSaving = false }
                    if await save(text.trimmingCharacters(in: .whitespacesAndNewlines)) { dismiss() }
                }
            }
            .disabled(isSaving || text == initial)
            .accessibilityIdentifier("admin.response.save")
            Spacer(minLength: 0)
        }
        .padding(SQSpace.lg)
        .padding(.top, SQSpace.sm)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sqSheetBar("Réponse affichée", closeIdentifier: "admin.response.close")
        .presentationBackgroundCompat(SQColor.bg)
        .onAppear { text = initial }
    }
}

/// Rond d'envoi (papier-avion) : encre pleine, ou, quand l'envoi est impossible, le dessin
/// crème des boutons inactifs (fond, filet et glyphe gris pleins) au lieu d'une opacité.
private struct ReportSendDisc: View {
    let isSending: Bool
    let isActive: Bool

    var body: some View {
        Image(systemName: isSending ? "ellipsis" : "paperplane.fill")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(isActive ? SQColor.onInk : GradientButton.inactiveInk)
            .frame(width: 44, height: 44)
            .sqGlassFill(isActive ? SQColor.label : GradientButton.inactiveFill,
                         tint: isActive ? SQColor.label : nil,
                         outline: isActive ? nil : GradientButton.inactiveLine,
                         in: Circle(), interactive: false, glassWhenEnabled: isActive)
    }
}
