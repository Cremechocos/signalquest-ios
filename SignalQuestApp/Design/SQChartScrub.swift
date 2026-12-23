import SwiftUI
import UIKit

/// Lire une courbe du doigt sans bloquer la page.
///
/// Depuis iOS 18, un `DragGesture` SwiftUI posé sur un graphique, même derrière un appui long,
/// prend tout le toucher : la page ne défilait plus quand le doigt partait de la courbe. Dans une
/// page, le geste UIKit ci-dessous lit la courbe après un glissé horizontal ou un appui d'un quart
/// de seconde ; un glissé vertical échoue aussitôt et la page défile. En plein écran, rien ne
/// défile : la lecture commence dès que le doigt se pose.
struct SQChartScrub: ViewModifier {
    enum Place { case page, fullScreen }
    let place: Place
    /// Avant iOS 18 seulement : attendre un appui long, là où un glissé simple bloquait la page.
    var holdsFirstBeforeiOS18 = false
    /// Position du doigt, dans le repère de la vue qui porte le geste.
    let onScrub: (CGPoint) -> Void
    let onEnded: () -> Void

    static let holdDuration: TimeInterval = 0.25
    static let slop: CGFloat = 8

    @ViewBuilder
    func body(content: Content) -> some View {
        if place == .fullScreen {
            content.gesture(drag)
        } else if #available(iOS 18.0, *) {
            content.gesture(PageScrub(onScrub: onScrub, onEnded: onEnded))
        } else if !holdsFirstBeforeiOS18 {
            content.gesture(
                DragGesture(minimumDistance: Self.slop)
                    .onChanged { onScrub($0.location) }
                    .onEnded { _ in onEnded() }
            )
        } else {
            // Avant iOS 18, l'appui long SwiftUI laisse la page défiler.
            content.gesture(
                LongPressGesture(minimumDuration: Self.holdDuration)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .onChanged { value in
                        guard case .second(true, let drag?) = value else { return }
                        onScrub(drag.location)
                    }
                    .onEnded { _ in onEnded() }
            )
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { onScrub($0.location) }
            .onEnded { _ in onEnded() }
    }

    /// Le sens du doigt décide : à l'horizontale, il lit ; à la verticale, la page défile.
    enum Decision: Equatable { case wait, scrub, scroll }

    static func decide(dx: CGFloat, dy: CGFloat) -> Decision {
        guard max(abs(dx), abs(dy)) >= slop else { return .wait }
        return abs(dx) > abs(dy) ? .scrub : .scroll
    }
}

extension View {
    func sqChartScrub(_ place: SQChartScrub.Place, holdsFirstBeforeiOS18: Bool = false,
                      onScrub: @escaping (CGPoint) -> Void, onEnded: @escaping () -> Void = {}) -> some View {
        modifier(SQChartScrub(place: place, holdsFirstBeforeiOS18: holdsFirstBeforeiOS18, onScrub: onScrub, onEnded: onEnded))
    }
}

@available(iOS 18.0, *)
private struct PageScrub: UIGestureRecognizerRepresentable {
    let onScrub: (CGPoint) -> Void
    let onEnded: () -> Void

    func makeUIGestureRecognizer(context: Context) -> ChartScrubRecognizer { ChartScrubRecognizer() }

    func handleUIGestureRecognizerAction(_ recognizer: ChartScrubRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: onScrub(context.converter.localLocation)
        case .ended, .cancelled: onEnded()
        default: break
        }
    }
}

/// Un doigt, un quart de seconde immobile ou un glissé horizontal. Jamais en même temps que le
/// défilement : le premier reconnu l'emporte, comme entre deux gestes d'iOS.
final class ChartScrubRecognizer: UIGestureRecognizer {
    private var start: CGPoint = .zero
    private var hold: Task<Void, Never>?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard event.touches(for: self)?.count == 1, let touch = touches.first else {
            state = state == .possible ? .failed : .cancelled
            return
        }
        start = touch.location(in: view)
        hold = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(SQChartScrub.holdDuration * 1_000_000_000))
            guard !Task.isCancelled, let self, self.state == .possible else { return }
            self.state = .began
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { return }
        guard state == .possible else {
            state = .changed
            return
        }
        let point = touch.location(in: view)
        switch SQChartScrub.decide(dx: point.x - start.x, dy: point.y - start.y) {
        case .wait: break
        case .scrub: state = .began
        case .scroll: state = .failed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .possible ? .failed : .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .possible ? .failed : .cancelled
    }

    override func reset() {
        super.reset()
        hold?.cancel()
        hold = nil
    }
}
