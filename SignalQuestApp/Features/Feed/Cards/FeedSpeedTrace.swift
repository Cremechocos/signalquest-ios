import SwiftUI

extension UnifiedSocialFeedItem {
    /// L’identifiant d’une publication et celui du test sont indépendants.
    var linkedSpeedtestID: String? {
        guard cardKind == "speedtest" else { return nil }
        let keys = kind.lowercased() == "speedtest"
            ? ["speedtestId", "speedtest_id", "referenceId", "refId"] : ["speedtestId", "speedtest_id"]
        for key in keys {
            if case .string(let value)? = metadata?[key], let id = FeedSpeedTrace.validID(value) {
                return id
            }
        }
        guard targetType?.lowercased() == "speedtest", let targetId else { return nil }
        return FeedSpeedTrace.validID(targetId)
    }

    /// Une lecture automatique est plus restrictive que l’ouverture explicite.
    /// Les publications privées, supprimées ou masquées restent au résumé.
    var inlineSpeedtestID: String? {
        guard hasPublicFeedMedia, let signal, signal.detailsHidden != true,
              signal.testPublicOnMap != false, effectiveLocationPrecision == "city",
              let download = signal.downloadMbps, download.isFinite, download > 0 else { return nil }
        return linkedSpeedtestID
    }
}

/// Seulement les coordonnées normalisées de la courbe. Ni lieu, ni référence
/// à l’auteur, ni réponse de détail dans l’état d’une carte.
struct FeedSpeedTrace: Equatable, Sendable {
    let segments: [[CGPoint]]

    static func validID(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(trimmed.utf8.count),
              trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return trimmed
    }

    init?(_ trace: SpeedtestMeasurementTrace) {
        guard let phase = trace.phases.first(where: { $0.phase == "download" }),
              phase.samples.count <= 4096 else { return nil }
        // Même fenêtre d’une seconde que la fiche de mesure. Chaque interruption
        // reste visible et son temps est conservé sur l’axe horizontal.
        let series = phase.curveSegments
        guard let first = series.first?.first?.elapsedMs, let last = series.last?.last?.elapsedMs,
              last > first, let maxRate = series.lazy.flatMap({ $0 }).map(\.mbps).max(),
              maxRate.isFinite, maxRate > 0 else { return nil }
        let duration = Double(last - first)
        segments = series.map { segment in
            segment.map { point in
                CGPoint(x: Double(point.elapsedMs - first) / duration, y: 1 - point.mbps / maxRate)
            }
        }
    }
}

/// Deux lectures simultanées au plus pour les miniatures. Pas de cache de
/// détails entre cellules ou comptes. L’annulation suit la tâche de la vue.
actor FeedSpeedTraceReader {
    typealias Fetch = @MainActor @Sendable (String) async throws -> SpeedtestMeasurementTrace?
    private let fetch: Fetch
    private var reading = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(fetch: @escaping Fetch) { self.fetch = fetch }

    struct Request: Equatable, Sendable {
        let id: String
        let session: LocalAccountSession?

        init?(_ id: String?) {
            guard let id, let valid = FeedSpeedTrace.validID(id) else { return nil }
            self.id = valid
            session = LocalAccountScope.sessionSnapshot()
        }

        var isCurrent: Bool { session == LocalAccountScope.sessionSnapshot() }
    }

    func read(_ request: Request) async -> FeedSpeedTrace? {
        guard !Task.isCancelled, request.isCurrent else { return nil }
        if reading < 2 {
            reading += 1
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
        defer {
            if waiting.isEmpty { reading -= 1 }
            else { waiting.removeFirst().resume() }
        }
        guard !Task.isCancelled, request.isCurrent, let trace = try? await fetch(request.id),
              !Task.isCancelled, request.isCurrent else { return nil }
        return FeedSpeedTrace(trace)
    }
}

private struct FeedSpeedTraceKey: EnvironmentKey {
    static let defaultValue: FeedSpeedTraceReader? = nil
}

extension EnvironmentValues {
    var feedSpeedTraceReader: FeedSpeedTraceReader? {
        get { self[FeedSpeedTraceKey.self] }
        set { self[FeedSpeedTraceKey.self] = newValue }
    }
}

/// Le fond, la ligne et le point parcourent uniquement les mesures disponibles.
struct FeedSpeedCurve: View {
    let trace: FeedSpeedTrace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var revealed = false

    var body: some View {
        Canvas { context, size in
            let plot = CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 6)
            guard plot.width > 0, plot.height > 0 else { return }
            let ink = SQColor.accentInk
            var grid = Path()
            for y in [plot.minY, plot.midY, plot.maxY] {
                grid.move(to: CGPoint(x: plot.minX, y: y))
                grid.addLine(to: CGPoint(x: plot.maxX, y: y))
            }
            context.stroke(grid, with: .color(ink.opacity(0.20)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            func position(_ point: CGPoint) -> CGPoint {
                CGPoint(x: plot.minX + point.x * plot.width, y: plot.minY + point.y * plot.height)
            }
            for segment in trace.segments {
                guard let first = segment.first, let last = segment.last else { continue }
                var line = Path()
                line.move(to: position(first))
                for point in segment.dropFirst() { line.addLine(to: position(point)) }
                var fill = line
                fill.addLine(to: CGPoint(x: position(last).x, y: plot.maxY))
                fill.addLine(to: CGPoint(x: position(first).x, y: plot.maxY))
                fill.closeSubpath()
                context.fill(fill, with: .color(ink.opacity(0.10)))
                context.stroke(line, with: .color(ink),
                               style: StrokeStyle(lineWidth: contrast == .increased ? 2.8 : 2,
                                                  lineCap: .round, lineJoin: .round))
            }
            if let last = trace.segments.last?.last {
                let end = position(last)
                context.fill(Path(ellipseIn: CGRect(x: end.x - 3.5, y: end.y - 3.5, width: 7, height: 7)),
                             with: .color(ink))
            }
        }
        .mask { Rectangle().scaleEffect(x: revealed || reduceMotion ? 1 : 0, anchor: .leading) }
        .onAppear { withAnimation(SQMotion.resolve(SQMotion.smooth, reduceMotion)) { revealed = true } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Évolution du débit en réception")
        .accessibilityIdentifier("feed.speed.curve")
    }
}
