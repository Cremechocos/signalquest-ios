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

    /// Duo plié (466), déplié en hauteur (669), déplié en largeur moins l'heure sur le côté (~880).
    func testTwoColumnsNeedTheUnfoldedWidth() {
        XCTAssertFalse(SQTwoColumns.fit(in: 466))
        XCTAssertFalse(SQTwoColumns.fit(in: 669))
        XCTAssertTrue(SQTwoColumns.fit(in: 880))
        XCTAssertTrue(SQTwoColumns.fit(in: 820), "iPad en portrait")
    }

    /// Photo du fil : entière entre l'en-tête et le dock sur un Duo déplié, inchangée ailleurs.
    func testFeedPhotosFitTheUnfoldedHeight() {
        XCTAssertTrue(SQTwoColumns.isShort(CGSize(width: 951, height: 669)))
        XCTAssertFalse(SQTwoColumns.isShort(CGSize(width: 466, height: 678)), "plié, comme un iPhone")
        XCTAssertFalse(SQTwoColumns.isShort(CGSize(width: 1194, height: 834)), "iPad en paysage")
        XCTAssertLessThan(700 / FeedPhotoFrame.ratio(isShort: true), 450)
        XCTAssertEqual(FeedPhotoFrame.ratio(isShort: false), 1.13)
    }

    /// La fiche d'un site garde son onglet en passant de la feuille au panneau ; une autre repart de
    /// l'Essentiel, comme la même rouverte.
    func testTheSiteSheetKeepsItsPlaceOnlyWhileItStaysOpen() {
        let place = AntennaSheetPlace()
        place.open("site-1")
        place.tab = .measures
        place.operatorName = "ORANGE"
        place.open("site-1")
        XCTAssertEqual(place.tab, .measures)
        XCTAssertEqual(place.operatorName, "ORANGE")
        place.open("site-2")
        XCTAssertEqual(place.tab, .essential)
        XCTAssertNil(place.operatorName)
        place.tab = .photos
        place.open(nil)
        place.open("site-2")
        XCTAssertEqual(place.tab, .essential)
    }

    /// En pliant, la nouvelle page déclare sa pilule avant que l'ancienne ne retire la sienne : elle
    /// disparaissait, et « Nouveau message » avec elle.
    func testTheActionPillSurvivesTheChangeOfPage() {
        let registry = SQTabActionRegistry()
        func entry() -> SQTabActionRegistry.Entry {
            .init(title: "Nouveau message", systemImage: "square.and.pencil", identifier: "messages.new", action: {})
        }
        let unfolded = entry(), folded = entry()
        registry.show(unfolded, for: .messages)
        registry.show(folded, for: .messages)
        registry.hide(unfolded.owner, for: .messages)
        XCTAssertEqual(registry.entries[.messages]?.owner, folded.owner)
        XCTAssertNotNil(registry.previews[.messages])
        registry.hide(folded.owner, for: .messages)
        XCTAssertNil(registry.entries[.messages])
        XCTAssertNil(registry.previews[.messages])
    }

    /// Boutons d'une fenêtre d'iPad (66 pt) : une colonne centrée en est déjà écartée par ses marges.
    func testACentredColumnNeedsLessRoomForTheWindowButtons() {
        func left(_ width: CGFloat) -> CGFloat { SQWindowCornerClearance.inset(66, inColumn: 700, of: width) }
        XCTAssertEqual(left(466), 66, "plié : la colonne touche le bord")
        XCTAssertEqual(left(700), 66)
        XCTAssertEqual(left(740), 46)
        XCTAssertEqual(left(951), 0, "déplié : la colonne est plus loin que les boutons")
    }

    func testTheMessagesPillStaysOnTheList() {
        func onList(_ tab: AppRouter.AppTab, _ horizontal: UserInterfaceSizeClass, _ vertical: UserInterfaceSizeClass, _ fits: Bool) -> Bool {
            SQTabActionHost.isOnList(tab: tab, horizontal: horizontal, vertical: vertical, fitsTwoColumns: fits)
        }
        XCTAssertTrue(onList(.messages, .regular, .regular, true))
        XCTAssertFalse(onList(.messages, .regular, .regular, false), "fenêtre étroite : une seule colonne")
        XCTAssertFalse(onList(.messages, .regular, .compact, true), "grand iPhone en paysage : une seule colonne")
        XCTAssertFalse(onList(.messages, .compact, .regular, true))
        XCTAssertFalse(onList(.speed, .regular, .regular, true))
        XCTAssertEqual(SQTabActionHost.maxWidth(onList: true), .infinity)
        XCTAssertEqual(SQTabActionHost.maxWidth(onList: false), 560)
    }

    func testReadableWidthKeepsThePageWhenThePhoneFoldsAndUnfolds() async throws {
        let kept = try await pagesCreated(branches: false)
        XCTAssertEqual(kept, 1, "la page a été recréée en pliant ou dépliant")
        let rebuilt = try await pagesCreated(branches: true)
        XCTAssertGreaterThan(rebuilt, 1, "le contrôle ne recrée rien : ce test ne prouverait plus rien")
    }
}
