import SwiftUI

/// La série est celle des réponses au repos. Chaque colonne du tracé correspond
/// à une réponse reçue, jamais à une tentative perdue ou à la sonde de chauffe.
struct SpeedtestStabilityView: View {
    let progress: SpeedtestLiveProgress
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale

    private var samples: [SpeedtestPingSample] { progress.pingSamples }
    private var latest: SpeedtestPingSample? { samples.last }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                HStack(spacing: 24) {
                    metric(ping: true, number: latest.map { $0.pingMs.rounded().formatted(.number.grouping(.never)) })
                    metric(ping: false, number: latest?.jitterMs.map { SQUnits.jitterValue($0, locale: locale) })
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 22)

                if samples.isEmpty {
                    HStack(spacing: 10) {
                        if !reduceMotion { ProgressView().accessibilityHidden(true) }
                        Text(verbatim: progress.displayTitle)
                            .font(SQFont.body(17, .semibold))
                            .foregroundStyle(SQColor.labelSecondary)
                            .accessibilityIdentifier("speedtest.phase")
                    }
                    .frame(height: 176)
                } else {
                    StabilityPlot(samples: samples, target: progress.pingSampleTarget)
                        .frame(height: 176)
                        .accessibilityHidden(true)
                }

                HStack(spacing: 8) {
                    Text("Minimum")
                    Text(verbatim: latest.map { SQUnits.milliseconds($0.minimumMs) } ?? "—")
                        .foregroundStyle(SQColor.label)
                    Spacer(minLength: 4)
                    Text("\(samples.count) réponse")
                }
                .font(SQFont.body(14, .semibold))
                .monospacedDigit()
                .foregroundStyle(SQColor.labelSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.leading, 6)
                .padding(.trailing, 10)
                .padding(.top, 12)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("speedtest.stability.summary")
            }
            .padding(.horizontal, 34)
            .frame(width: 428, height: 404)
            .scaleEffect(proxy.size.width / 428, anchor: .topLeading)
        }
        .aspectRatio(428.0 / 404, contentMode: .fit)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func metric(ping: Bool, number: String?) -> some View {
        let color = ping ? SQColor.brandGreen : SQColor.brandRed
        let title = ping ? String(localized: "Ping") : String(localized: "Gigue")
        let label = ping ? SpeedtestPhase.ping.displayTitle : title
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: ping ? 5 : 2)
                    .fill(color)
                    .frame(width: 10, height: 10)
                Text(verbatim: title)
                    .font(SQFont.body(17, .semibold))
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(verbatim: number ?? "—")
                    .font(SQFont.displayFixed(64, .bold))
                    .monospacedDigit()
                    .foregroundStyle(number == nil ? SQColor.labelSecondary : color)
                    .minimumScaleFactor(0.38)
                Text(verbatim: "ms")
                    .font(SQFont.body(17, .semibold))
                    .fixedSize()
            }
            .lineLimit(1)
            .frame(height: 80)
        }
        .foregroundStyle(SQColor.labelSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: number.map { "\(label), \($0) ms" } ?? "\(title), —"))
        .accessibilityIdentifier(ping && latest != nil ? "speedtest.phase" : "speedtest.stability.\(ping ? "ping" : "jitter")")
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// Les deux séries utilisent la même échelle, avec une origine à zéro.
/// Le maximum ne redescend jamais pendant une série.
struct StabilityPlot: View {
    let samples: [SpeedtestPingSample]
    let target: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func ceiling(_ samples: [SpeedtestPingSample]) -> Double {
        let peak = samples.map(\.pingMs).max() ?? 0
        let magnitude = pow(10, floor(log10(max(peak, 1))))
        let multiple = [1.0, 2, 5, 10].first { $0 * magnitude >= peak } ?? 10
        return max(4, multiple * magnitude)
    }

    var body: some View {
        let ceiling = Self.ceiling(samples)
        let slots = max(2, target, samples.count)
        HStack(spacing: 0) {
            VStack(alignment: .trailing, spacing: 0) {
                Text(verbatim: ceiling.formatted())
                Spacer()
                Text(verbatim: (ceiling / 2).formatted())
                Spacer()
                Text(verbatim: "0")
            }
            .font(SQFont.body(12, .semibold))
            .dynamicTypeSize(.large)
            .monospacedDigit()
            .foregroundStyle(SQColor.labelSecondary)
            .padding(.vertical, 1)
            .frame(width: 38, alignment: .trailing)
            .minimumScaleFactor(0.65)
            .lineLimit(1)

            StabilityLines(samples: samples, slots: slots, ceiling: ceiling, cursor: Double(samples.count - 1))
                // Les échos ICMP peuvent se suivre à 120 ms d’intervalle.
                .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: samples.count)
        }
    }
}

private struct StabilityLines: View, Animatable {
    let samples: [SpeedtestPingSample]
    let slots: Int
    let ceiling: Double
    nonisolated var cursor: Double

    // Seule l’abscisse avance. L’ordonnée doit toujours correspondre aux graduations.
    nonisolated var animatableData: Double {
        get { cursor }
        set { cursor = newValue }
    }

    var body: some View {
        Canvas { context, size in
            // Laisser les halos des deux extrémités à l’intérieur du Canvas.
            let inset: CGFloat = 9
            let width = max(0, size.width - 2 * inset)
            context.translateBy(x: inset, y: inset)
            let dx = width / CGFloat(slots - 1)
            let end = max(0, min(cursor, Double(samples.count - 1))) * dx
            let baseline = max(0, size.height - 2 * inset)
            let guide = SQColor.labelSecondary.opacity(0.4)
            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: baseline))
            axis.addLine(to: CGPoint(x: width, y: baseline))
            context.stroke(axis, with: .color(SQColor.separator))
            for i in 0..<slots {
                let tick = CGRect(x: CGFloat(i) * dx - 1.6, y: baseline - 1.6, width: 3.2, height: 3.2)
                context.fill(Path(ellipseIn: tick), with: .color(guide))
            }
            var marker = Path()
            marker.move(to: CGPoint(x: end, y: 0))
            marker.addLine(to: CGPoint(x: end, y: baseline))
            context.stroke(marker, with: .color(guide), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))

            func drawLine(ping: Bool, color: Color) {
                let points = samples.enumerated().compactMap { i, sample -> CGPoint? in
                    guard let ms = ping ? sample.pingMs : sample.jitterMs else { return nil }
                    return CGPoint(x: CGFloat(i) * dx, y: baseline * (1 - min(1, ms / ceiling)))
                }
                guard let first = points.first, let last = points.last else { return }
                var line = Path()
                line.move(to: first)
                for (a, b) in zip(points, points.dropFirst()) {
                    // Les contrôles restent entre les deux mesures, sans pic inventé.
                    line.addCurve(to: b, control1: CGPoint(x: a.x + dx * 0.38, y: a.y),
                                  control2: CGPoint(x: b.x - dx * 0.38, y: b.y))
                }
                var fill = line
                fill.addLine(to: CGPoint(x: last.x, y: baseline))
                fill.addLine(to: CGPoint(x: first.x, y: baseline))
                fill.closeSubpath()
                var layer = context
                layer.clip(to: Path(CGRect(x: -3, y: -3, width: end + 4, height: baseline + 6)))
                let top = points.map(\.y).min() ?? 0
                layer.fill(fill, with: .linearGradient(Gradient(colors: [color.opacity(0.20), color.opacity(0.015)]),
                           startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: baseline + 1)))
                layer.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
                for point in points where point.x <= end + 0.01 {
                    let current = point == last
                    let side: CGFloat = current ? 9 : 5
                    func symbol(_ size: CGFloat) -> Path {
                        let rect = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
                        return ping ? Path(ellipseIn: rect) : Path(roundedRect: rect, cornerRadius: size * 0.22)
                    }
                    if current { context.fill(symbol(18), with: .color(color.opacity(0.17))) }
                    context.fill(symbol(side), with: .color(current ? color : SQColor.bg))
                    context.stroke(symbol(side), with: .color(color), lineWidth: 1.5)
                }
            }
            drawLine(ping: true, color: SQColor.brandGreen)
            drawLine(ping: false, color: SQColor.brandRed)
        }
    }
}
