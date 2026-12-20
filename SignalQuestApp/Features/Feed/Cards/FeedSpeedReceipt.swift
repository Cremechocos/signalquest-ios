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
                    if typeSize < .xLarge {
                        FeedSpeedMeter(mbps: download)
                            .frame(minWidth: 100, maxWidth: .infinity)
                    } else {
                        FeedSpeedScale(mbps: download, animated: !reduceMotion)
                    }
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

/// Un repère de position et non une courbe temporelle. Les graduations et la couleur
/// du dernier trait suivent le contrat de débit utilisé sur la carte.
private struct FeedSpeedMeter: View {
    let mbps: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false

    var body: some View {
        let position = FeedSpeedScale.position(mbps: mbps)
        let active = SQQualityScale.Throughput(mbps: mbps)
        return VStack(spacing: SQSpace.xs) {
            GeometryReader { proxy in
                let height = proxy.size.height
                let width = proxy.size.width
                let amount = CGFloat(entered || reduceMotion ? position : 0)
                MeterBars()
                    .fill(SQColor.fill)
                    .overlay(alignment: .leading) {
                        MeterBars().fill(SQColor.brandRed)
                            .mask(alignment: .leading) { Rectangle().frame(width: width * amount) }
                    }
                Capsule().fill(active.color)
                    .overlay(Capsule().strokeBorder(SQColor.label, lineWidth: 1))
                    .frame(width: 5, height: height)
                    .offset(x: max(0, width - 5) * amount)
            }
            .frame(height: 28)
            .sqAnimation(SQMotion.smooth, value: entered)
            GeometryReader { proxy in
                ForEach([10, 100, 1_000], id: \.self) { value in
                    Text(value, format: .number)
                        .font(SQType.micro).monospacedDigit()
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize()
                        .position(x: proxy.size.width * FeedSpeedScale.position(mbps: Double(value)), y: 7)
                }
            }
            .frame(height: 15)
        }
        .onAppear { entered = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Échelle de débit")
        .accessibilityValue(Text(active.label))
        .accessibilityIdentifier("feed.speed.scale")
    }

    private struct MeterBars: Shape {
        func path(in rect: CGRect) -> Path {
            let count = max(10, Int(rect.width / 6))
            let stride = rect.width / CGFloat(count)
            var path = Path()
            for index in 0..<count {
                let height = rect.height * (0.18 + 0.8 * CGFloat(index) / CGFloat(count))
                let x = rect.minX + CGFloat(index) * stride
                path.addRoundedRect(in: CGRect(x: x, y: rect.maxY - height, width: stride * 0.58, height: height),
                                    cornerSize: CGSize(width: 2, height: 2))
            }
            return path
        }
    }
}
