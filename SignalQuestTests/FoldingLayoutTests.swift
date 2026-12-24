import SwiftUI
import XCTest
@testable import SignalQuest

/// iPhone Duo : plier ou déplier change la classe de largeur pendant que l'app tourne. La page doit
/// rester la même, sinon elle perd son défilement, sa saisie ou son test en cours.
@MainActor
final class FoldingLayoutTests: XCTestCase {
    @MainActor private final class Posture: ObservableObject {
        @Published var width: UserInterfaceSizeClass = .compact
    }

    @MainActor private final class PageState: ObservableObject {
        @MainActor static var created = 0
        init() { Self.created += 1 }
    }

    private struct Page: View {
        @StateObject private var state = PageState()
        var body: some View { Text(verbatim: "\(ObjectIdentifier(state).hashValue)") }
    }

    /// L'ancienne écriture : une branche par largeur. Sert de contrôle au test.
    private struct BranchingWidth: ViewModifier {
        @Environment(\.horizontalSizeClass) private var width
        func body(content: Content) -> some View {
            if width == .regular { content.frame(maxWidth: 700) } else { content }
        }
    }

    private struct Screen: View {
        @ObservedObject var posture: Posture
        let branches: Bool
        var body: some View {
            Group {
                if branches { Page().modifier(BranchingWidth()) } else { Page().sqReadableWidth() }
            }
            .environment(\.horizontalSizeClass, posture.width)
        }
    }

    private func pagesCreated(branches: Bool) async throws -> Int {
        PageState.created = 0
        let posture = Posture()
        let host = UIHostingController(rootView: Screen(posture: posture, branches: branches))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 466, height: 678))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        for width in [UserInterfaceSizeClass.compact, .regular, .compact, .regular] {
            posture.width = width
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }
        return PageState.created
    }

    func testReadableWidthKeepsThePageWhenThePhoneFoldsAndUnfolds() async throws {
        let kept = try await pagesCreated(branches: false)
        XCTAssertEqual(kept, 1, "la page a été recréée en pliant ou dépliant")
        let rebuilt = try await pagesCreated(branches: true)
        XCTAssertGreaterThan(rebuilt, 1, "le contrôle ne recrée rien : ce test ne prouverait plus rien")
    }
}
