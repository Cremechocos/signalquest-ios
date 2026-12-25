import SwiftUI

/// Même lecture dans le fil, la fiche restreinte et l’aperçu de rédaction.
/// Le résultat et ses unités sont disponibles avant toute lecture de la courbe.
struct FeedSpeedReceipt: View {
    private let download: Double?
    private let upload: Double?
    private let latency: Double?
    private let peak: Double?
    private let carrier: String?
    private let technology: String?
    private let roamingNote: String?
    private let points: Int?
    private let composing: Bool
    private let opensDetail: Bool
    private let testID: String?

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.feedSpeedTraceReader) private var reader
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var visible = false
    @State private var displayed: (request: FeedSpeedTraceReader.Request, trace: FeedSpeedTrace?)?

    init(signal: SocialSignalSummary, testID: String? = nil, points: Int? = nil, opensDetail: Bool = false) {
        download = signal.downloadMbps
        upload = signal.uploadMbps
        latency = signal.pingMs
        peak = signal.maxDownloadMbps
        carrier = signal.displayOperator
        technology = signal.technology
        roamingNote = signal.roamingNote
        self.testID = testID
        self.points = points
        self.opensDetail = opensDetail
        composing = false
    }

    init(test: SocialShareableSpeedtest) {
        download = test.averageSpeed ?? test.downloadSpeed
        upload = test.uploadSpeed
        latency = test.ping
        peak = nil
        let roams = test.operatorDisplay?.roamsWithoutNetwork == true
        carrier = roams ? test.operatorDisplay?.brand
            : SpeedtestAccountHistory.operatorLabel(display: test.operatorDisplay, raw: test.mobileOperator)
        technology = test.networkType
        roamingNote = roams ? String(localized: "itinérance") : nil
        testID = test.id
        points = nil
        opensDetail = false
        composing = true
    }

    private var measuredPeak: Double? {
        guard let peak, let download, peak.isFinite, peak > download, download > 0 else { return nil }
        return peak
    }

    private var allowsRead: Bool {
        if #available(iOS 18, *), opensDetail { return visible }
        return true
    }

    var body: some View {
        let request = FeedSpeedTraceReader.Request(testID)
        let trace = displayed?.request == request ? displayed?.trace : nil
        // Lecture finie, sans courbe (ancien test) : en grand texte, la place réservée serait un vide.
        let readWithoutTrace = displayed != nil && displayed?.request == request && trace == nil
        let stacked = typeSize >= .xxLarge
        // Une courbe est possible dès qu'une lecture est branchée : sa place est
        // réservée dès le départ, la carte ne change plus de hauteur à l'arrivée.
        let curvePossible = request != nil && reader != nil
        let curveHeight: CGFloat = stacked || widthClass == .regular ? 64 : 50
        // Sans lecture possible (aperçu, ancienne mesure), la pointe ou l’envoi
        // passe à droite sans laisser une zone de graphique vide.
        let showSide = !curvePossible && !stacked && (download ?? 0) > 0
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            network
            if let download, download.isFinite, download > 0 {
                let layout = stacked
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.sm))
                    : AnyLayout(HStackLayout(spacing: SQSpace.md))
                layout {
                    HomeFigure.rate(download, large: true)
                        .accessibilityLabel("Réception")
                        .accessibilityValue(Text(verbatim: SQUnits.throughput(mbps: download)))
                        .accessibilityIdentifier("feed.speed.download")
                        .layoutPriority(1)
                    if let trace {
                        FeedSpeedCurve(trace: trace)
                            .frame(minWidth: 76, maxWidth: .infinity)
                            .frame(height: curveHeight)
                    } else if curvePossible, !(stacked && readWithoutTrace) {
                        Color.clear
                            .frame(minWidth: 76, maxWidth: .infinity)
                            .frame(height: curveHeight)
                            .accessibilityHidden(true)
                    } else if showSide {
                        if let measuredPeak {
                            secondaryRate("Pointe", measuredPeak)
                        } else if let upload, upload.isFinite, upload > 0 {
                            secondaryRate("Envoi", upload)
                        }
                    }
                }
            } else {
                Text("Résultat indisponible")
                    .font(SQType.callout(.semibold))
            }
            FlowRow(spacing: SQSpace.md) {
                if let upload, upload.isFinite, upload > 0, !showSide || measuredPeak != nil {
                    metric("Envoi", "arrow.up", SQUnits.throughput(mbps: upload))
                }
                if let latency, latency.isFinite, latency > 0, Int(exactly: latency.rounded()) != nil {
                    metric("Latence", "waveform.path.ecg", SQUnits.milliseconds(latency))
                }
                if let measuredPeak, !showSide {
                    metric("Pointe", "arrow.up.to.line", SQUnits.throughput(mbps: measuredPeak))
                }
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.md2)
        .foregroundStyle(SQColor.label)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqCardBackground(cornerRadius: SQRadius.lg)
        .contentShape(Rectangle())
        .background {
            if #available(iOS 18, *), opensDetail, request != nil {
                // Une pile paresseuse peut préparer plusieurs éléments hors champ.
                Color.clear.onScrollVisibilityChange(threshold: 0.15) { visible = $0 }
            }
        }
        .task(id: allowsRead ? request : nil) {
            guard let request, let reader else { displayed = nil; return }
            guard allowsRead else { return }
            guard displayed?.request != request else { return }
            displayed = nil
            // Ne pas demander le détail de chaque cellule lors d’un balayage.
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            let trace = await reader.read(request)
            guard !Task.isCancelled, request.isCurrent else { return }
            displayed = (request, trace)
        }
    }

    private func secondaryRate(_ label: LocalizedStringKey, _ rate: Double) -> some View {
        VStack(alignment: .trailing, spacing: SQSpace.xxs) {
            Text(label)
                .font(SQType.caption(.semibold))
                .foregroundStyle(SQColor.labelSecondary)
            Text(verbatim: SQUnits.throughput(mbps: rate))
                .font(SQType.callout(.bold)).monospacedDigit()
                .foregroundStyle(SQColor.label)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(minWidth: 84, maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }

    private var network: some View {
        HStack(spacing: SQSpace.sm) {
            if let carrier, !carrier.isEmpty {
                Capsule().fill(SQBrand.operatorColor(carrier))
                    .frame(width: 4, height: 16)
                    .accessibilityHidden(true)
            }
            let line = FeedNetworkLine(operator: carrier.map(SQBrand.operatorDisplayLabel),
                                       technology: technology,
                                       detail: roamingNote,
                                       neutral: true)
            if line.isEmpty {
                Label("Test de débit", systemImage: "speedometer")
                    .font(SQType.callout(.semibold))
            } else { line }
            Spacer(minLength: SQSpace.xs)
            if let points {
                SQEditorialTag(text: String(localized: "+\(points) pts"), color: SQColor.success)
                    .accessibilityLabel(String(localized: "\(points) points gagnés"))
            }
            if opensDetail {
                Image(systemName: "chevron.right")
                    .font(SQType.caption(.bold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.trailing, composing ? SQSpace.xxxl : 0)
    }

    private func metric(_ label: LocalizedStringKey, _ symbol: String, _ value: String) -> some View {
        HStack(spacing: SQSpace.xs) {
            Image(systemName: symbol).foregroundStyle(SQColor.labelSecondary)
            Text(verbatim: value).monospacedDigit()
        }
        .font(SQType.subhead(.semibold))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(verbatim: value))
    }
}
