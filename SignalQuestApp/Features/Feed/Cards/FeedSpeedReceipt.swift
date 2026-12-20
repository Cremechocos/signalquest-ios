import SwiftUI

/// La publication fournit un résultat, sans série temporelle. Le repère animé
/// suit les six paliers de débit de la carte, sur la même échelle logarithmique.
struct FeedSpeedReceipt: View {
    private let download: Double?
    private let upload: Double?
    private let latency: Double?
    private let peak: Double?
    private let carrier: String?
    private let technology: String?
    private let roamingSIM: String?
    private let composing: Bool

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(signal: SocialSignalSummary) {
        download = signal.downloadMbps
        upload = signal.uploadMbps
        latency = signal.pingMs
        peak = signal.maxDownloadMbps
        carrier = signal.servingOperator ?? signal.operator
        technology = signal.technology
        roamingSIM = signal.isRoaming == true ? signal.simOperator : nil
        composing = false
    }

    init(test: SocialShareableSpeedtest) {
        download = test.averageSpeed ?? test.downloadSpeed
        upload = test.uploadSpeed
        latency = test.ping
        peak = nil
        carrier = SpeedtestAccountHistory.operatorLabel(display: test.operatorDisplay, raw: test.mobileOperator)
        technology = test.networkType
        roamingSIM = nil
        composing = true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            HStack(spacing: SQSpace.sm) {
                if let carrier, !carrier.isEmpty {
                    Capsule().fill(SQBrand.operatorColor(carrier))
                        .frame(width: 4, height: 17)
                        .accessibilityHidden(true)
                }
                let line = FeedNetworkLine(operator: carrier.map(SQBrand.operatorDisplayLabel),
                                           technology: technology,
                                           detail: roamingSIM.map { String(localized: "SIM \($0)") })
                if line.isEmpty {
                    Label("Test de débit", systemImage: "speedometer")
                        .font(SQType.callout(.semibold))
                } else { line }
                Spacer(minLength: SQSpace.sm)
                if !composing {
                    Image(systemName: "chevron.right")
                        .font(SQType.caption(.bold))
                        .foregroundStyle(SQColor.labelSecondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.trailing, composing ? SQSpace.xxxl : 0)

            if let download, download.isFinite, download > 0 {
                let layout = typeSize >= .xLarge
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.sm))
                    : AnyLayout(HStackLayout(spacing: SQSpace.md))
                layout {
                    HomeFigure.rate(download, large: true)
                        .accessibilityLabel("Réception")
                        .accessibilityValue(Text(verbatim: SQUnits.throughput(mbps: download)))
                        .accessibilityIdentifier("feed.speed.download")
                        .layoutPriority(1)
                    FeedSpeedScale(mbps: download, compact: typeSize < .xLarge, animated: !reduceMotion)
                        .frame(minWidth: 110)
                }
            } else {
                Text("Résultat indisponible")
                    .font(SQType.callout(.semibold))
            }
            FlowRow(spacing: SQSpace.md) {
                if let upload, upload.isFinite, upload > 0 {
                    metric("Envoi", "arrow.up", SQUnits.throughput(mbps: upload))
                }
                if let latency, latency.isFinite, latency > 0, Int(exactly: latency.rounded()) != nil {
                    metric("Latence", "waveform.path.ecg", SQUnits.milliseconds(latency))
                }
                if let peak, let download, peak.isFinite, peak > download, download > 0 {
                    metric("Pointe", "arrow.up.to.line", SQUnits.throughput(mbps: peak))
                }
            }
        }
        .padding(SQSpace.lg)
        .foregroundStyle(SQColor.label)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqCardBackground(cornerRadius: SQRadius.lg)
        .contentShape(Rectangle())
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
