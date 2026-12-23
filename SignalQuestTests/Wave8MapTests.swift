import XCTest
import MapKit
@testable import SignalQuest

/// Vague 8, lot Carte : un seul message à la fois (du plus grave au plus léger), photos en petits ronds.
@MainActor
final class Wave8MapTests: XCTestCase {
    private func message(_ id: String, _ severity: MapMessage.Severity) -> MapMessage {
        MapMessage(id: id, severity: severity, icon: "info.circle", tone: .neutral, title: id)
    }

    func testMostSevereMessageComesFirst() {
        let list = [message("tip", .tip), message("info", .info), message("error", .error),
                    message("interrupted", .interrupted), message("location", .location)]
        let order = MapMessageQueue.arranged(list, dismissed: []).map(\.id)
        XCTAssertEqual(order, ["error", "location", "interrupted", "info", "tip"])
    }

    func testResultOfLastGestureComesBeforeEverything() {
        let list = [message("error", .error), message("notice", .confirmation)]
        XCTAssertEqual(MapMessageQueue.arranged(list, dismissed: []).first?.id, "notice")
    }

    func testEqualSeverityKeepsArrivalOrder() {
        let list = [message("b", .info), message("a", .info), message("c", .info)]
        XCTAssertEqual(MapMessageQueue.arranged(list, dismissed: []).map(\.id), ["b", "a", "c"])
    }

    func testDismissedMessageGivesWayToTheNextOne() {
        let list = [message("error", .error), message("info", .info)]
        let visible = MapMessageQueue.arranged(list, dismissed: ["error"])
        XCTAssertEqual(visible.map(\.id), ["info"])
    }

    func testDismissalIsForgottenOnceTheCauseIsGone() {
        let kept = MapMessageQueue.prunedDismissals(["error", "info"], present: [message("info", .info)])
        XCTAssertEqual(kept, ["info"], "Le message « error » a disparu : s'il revient, il doit se montrer")
    }

    // MARK: Photos

    private func photoPayload(count: Int?) -> MapAnnotationPayload {
        MapAnnotationPayload(
            id: "photo-1", kind: .photo, title: "Photo", subtitle: "", coordinate: CLLocationCoordinate2D(latitude: 45.76, longitude: 4.83),
            metric: nil, backendId: "1", details: nil, antennaId: nil, clusterCount: count,
            azimuths: [], showsAzimuths: false, showsPhotoDot: true
        )
    }

    func testPhotoDotShowsCountOnlyWhenGrouped() {
        let single = photoPayload(count: nil)
        let view = SQPhotoDotMarkerView(annotation: SQMapKitAnnotation(payload: single), reuseIdentifier: SQPhotoDotMarkerView.reuseID)
        view.apply(single)
        XCTAssertNil(view.badgeTextForTesting)

        let group = photoPayload(count: 3)
        view.apply(group)
        XCTAssertEqual(view.badgeTextForTesting, "3")
    }

    func testPhotoDotKeepsA44PointTargetAndSitsUnderAntennas() {
        let payload = photoPayload(count: nil)
        let view = SQPhotoDotMarkerView(annotation: SQMapKitAnnotation(payload: payload), reuseIdentifier: SQPhotoDotMarkerView.reuseID)
        XCTAssertGreaterThanOrEqual(view.bounds.width, 44)
        XCTAssertGreaterThanOrEqual(view.bounds.height, 44)
        let thumbnail = SQPhotoMarkerView(annotation: SQMapKitAnnotation(payload: payload), reuseIdentifier: SQPhotoMarkerView.reuseID)
        // Strictement sous une antenne, et les pannes strictement au-dessus d'elle : aucune égalité.
        func marker(_ kind: MapDisplayItem.Kind) -> SQMapKitMarkerView {
            let item = MapAnnotationPayload(
                id: "m", kind: kind, title: "", subtitle: "", coordinate: payload.coordinate,
                metric: nil, backendId: nil, details: nil, antennaId: nil, clusterCount: nil,
                azimuths: [], showsAzimuths: false,
                communityOutage: kind == .communityOutage ? CommunityOutageMark(severity: .down, confirmed: true) : nil
            )
            let marker = SQMapKitMarkerView(annotation: SQMapKitAnnotation(payload: item), reuseIdentifier: SQMapKitMarkerView.reuseID)
            marker.apply(item)
            return marker
        }
        let antenna = marker(.antenna).zPriority.rawValue
        XCTAssertLessThan(view.zPriority.rawValue, antenna)
        XCTAssertLessThan(thumbnail.zPriority.rawValue, antenna)
        XCTAssertGreaterThan(marker(.communityOutage).zPriority.rawValue, antenna)
        XCTAssertGreaterThan(marker(.outage).zPriority.rawValue, marker(.communityOutage).zPriority.rawValue)
    }

    func testPhotoDotFlagChangesThePayload() {
        var a = photoPayload(count: nil)
        let b = a
        a.showsPhotoDot = false
        XCTAssertNotEqual(a, b, "Sans cela, passer des ronds aux vignettes ne remplacerait pas le repère")
    }

    // MARK: Messages d'état : une cause, un message

    private func causes(_ edit: (inout MapStatusFacts) -> Void) -> [MapStatusCause] {
        var facts = MapStatusFacts()
        edit(&facts)
        return MapStatusCause.causes(facts)
    }

    func testNothingToSayWhenAllIsWell() {
        XCTAssertEqual(causes { _ in }, [])
    }

    func testDeniedLocationAndNetworkErrorAreTwoMessages() {
        let list = causes { $0.hasLocationIssue = true; $0.errorMessage = "Réseau coupé" }
        XCTAssertEqual(list, [.location, .error])
    }

    func testClosingLocationStillLeavesTheErrorToShow() {
        let list = causes { $0.hasLocationIssue = true; $0.errorMessage = "Réseau coupé" }
        let messages = list.map { message($0 == .location ? "location" : "error", $0 == .location ? .location : .error) }
        let left = MapMessageQueue.arranged(messages, dismissed: ["location"])
        XCTAssertEqual(left.map(\.id), ["error"])
    }

    func testFriendsFailureKeepsItsOwnMessageAndNothingElse() {
        let list = causes { $0.errorMessage = "Amis"; $0.friendsPanelOwnsFailure = true; $0.nothingShown = true }
        XCTAssertEqual(list, [], "Un échec n'est pas une carte vide")
    }

    func testEmptyNeedsAResponseAndInterruptedNeedsNone() {
        let empty = causes { $0.nothingShown = true }
        XCTAssertEqual(empty, [.empty])
        let interrupted = causes { $0.hasCurrentResponse = false }
        XCTAssertEqual(interrupted, [.interrupted])
        // Jamais ensemble : l'un suppose une réponse, l'autre son absence.
        let both = causes { $0.nothingShown = true; $0.hasCurrentResponse = false }
        XCTAssertFalse(both.contains(.empty) && both.contains(.interrupted))
    }

    func testLoadingSaysNothingAboutAMissingResponse() {
        XCTAssertEqual(causes { $0.isLoading = true; $0.hasCurrentResponse = false }, [])
    }

    func testPreparingMapHidesTheRest() {
        XCTAssertEqual(causes { $0.viewportAdmitted = false; $0.nothingShown = true }, [.preparing])
    }

    func testPartialViewMessageHidesTheLayerMessages() {
        XCTAssertEqual(causes { $0.hasLimitMessages = true; $0.nothingShown = true }, [])
    }

    func testCoverageWithoutOperatorWinsOverEmpty() {
        XCTAssertEqual(causes { $0.coverageNeedsOperator = true; $0.nothingShown = true }, [.coverageNeedsOperator])
    }

    func testEmptyCellsNoticeReplacesEmptyOnlyWhenItSpeaksForTheLayer() {
        XCTAssertEqual(causes { $0.showsEmptyCellsNotice = true; $0.nothingShown = true }, [.empty])
        XCTAssertEqual(causes { $0.showsEmptyCellsNotice = true; $0.nothingShown = true; $0.onlyCommunitySiteLayerShown = true }, [.emptyCells])
        XCTAssertEqual(causes { $0.showsEmptyCellsNotice = true }, [.emptyCells])
    }
}
