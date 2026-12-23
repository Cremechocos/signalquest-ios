import SwiftUI

/// L34 (I-08, planche du 15/12) : « Exporter le trajet », pour son propriétaire seulement. Le
/// fichier part quand la page a chargé tous les points ; il est fait sur le téléphone. Avant de
/// l'écrire, le réglage « cacher le début et la fin de mes trajets » est relu : sans lui, rien
/// n'est exporté, plutôt qu'un fichier qui en dirait trop.
struct SessionExportSheet: View {
    @ObservedObject var model: SessionDetailViewModel
    let name: String
    let privacy: any SessionExportPrivacyReading
    let onRetryPoints: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var format: SessionExport.Format = .csv
    @State private var isBusy = false
    @State private var privacyFailed = false
    /// Le fichier n'a pas pu être écrit (iPhone plein, protection des fichiers).
    @State private var writeFailed = false
    @State private var shared: ExportedDataFile?
    /// Le fichier partagé, à retirer quand la feuille de partage se ferme (`shared` est déjà vide).
    @State private var sharedURL: URL?

    enum Failure: Equatable { case points, privacy, write }

    /// L'échec affiché : un chargement de points arrêté passe avant le réglage illisible, puis le fichier non écrit.
    nonisolated static func failure(pointsFailed: Bool, complete: Bool, privacyFailed: Bool, writeFailed: Bool = false) -> Failure? {
        if pointsFailed && !complete { return .points }
        if privacyFailed { return .privacy }
        return writeFailed ? .write : nil
    }

    nonisolated static func failureMessage(_ failure: Failure) -> LocalizedStringKey {
        switch failure {
        case .points: return "Les points n’ont pas tous pu être chargés. Réessaie dans un instant."
        case .privacy: return "Ton réglage de confidentialité n’a pas pu être lu : rien n’est exporté. Réessaie dans un instant."
        case .write: return "Le fichier n’a pas pu être créé. Libère de la place sur l’iPhone, puis réessaie."
        }
    }

    private var complete: Bool { model.hasLoadedAllPoints }
    private var failure: Failure? {
        Self.failure(pointsFailed: model.pointsLoadFailed, complete: complete, privacyFailed: privacyFailed,
                     writeFailed: writeFailed)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: SQSpace.md) {
                    formatOption(.csv, title: "Tableur (CSV)", systemImage: "tablecells",
                                 hint: "Un point par ligne : heure, position, RSRP en dBm, RSRQ et SINR en dB, cellule, bande.")
                    formatOption(.gpx, title: "Trace GPS (GPX)", systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                                 hint: "Le parcours, pour une app de carte ou de randonnée, avec le signal de chaque point.")
                    Text("Le fichier reprend tous les points du trajet. Sur un trajet à plusieurs SIM, une colonne SIM les distingue. Si tu caches le début et la fin de tes trajets, il les retire aussi, comme pour les autres. Tous tes points bruts : Réglages, « Mes points (CSV) ».")
                        .font(SQType.callout)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    status
                }
                .padding(.horizontal, SQSpace.lg)
                .padding(.vertical, SQSpace.md)
            }
            .background { SQPageSurface().ignoresSafeArea() }
            .sqSheetBar("Exporter le trajet", closeIdentifier: "sessionExport.close", onClose: { dismiss() }) {
                if failure == .points {
                    SQSheetActionButton("Réessayer", identifier: "sessionExport.retry") { onRetryPoints() }
                } else {
                    SQSheetActionButton("Exporter", isBusy: isBusy,
                                        identifier: "sessionExport.export") {
                        Task { await export() }
                    }
                    .disabled(!complete || isBusy)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .sqPresent(item: $shared, onDismiss: {
            // Partagé ou non, le fichier ne reste pas sur le téléphone ; l'export est fini.
            if let sharedURL { SessionExportFile.remove(sharedURL) }
            sharedURL = nil
            dismiss()
        }) { file in
            ShareSheet(items: [file.url])
        }
    }

    @ViewBuilder
    private var status: some View {
        if let failure {
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                Text("Export impossible").font(SQType.callout(.bold)).foregroundStyle(SQColor.dangerInk)
                Text(Self.failureMessage(failure))
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(SQSpace.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SQColor.dangerSoft, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("sessionExport.failure")
        } else if !complete {
            let loaded = model.detail?.points.count ?? 0
            let total = max(model.detail?.expectedPointRows ?? 0, loaded)
            Text("Préparation : \(loaded.formatted()) points sur \(total.formatted())…")
                .font(SQType.callout)
                .foregroundStyle(SQColor.labelSecondary)
                .accessibilityIdentifier("sessionExport.preparing")
        }
    }

    private func formatOption(_ value: SessionExport.Format, title: LocalizedStringKey, systemImage: String,
                              hint: LocalizedStringKey) -> some View {
        let selected = format == value
        return Button {
            Haptics.selection()
            format = value
        } label: {
            HStack(alignment: .top, spacing: SQSpace.md) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(SQColor.label)
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: SQSpace.xxs) {
                    Text(title).font(SQType.body(.bold)).foregroundStyle(SQColor.label)
                    Text(hint).font(SQType.callout).foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(selected ? SQColor.label : SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
            .padding(SQSpace.md)
            .frame(minHeight: 44)
            .background(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
                .strokeBorder(selected ? SQColor.label : SQColor.separator, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("sessionExport.format.\(value.rawValue)")
    }

    private func export() async {
        guard complete, !isBusy, let detail = model.detail else { return }
        isBusy = true
        privacyFailed = false
        writeFailed = false
        defer { isBusy = false }
        guard let hide = await privacy.hideTripEndpoints() else {
            privacyFailed = true
            Haptics.error()
            return
        }
        let session = detail.session
        // La SIM d'un point se lit comme sur la carte : sa série, à défaut son réseau ; son rang est celui de la page.
        let points = detail.points.map { point -> SessionExportPoint in
            var exported = SessionExportPoint(point)
            exported.seriesKey = SessionSeriesSelection.key(seriesKey: point.seriesKey, operatorKey: point.operatorKey)
            return exported
        }
        let context = SessionExport.Context(market: session.marketCodes.count == 1 ? session.marketCodes.first : nil,
                                            hasRsrp: SessionExport.hasRsrp(detail.points),
                                            simOrder: model.seriesChoices.map(\.key))
        let format = format
        let name = name
        let texts = SessionExportFile.Texts.localized
        // Plusieurs dizaines de milliers de points : le fichier se fait hors du fil de l'interface.
        let url: URL?
        do {
            url = try await Task.detached(priority: .userInitiated) {
                try SessionExportFile.make(sessionId: session.id, name: name, points: points, hideTripEndpoints: hide,
                                           format: format, context: context, texts: texts, exportedAt: Date()).write()
            }.value
        } catch {
            url = nil
        }
        guard let url else {
            writeFailed = true
            Haptics.error()
            return
        }
        Haptics.success()
        sharedURL = url
        shared = ExportedDataFile(url: url)
    }
}
