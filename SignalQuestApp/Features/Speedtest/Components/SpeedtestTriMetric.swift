import SwiftUI

struct SpeedtestTriMetric: View {
    let activePhase: SpeedtestPhase
    let progress: SpeedtestLiveProgress
    let result: SpeedtestRunResult?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: SQSpace.sm) { metricCells }
            } else {
                HStack(spacing: SQSpace.md) { metricCells }
            }
        }
    }

    @ViewBuilder
    private var metricCells: some View {
            cell(
                id: "latency",
                title: "Latence",
                value: pingText,
                unit: "ms",
                state: state(for: .ping),
                quality: pingQuality
            )
            cell(
                id: "download",
                title: "Réception",
                value: mbpsText(downloadMbps),
                unit: SpeedtestDetailContent.formatSpeedParts(downloadMbps).unit,
                state: state(for: .download),
                quality: mbpsQuality(downloadMbps)
            )
            cell(
                id: "upload",
                title: "Envoi",
                value: mbpsText(uploadMbps),
                unit: SpeedtestDetailContent.formatSpeedParts(uploadMbps).unit,
                state: state(for: .upload),
                quality: mbpsQuality(uploadMbps)
            )
    }

    var pingMsValue: Double? {
        let value = result?.primaryPingMs ?? progress.pingFinalMs ?? progress.pingLiveMs
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }

    /// Pendant sa phase, la cellule lit le débit instantané, comme l'aiguille ;
    /// une fois la phase passée, elle garde la moyenne retenue pour le résultat.
    var downloadMbps: Double? {
        let live = activePhase == .download && result == nil ? progress.downloadLiveMbps : nil
        let value = live ?? result?.downloadAverageMbps ?? progress.downloadAverageMbps ?? progress.downloadLiveMbps
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    var uploadMbps: Double? {
        let live = activePhase == .upload && result == nil ? progress.uploadLiveMbps : nil
        let value = live ?? result?.uploadAverageMbps ?? progress.uploadAverageMbps ?? progress.uploadLiveMbps
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    var pingText: String {
        guard let value = pingMsValue else { return "—" }
        return "\(Int(value.rounded()))"
    }

    var pingQuality: Color? {
        guard let ms = pingMsValue else { return nil }
        let theme = SQShareCardTheme.resolve(isDark: colorScheme == .dark, isPureBlack: false)
        return Color(uiColor: theme.latencyColor(ms: ms))
    }

    func mbpsQuality(_ mbps: Double?) -> Color? {
        guard let mbps, mbps > 0 else { return nil }
        return SQNetworkColors.speedColor(mbps)
    }

    /// Valeur compacte ; l'unité reste visible dans chaque carte, y compris
    /// lorsque la mesure n'a pas encore commencé.
    func mbpsText(_ value: Double?) -> String {
        SpeedtestDetailContent.formatSpeedParts(value).value
    }

    enum CellState { case pending, active, done }

    func state(for phase: SpeedtestPhase) -> CellState {
        let target = phase.order
        let current = activePhase.order
        if current > target { return .done }
        if current == target && isLiveTracked(activePhase) { return .active }
        if result != nil { return .done }
        return .pending
    }

    func isLiveTracked(_ phase: SpeedtestPhase) -> Bool {
        switch phase {
        case .ping, .download, .upload: return true
        default: return false
        }
    }

    func valueColor(_ value: String, state: CellState, quality: Color?) -> Color {
        if value == "—" { return SQColor.label }
        // La qualité reste portée par la jauge. Les couleurs RF/qualité ne
        // sont pas toutes des encres texte garanties à 4,5:1.
        return SQColor.label
    }

    @ViewBuilder
    /// `id` : identifiant stable des tests, indépendant du libellé affiché.
    func cell(id: String, title: String, value: String, unit: String, state: CellState, quality: Color?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(LocalizedStringKey(title))
                .font(SQFont.body(12, .bold, relativeTo: .caption))
                .tracking(12 * 0.12)
                .textCase(.uppercase)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("speedtest.metric.\(id).title")
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(SQFont.display(21, .bold, relativeTo: .title3))
                    .monospacedDigit()
                    .foregroundStyle(valueColor(value, state: state, quality: quality))
                    .contentTransition(.numericText())
                    .accessibilityIdentifier("speedtest.metric.\(id).value")
                Text(unit)
                    .font(SQFont.body(12, .semibold, relativeTo: .caption))
                    .foregroundStyle(SQColor.labelSecondary)
                    .accessibilityIdentifier("speedtest.metric.\(id).unit")
            }
            .lineLimit(1)
            .minimumScaleFactor(0.82)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, SQSpace.md)
        .padding(.horizontal, SQSpace.md)
        .sqCardBackground(cornerRadius: SQRadius.lg, elevation: .rest)
        // La valeur en cours de mesure est entourée d'encre, comme l'aiguille.
        .overlay {
            if state == .active {
                RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous)
                    .strokeBorder(SQColor.label, lineWidth: 1.5)
            }
        }
        .sqAnimation(.snappy(duration: 0.25), value: state)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("speedtest.metric.\(id)")
        // `title` est un littéral d'interface, `value` une mesure : seul le
        // premier — et le repli « non mesuré » — passent par le catalogue.
        .accessibilityLabel(
            Text(LocalizedStringKey(title)) + Text(" : ")
                + (value == "—" ? Text("non mesuré") + Text(" · \(unit)") : Text("\(value) \(unit)"))
        )
    }
}

// MARK: - Résultat épuré (piste A, commune avec Android et signalquest.fr/speedtest)

/// Ce que le résultat épuré affiche, lu dans le test enregistré : rien n'y est
/// lissé ni animé en chiffre, seuls les blocs apparaissent.
struct SpeedtestResultFigures {
    let result: SpeedtestRunResult

    /// En Auto, Cloudflare peut gagner le classement initial sans qu'aucun
    /// serveur n'ait échoué. Sinon les deux identifiants attestent la bascule,
    /// y compris entre deux POPs iPerf3.
    var usedFallbackServer: Bool {
        switch result.engineFallbackReason {
        case "auto_latency": return false
        case "librespeed_failed", "cloudflare_temporarily_unavailable", "dl_incomplete", "no_iperf_pop": return true
        default:
            guard let requested = result.requestedServerId, !requested.isEmpty,
                  let actual = result.downloadServerId, !actual.isEmpty else { return false }
            return requested != actual
        }
    }

    /// Latence affichée : le minimum depuis la méthodologie v6, sinon la valeur historique.
    var latencyMs: Double? { valid(result.primaryPingMs) }
    var latencyIsMinimum: Bool { (result.methodologyVersion ?? 0) >= 6 && result.pingMinMs != nil }

    /// Latence mesurée pendant la réception et pendant l'envoi, en valeurs totales
    /// comme sur l'image de partage (règle commune du 20/10) : la latence au repos
    /// est affichée à côté, et la note A–F dit la hausse sur le pire sens. Nil
    /// sans aucune mesure chargée.
    var underLoad: (receivingMs: Double?, sendingMs: Double?, grade: SQShareCardModel.Grade?)? {
        let receiving = valid(result.pingDlMs), sending = valid(result.pingUlMs)
        guard receiving != nil || sending != nil else { return nil }
        return (receiving, sending, SQShareCardBuilder.loadedLatency(for: result)?.grade)
    }

    /// Octets échangés par le test : ceux de la trace (réception + envoi), sinon
    /// le compteur de l'appareil pendant la mesure.
    func transferredBytes(deviceCount: Int?) -> Int64? {
        if let bytes = result.measurementTrace?.runTransferredBytes, bytes.download + bytes.upload > 0 {
            return bytes.download + bytes.upload
        }
        guard let deviceCount, deviceCount > 0 else { return nil }
        return Int64(deviceCount)
    }

    /// Octets et durée utile mesurés d'une phase (`download`, `upload`) de la trace.
    func measured(_ phase: String) -> (bytes: Int64, usefulSeconds: Double)? {
        guard let trace = result.measurementTrace?.phases.last(where: { $0.phase == phase }) else { return nil }
        let bytes = trace.finalMeasurement?.bytes ?? trace.measuredBytes
        let durationMs = trace.finalMeasurement?.durationMs ?? trace.usefulDurationMs
        guard bytes > 0, durationMs > 0 else { return nil }
        return (bytes, Double(durationMs) / 1_000)
    }

    var uploadMbps: Double? { valid(result.uploadAverageMbps).flatMap { $0 > 0 ? $0 : nil } }

    private func valid(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }
}

/// Apparition d'un bloc du résultat : il monte de 16 pt en 0,5 s, en décalé, une
/// fois par test. Rien en « Réduire les animations ».
private struct SpeedtestRise: ViewModifier {
    let shown: Bool
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 16)
            .animation(reduceMotion ? nil : .timingCurve(0.2, 0.7, 0.2, 1, duration: 0.5).delay(delay), value: shown)
    }
}

/// Bilan « Essentiel ». La moyenne et le pic viennent du résultat enregistré,
/// la courbe illustre uniquement les mesures disponibles sur le même transfert.
struct SpeedtestResultSummary: View {
    let result: SpeedtestRunResult
    let deviceBytes: Int?
    let typical: SpeedtestVerdictCard.Typical?
    let restartTitle: String
    let onRestart: () -> Void
    let onDetails: () -> Void
    var onShare: (() -> Void)? = nil
    var onSettings: (() -> Void)? = nil
    var settingsSummary: String = ""
    var saving: Bool = false
    var pending: Bool = false
    var compact: Bool = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var shown = false

    private var figures: SpeedtestResultFigures { SpeedtestResultFigures(result: result) }

    var body: some View {
        VStack(spacing: compact ? SQSpace.xs2 : SQSpace.xl) {
            context
            status
            average
                .modifier(SpeedtestRise(shown: shown, delay: 0))
            transfer
                .modifier(SpeedtestRise(shown: shown, delay: 0.04))
            metrics
                .modifier(SpeedtestRise(shown: shown, delay: 0.08))
            actions
                .modifier(SpeedtestRise(shown: shown, delay: 0.12))
            if let typical {
                Text("\(typical.operatorLabel) fait habituellement \(SQUnits.throughput(mbps: Double(typical.mbps))) ici.")
                    .font(SQFont.body(12, .medium, relativeTo: .caption))
                    .foregroundStyle(SQColor.labelSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .disabled(saving)
        .onAppear { shown = true }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(saving ? "speedtest.result.saving" : "speedtest.result")
    }

    private var context: some View {
        HStack(spacing: 8) {
            Image(systemName: result.connectionType == .cellular ? "cellularbars" : result.connectionType == .wifi ? "wifi" : "network")
                .foregroundStyle(SQColor.brandGreen)
                .accessibilityHidden(true)
            Text(verbatim: contextLine)
                .foregroundStyle(SQColor.labelSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(SQFont.body(14, .semibold, relativeTo: .footnote))
        .accessibilityElement(children: .combine)
    }

    private var contextLine: String {
        let network = result.networkShareDisplayName
        guard let server = (result.downloadServerName ?? result.serverName)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !server.isEmpty, server != network else { return network }
        let target = figures.usedFallbackServer ? String(localized: "Serveur de repli") + " · " + server : server
        return network + "  /  " + target
    }

    private var status: some View {
        HStack(spacing: 7) {
            if saving {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text("Enregistrement…")
            } else if pending {
                Image(systemName: "icloud.and.arrow.up").foregroundStyle(SQColor.warning).accessibilityHidden(true)
                Text("À synchroniser")
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(SQColor.brandGreen).accessibilityHidden(true)
                Text("Test enregistré")
            }
        }
        .font(SQFont.body(13, .semibold, relativeTo: .footnote))
        .foregroundStyle(SQColor.labelSecondary)
        .frame(minHeight: 22)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: result.createdAt.sqFormatted(date: .medium)))
        .accessibilityIdentifier(saving ? "speedtest.result.savingStatus" : pending ? "speedtest.result.pending" : "speedtest.result.saved")
    }

    private var average: some View {
        VStack(spacing: 0) {
            Text("Réception moyenne")
                .font(SQFont.body(15, .semibold, relativeTo: .subheadline))
            Text(verbatim: SQUnits.throughputValue(mbps: result.downloadAverageMbps))
                .font(SQFont.display(compact ? 60 : 80, .heavy, relativeTo: .largeTitle))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.42)
                .foregroundStyle(SQColor.label)
            Text(verbatim: SQUnits.throughputUnit(mbps: result.downloadAverageMbps))
                .font(SQFont.body(19, .semibold, relativeTo: .headline))
        }
        .foregroundStyle(SQColor.labelSecondary)
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
    }

    private var transfer: some View {
        let segments = figures.downloadSegments
        return VStack(spacing: compact ? SQSpace.xs : SQSpace.sm) {
            if !segments.isEmpty {
                SpeedtestResultCurve(segments: segments)
                    .frame(height: compact ? 40 : 58)
                    .accessibilityHidden(true)
            }
            Rectangle().fill(SQColor.separator).frame(height: 1)
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: SQSpace.xs))
                : AnyLayout(HStackLayout(spacing: SQSpace.sm))
            layout {
                if result.downloadMaxMbps.isFinite, result.downloadMaxMbps > 0 {
                    HStack(spacing: 6) {
                        Text("Pic")
                        Text(verbatim: SQUnits.throughput(mbps: result.downloadMaxMbps))
                    }
                    .accessibilityElement(children: .combine)
                }
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                if let bytes = figures.transferredBytes(deviceCount: deviceBytes) {
                    let amount = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                    Button(action: openDetails) {
                        Label(amount, systemImage: "arrow.up.arrow.down")
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .accessibilityLabel("Données")
                    .accessibilityValue(Text(verbatim: amount))
                    .accessibilityHint("Ouvre les détails du test")
                    .accessibilityIdentifier("speedtest.result.data")
                    if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                }
                if let duration = figures.measured("download")?.usefulSeconds {
                    let value = duration.formatted(.number.precision(.fractionLength(0...1)))
                    Text("\(value) s")
                }
            }
            .font(SQFont.body(13, .semibold, relativeTo: .footnote))
            .monospacedDigit()
            .foregroundStyle(SQColor.labelSecondary)
            .frame(minHeight: 28)
        }
    }

    private var steps: [SpeedtestRunSteps.Step] {
        [
            .init(id: 0, title: figures.latencyIsMinimum ? String(localized: "Latence min.") : String(localized: "Latence"),
                  value: figures.latencyMs.map(SQUnits.milliseconds), state: .done),
            .init(id: 1, title: String(localized: "Réception"),
                  value: SQUnits.throughput(mbps: result.downloadAverageMbps), state: .done),
            .init(id: 2, title: String(localized: "Envoi"),
                  value: figures.uploadMbps.map { SQUnits.throughput(mbps: $0) }, state: .done)
        ]
    }

    private var metrics: some View {
        VStack(spacing: SQSpace.sm) {
            Button(action: openDetails) {
                SpeedtestRunSteps(steps: steps)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityHint("Ouvre les détails du test")
            .accessibilityIdentifier("speedtest.result.latency")

            let items = stabilityMetrics
            if !items.isEmpty {
                Button(action: openDetails) {
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: items.joined(separator: "   ·   ")).fixedSize()
                        Text(verbatim: items.joined(separator: "\n")).multilineTextAlignment(.center)
                    }
                    .font(SQFont.body(13, .semibold, relativeTo: .footnote))
                    .monospacedDigit()
                    .foregroundStyle(SQColor.labelSecondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityHint("Ouvre les détails du test")
                .accessibilityIdentifier("speedtest.result.underLoad")
            }
        }
    }

    private var stabilityMetrics: [String] {
        var items: [String] = []
        if let jitter = result.jitterMs, jitter.isFinite, jitter >= 0 {
            items.append(String(localized: "Gigue") + " " + SQUnits.jitter(jitter))
        }
        if let load = figures.underLoad, let worst = [load.receivingMs, load.sendingMs].compactMap({ $0 }).max() {
            items.append(String(localized: "En charge") + " " + SQUnits.milliseconds(worst))
        }
        if let loss = result.packetLossPct, loss.isFinite, (0...100).contains(loss) {
            items.append(String(localized: "Pertes") + " " + SpeedtestDetailContent.packetLossText(loss, pings: nil))
        }
        return items
    }

    private func openDetails() {
        Haptics.selection()
        onDetails()
    }

    private var actions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize || dynamicTypeSize >= .xxLarge
            ? AnyLayout(VStackLayout(spacing: SQSpace.sm)) : AnyLayout(HStackLayout(spacing: SQSpace.sm))
        return layout {
            Button(action: onRestart) {
                Text(verbatim: restartTitle)
                    .font(SQFont.body(16, .bold, relativeTo: .subheadline))
                    .foregroundStyle(SQColor.onInk)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .sqGlassFill(SQColor.label, tint: SQColor.label, in: Capsule(style: .continuous), interactive: false)
                    .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityIdentifier("speedtest.start")
            HStack(spacing: SQSpace.sm) {
                Button(action: openDetails) {
                    Text("Détails")
                        .font(SQFont.body(14, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(SQColor.label)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .frame(minHeight: 50)
                        .sqGlassFill(SQColor.chip, in: Capsule(style: .continuous), interactive: false)
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityIdentifier("speedtest.result.details")

                if let onSettings {
                    Button(action: onSettings) {
                        SQIconButtonLabel(systemImage: "slider.horizontal.3")
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .accessibilityLabel(Text("Réglages du test") + Text(verbatim: ", " + settingsSummary))
                    .accessibilityIdentifier("speedtest.settings")
                }
                if let onShare {
                    SQIconButton("square.and.arrow.up", label: "Partager le résultat",
                                 identifier: "speedtest.share", action: onShare)
                }
            }
            .layoutPriority(1)
        }
    }
}

/// Les séries datées conservent leurs trous. Un ancien résultat sans trace
/// utilise uniquement ses fenêtres réellement mesurées, hors chauffe.
extension SpeedtestResultFigures {
    var downloadSegments: [[SpeedtestTimedRate]] {
        if let phase = result.measurementTrace?.phases.last(where: { $0.phase == "download" }) {
            return phase.curveSegments
        }
        let values = (result.downloadSeriesMbps ?? []).dropFirst(max(0, result.downloadGraceWindowCount ?? 0))
        guard values.count > 1, values.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return [] }
        return [values.enumerated().map { SpeedtestTimedRate(elapsedMs: Int64($0.offset), mbps: $0.element) }]
    }
}

private struct SpeedtestResultCurve: View {
    let segments: [[SpeedtestTimedRate]]

    var body: some View {
        Canvas { context, size in
            guard let start = segments.first?.first?.elapsedMs, let end = segments.last?.last?.elapsedMs, end > start,
                  let peak = segments.flatMap({ $0 }).map(\.mbps).max(), peak.isFinite, peak > 0 else { return }
            let ink = SQColor.brandGreen
            let bottom = size.height - 2
            for segment in segments {
                let points = segment.map { point in
                    CGPoint(x: size.width * Double(point.elapsedMs - start) / Double(end - start),
                            y: bottom - (bottom - 2) * point.mbps / peak)
                }
                guard let first = points.first, let last = points.last else { continue }
                let line = StabilityPlot.trace(points, through: size.width)
                var area = line
                area.addLine(to: CGPoint(x: last.x, y: bottom))
                area.addLine(to: CGPoint(x: first.x, y: bottom))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(Gradient(colors: [ink.opacity(0.20), ink.opacity(0)]),
                             startPoint: .zero, endPoint: CGPoint(x: 0, y: bottom)))
                context.stroke(line, with: .color(ink), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }
    }
}

/// Le dernier test, sous le GO : ouvre sa fiche.
struct SpeedtestLastTestCard: View {
    private let record: SpeedtestRecordLabel
    private let action: () -> Void

    init(result: SpeedtestRunResult, isPending: Bool = false, action: @escaping () -> Void) {
        record = SpeedtestRecordLabel(result: result, isPending: isPending)
        self.action = action
    }

    init(account: SocialShareableSpeedtest, action: @escaping () -> Void) {
        record = SpeedtestRecordLabel(account: account)
        self.action = action
    }

    var summary: String { record.summary }

    var body: some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            record.sqCardBackground()
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityHint(Text("Voir le détail du test"))
        .accessibilityIdentifier("speedtest.lastTest")
    }
}

/// La carte au repos et les lignes de l’historique partagent les mêmes mesures.
/// Un test du compte ne dispose que d’un résumé tant que sa fiche n’est pas ouverte.
struct SpeedtestRecordLabel: View {
    private let date: Date?
    private let network: String
    private let download: Double?
    private let upload: Double?
    private let latency: Double?
    private let isPending: Bool
    private let fromAccount: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(result: SpeedtestRunResult, isPending: Bool) {
        date = result.createdAt
        network = SpeedtestHistoryRow(result: result).subtitleLine
        download = result.downloadAverageMbps
        upload = result.uploadAverageMbps
        latency = result.primaryPingMs
        self.isPending = isPending
        fromAccount = false
    }

    init(account: SocialShareableSpeedtest) {
        date = account.displayedDate
        network = AccountSpeedtestRow(test: account).subtitleLine
        download = account.downloadAverageMbps
        upload = account.uploadSpeed
        latency = account.ping
        isPending = false
        fromAccount = true
    }

    private var context: String {
        [when, network].filter { !$0.isEmpty }.joined(separator: "   ·   ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm2) {
            HStack(spacing: SQSpace.sm) {
                if fromAccount {
                    Image(systemName: "icloud").accessibilityHidden(true)
                }
                Text(verbatim: context)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .font(SQFont.body(13, .semibold, relativeTo: .footnote))
            .foregroundStyle(SQColor.labelSecondary)
            let stacked = dynamicTypeSize >= .xxLarge
            let layout = stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.sm))
                : AnyLayout(HStackLayout(spacing: SQSpace.xs))
            layout {
                rate(download, symbol: "arrow.down")
                if let upload, upload.isFinite, upload > 0 {
                    if !stacked { Spacer(minLength: 0) }
                    rate(upload, symbol: "arrow.up")
                }
                if let latency, latency.isFinite, latency >= 0 {
                    if !stacked { Spacer(minLength: 0) }
                    Text(verbatim: SQUnits.milliseconds(latency))
                }
            }
            .font(SQFont.display(17, .bold, relativeTo: .headline))
            .monospacedDigit()
            .foregroundStyle(SQColor.label)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            if isPending {
                Text("À envoyer")
                    .font(SQFont.body(12, .semibold, relativeTo: .caption))
                    .foregroundStyle(SQColor.warning)
                    .accessibilityIdentifier("speedtest.history.pending")
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [context, fromAccount ? String(localized: "Sur ton compte") : "",
                                             isPending ? String(localized: "À envoyer") : ""]
                                .filter { !$0.isEmpty }.joined(separator: ", ")))
        .accessibilityValue(Text(verbatim: summary))
    }

    private func rate(_ mbps: Double?, symbol: String) -> some View {
        HStack(spacing: SQSpace.xs) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(SQColor.brandRed)
            Text(verbatim: formattedRate(mbps))
        }
    }

    private func formattedRate(_ value: Double?) -> String {
        guard let value, value.isFinite, value > 0 else { return "—" }
        return SQUnits.throughput(mbps: value)
    }

    private var when: String {
        guard let date else { return "" }
        let calendar = Calendar.current
        let time = date.sqFormatted(date: .none)
        if calendar.isDateInToday(date) { return String(localized: "Aujourd’hui") + ", " + time }
        if calendar.isDateInYesterday(date) { return String(localized: "Hier") + ", " + time }
        return date.sqFormatted(date: .short)
    }

    var summary: String {
        var text = "↓\u{00A0}\(formattedRate(download))"
        if let upload, upload.isFinite, upload > 0 {
            text += " · ↑\u{00A0}\(formattedRate(upload))"
        }
        if let latency, latency.isFinite, latency >= 0 {
            text += " · \(SQUnits.milliseconds(latency).replacingOccurrences(of: " ", with: "\u{00A0}"))"
        }
        return text
    }
}
