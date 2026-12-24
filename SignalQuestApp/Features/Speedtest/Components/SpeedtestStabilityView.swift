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
            let compact = proxy.size.height < 330
            VStack(spacing: 0) {
                HStack(spacing: SQSpace.xxl) {
                    metric(ping: true, compact: compact, number: latest.map { $0.pingMs.rounded().formatted(.number.grouping(.never)) })
                    metric(ping: false, compact: compact, number: latest?.jitterMs.map { SQUnits.jitterValue($0, locale: locale) })
                }
                .padding(.horizontal, SQSpace.lg)
                .padding(.bottom, compact ? SQSpace.md : SQSpace.xl)

                if samples.isEmpty && progress.pingTimeouts.isEmpty {
                    HStack(spacing: 10) {
                        if !reduceMotion { ProgressView().accessibilityHidden(true) }
                        Text(verbatim: progress.displayTitle)
                            .font(SQFont.body(17, .semibold))
                            .foregroundStyle(SQColor.labelSecondary)
                            .accessibilityIdentifier("speedtest.phase")
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    StabilityPlot(samples: samples, target: progress.pingSampleTarget,
                                  protocolName: progress.pingProtocol, timeouts: progress.pingTimeouts,
                                  finished: progress.phase == .download)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityHidden(true)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        idleLabel
                        Spacer(minLength: 4)
                        Text("\(samples.count) réponse")
                        unanswered
                    }
                    HStack(spacing: 6) {
                        idleLabel
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("\(samples.count) réponse")
                            unanswered
                        }
                    }
                    .minimumScaleFactor(0.75)
                }
                .font(SQFont.body(14, .semibold))
                .monospacedDigit()
                .foregroundStyle(SQColor.labelSecondary)
                .lineLimit(1)
                .padding(.horizontal, SQSpace.lg)
                .padding(.top, compact ? SQSpace.sm : SQSpace.md)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("speedtest.stability.summary")
            }
            .padding(.top, compact ? SQSpace.sm : SQSpace.xl)
            .padding(.bottom, compact ? SQSpace.md : SQSpace.xxl)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    // La valeur minimale figure déjà dans la première colonne sous le tracé.
    private var idleLabel: some View {
        let method = progress.pingProtocol.map { " · " + $0 } ?? ""
        return (Text("Latence à vide") + Text(verbatim: method))
            .accessibilityLabel(Text("Minimum") + Text(verbatim: " " + (latest.map { SQUnits.milliseconds($0.minimumMs) } ?? "—") + method))
    }

    @ViewBuilder private var unanswered: some View {
        if !progress.pingTimeouts.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: "xmark.circle.fill").accessibilityHidden(true)
                Text("\(progress.pingTimeouts.count) sans réponse")
            }
            .foregroundStyle(SQColor.warningInk)
        }
    }

    private func metric(ping: Bool, compact: Bool, number: String?) -> some View {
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
                    .font(SQFont.displayFixed(compact ? 54 : 64, .bold))
                    .monospacedDigit()
                    .foregroundStyle(number == nil ? SQColor.labelSecondary : color)
                    .minimumScaleFactor(0.38)
                Text(verbatim: "ms")
                    .font(SQFont.body(17, .semibold))
                    .fixedSize()
            }
            .lineLimit(1)
            .frame(height: compact ? 66 : 80)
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
    let protocolName: String?
    var timeouts: [TimeInterval] = []
    var finished = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func ceiling(_ samples: [SpeedtestPingSample]) -> Double {
        let peak = samples.map(\.pingMs).max() ?? 0
        let magnitude = pow(10, floor(log10(max(peak, 1))))
        let multiple = [1.0, 2, 5, 10].first { $0 * magnitude >= peak } ?? 10
        return max(4, multiple * magnitude)
    }

    /// Interpolation cubique monotone. Une pente commune relie deux segments
    /// de même direction. Elle s'annule aux extrema pour préserver chaque pic.
    nonisolated static func trace(_ points: [CGPoint], through end: CGFloat) -> Path {
        var path = Path()
        guard let first = points.first, first.x <= end else { return path }
        path.move(to: first)

        func slope(_ i: Int) -> CGFloat {
            guard i > 0, i + 1 < points.count else { return 0 }
            let a = points[i - 1], b = points[i], c = points[i + 1]
            guard a.x < b.x, b.x < c.x else { return 0 }
            let left = (b.y - a.y) / (b.x - a.x)
            let right = (c.y - b.y) / (c.x - b.x)
            guard left * right > 0 else { return 0 }
            // Faire évoluer la tangente avec le nouveau segment, sans saut.
            let u = min(1, max(0, (end - b.x) / (c.x - b.x)))
            return (2 * left * right / (left + right)) * u * u * (3 - 2 * u)
        }

        for i in points.indices.dropFirst() {
            let a = points[i - 1], b = points[i]
            guard a.x < end, b.x > a.x else { break }
            let dx = b.x - a.x
            let t = min(1, (end - a.x) / dx)
            // Subdivision de De Casteljau jusqu'à l'abscisse visible.
            func mix(_ p: CGFloat, _ q: CGFloat) -> CGFloat { p + (q - p) * t }
            let p = a.y + slope(i - 1) * dx / 3
            let q = b.y - slope(i) * dx / 3
            let y1 = mix(a.y, p)
            let mid = mix(p, q)
            let y2 = mix(y1, mid)
            let y3 = mix(y2, mix(mid, mix(q, b.y)))
            let width = dx * t
            path.addCurve(to: CGPoint(x: a.x + width, y: y3),
                          control1: CGPoint(x: a.x + width / 3, y: y1),
                          control2: CGPoint(x: a.x + 2 * width / 3, y: y2))
        }
        return path
    }

    /// L’axe suit les départs observés. Les ouvertures TCP peuvent être bien
    /// plus rapprochées que les sondes ICMP. Réserver la place des seuls
    /// relevés restants, puis ajuster le dernier point au bord droit.
    nonisolated static func timeSpan(last: TimeInterval, count: Int, target: Int, finished: Bool) -> TimeInterval {
        guard count > 1, last.isFinite, last > 0 else { return SpeedtestIdlePingWindow.interval }
        if finished || count >= target { return last }
        return last * Double(target - 1) / Double(count - 1)
    }

    var body: some View {
        let interval = SpeedtestIdlePingWindow.interval
        let first = min(samples.first?.sentAt ?? .infinity, timeouts.first ?? .infinity)
        let times = samples.enumerated().map { index, sample -> TimeInterval in
            if let sent = sample.sentAt { return max(0, sent - first) }
            return Double(index) * interval
        }
        let misses = timeouts.map { $0 - first }
        let end = max(times.last ?? 0, misses.last ?? 0)
        let count = times.count + misses.count
        let span = Self.timeSpan(last: end, count: count, target: target, finished: finished)
        StabilityLines(samples: samples, times: times, misses: misses, span: span,
                       ceiling: Self.ceiling(samples), cursor: end)
            .animation(reduceMotion ? nil : .linear(duration: min(interval, span / Double(max(1, target - 1)))),
                       value: count)
            .id(protocolName)
    }
}

private struct StabilityLines: View, Animatable {
    let samples: [SpeedtestPingSample]
    let times: [TimeInterval]
    let misses: [TimeInterval]
    nonisolated var span: TimeInterval
    nonisolated var ceiling: Double
    nonisolated var cursor: Double

    // Les deux séries changent d'échelle ensemble, sans déplacer les chiffres.
    nonisolated var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { .init(cursor, .init(span, ceiling)) }
        set { (cursor, span, ceiling) = (newValue.first, newValue.second.first, newValue.second.second) }
    }

    var body: some View {
        Canvas { context, size in
            // Aligner les centres des extrémités sur les marges du contenu.
            // Les halos et les valeurs nulles restent entièrement visibles.
            let width = max(0, size.width - 2 * SQSpace.lg)
            let baseline = max(0, size.height - 18)
            context.translateBy(x: SQSpace.lg, y: 9)
            let scale = width / max(0.000_001, span, cursor)
            let end = max(0, cursor) * scale

            func drawSegment(_ points: [CGPoint], ping: Bool, color: Color, active: Bool) {
                guard let first = points.first, end >= first.x else { return }
                let line = StabilityPlot.trace(points, through: end)
                guard let tip = line.currentPoint else { return }
                var fill = line
                fill.addLine(to: CGPoint(x: tip.x, y: baseline))
                fill.addLine(to: CGPoint(x: first.x, y: baseline))
                fill.closeSubpath()
                let top = points.map(\.y).min() ?? 0
                context.fill(fill, with: .linearGradient(Gradient(colors: [color.opacity(0.20), color.opacity(0.015)]),
                             startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: baseline + 1)))
                context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))

                func symbol(at point: CGPoint, size: CGFloat) -> Path {
                    let rect = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
                    return ping ? Path(ellipseIn: rect) : Path(roundedRect: rect, cornerRadius: size * 0.22)
                }
                // Le trait suffit. Seuls une mesure isolée et le bout du
                // tracé encore actif ont un repère discret, sans halo.
                if active || points.count == 1 {
                    context.fill(symbol(at: tip, size: points.count == 1 ? 5.6 : 4.1), with: .color(color))
                }
            }

            // Une expiration interrompt les deux tracés. Garder la zone vide
            // entre la dernière réponse et la reprise, y compris sous le trait.
            func drawLine(ping: Bool, color: Color) {
                var points: [CGPoint] = []
                var loss = 0
                for (i, sample) in samples.enumerated() {
                    while loss < misses.count, misses[loss] < times[i] {
                        drawSegment(points, ping: ping, color: color, active: false)
                        points.removeAll(keepingCapacity: true)
                        loss += 1
                    }
                    guard let ms = ping ? sample.pingMs : sample.jitterMs else { continue }
                    points.append(CGPoint(x: times[i] * scale, y: baseline * (1 - min(1, ms / ceiling))))
                }
                drawSegment(points, ping: ping, color: color, active: loss == misses.count)
            }
            drawLine(ping: true, color: SQColor.brandGreen)
            drawLine(ping: false, color: SQColor.brandRed)
            for miss in misses {
                let x = miss * scale
                let y = baseline - 1
                let halo = Path(ellipseIn: CGRect(x: x - 8, y: y - 8, width: 16, height: 16))
                context.fill(halo, with: .color(SQColor.warning.opacity(0.16)))
                var cross = Path()
                cross.move(to: CGPoint(x: x - 3.2, y: y - 3.2))
                cross.addLine(to: CGPoint(x: x + 3.2, y: y + 3.2))
                cross.move(to: CGPoint(x: x - 3.2, y: y + 3.2))
                cross.addLine(to: CGPoint(x: x + 3.2, y: y - 3.2))
                context.stroke(cross, with: .color(SQColor.warning), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }
    }
}

/// Le temps avance pendant l'attente, sans jamais prolonger la mesure.
struct SpeedtestIdleTimer: View {
    let start: TimeInterval
    let end: TimeInterval?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.1 : 1.0 / 30, paused: end != nil)) { _ in
            let duration = SpeedtestIdlePingWindow.duration
            let elapsed = min(duration, max(0, (end ?? ProcessInfo.processInfo.systemUptime) - start))
            let time = elapsed.formatted(.number.precision(.fractionLength(1)))
            VStack(spacing: 6) {
                Text("\(time) s")
                    .monospacedDigit()
                    .font(SQFont.body(14, .semibold))
                ProgressView(value: elapsed, total: duration)
                    .tint(SQColor.label)
            }
            .frame(width: 110)
            .foregroundStyle(SQColor.label)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Latence à vide")
            .accessibilityValue(Text("\(time) s"))
            .accessibilityIdentifier("speedtest.pingElapsed")
            .accessibilityAddTraits(.updatesFrequently)
        }
    }
}
