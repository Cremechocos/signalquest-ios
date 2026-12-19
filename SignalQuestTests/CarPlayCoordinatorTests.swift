import CarPlay
import CoreLocation
import XCTest
@testable import SignalQuest

/// Pile de templates factice.
///
/// `CPInterfaceController` n'est jamais instanciable hors d'un véhicule, ce qui
/// laissait `CarPlayCoordinator` — 900 lignes, tout l'orchestration et tout le
/// cycle de vie — sans le moindre test. Le protocole d'indirection existait
/// pourtant depuis le début pour permettre exactement ça.
///
/// Le fake simule aussi le PLAFOND DE PROFONDEUR : les apps de catégorie
/// « driving task » sont limitées à deux templates empilés (trois depuis
/// iOS 26.4). Au-delà, le système refuse le push — et, si aucun bloc de
/// complétion n'est fourni, lève une exception. C'est la contrainte la plus
/// serrée que la surface doit respecter, et elle est invisible au simulateur si
/// l'on ne la reproduit pas.
@MainActor
final class FakeCarPlayInterface: CarPlayInterfaceControlling {
    enum Failure: Error { case depthExceeded }

    /// Profondeur autorisée, racine comprise.
    var maximumDepth = 2

    private(set) var stack: [CPTemplate] = []
    private(set) var presented: CPTemplate?
    /// Templates que le système a refusé d'empiler, par nom de classe.
    private(set) var refused: [String] = []

    var templateCount: Int { stack.count }

    var deferTabs = false
    var pendingTabs: CarPlayNavigationCompletion?
    func setRoot(_ template: CPTemplate, animated: Bool, completion: CarPlayNavigationCompletion?) {
        if deferTabs, template is CPTabBarTemplate { pendingTabs = completion; return }
        stack = [template]
        completion?(true, nil)
    }

    func push(_ template: CPTemplate, animated: Bool, completion: CarPlayNavigationCompletion?) {
        guard stack.count < maximumDepth else {
            refused.append(String(describing: type(of: template)))
            completion?(false, Failure.depthExceeded)
            return
        }
        stack.append(template)
        completion?(true, nil)
    }

    func pop(animated: Bool, completion: CarPlayNavigationCompletion?) {
        let popped = stack.count > 1
        if popped { stack.removeLast() }
        completion?(popped, nil)
    }

    func popToRoot(animated: Bool, completion: CarPlayNavigationCompletion?) {
        let popped = stack.count > 1
        stack = Array(stack.prefix(1))
        completion?(popped, nil)
    }

    func present(_ template: CPTemplate, animated: Bool, completion: CarPlayNavigationCompletion?) {
        presented = template
        completion?(true, nil)
    }

    func dismiss(animated: Bool, completion: CarPlayNavigationCompletion?) {
        let dismissed = presented != nil
        presented = nil
        completion?(dismissed, nil)
    }
}

@MainActor
final class CarPlayCoordinatorTests: XCTestCase {
    private var alertsWereEnabled = false

    override func setUp() {
        super.setUp()
        alertsWereEnabled = CarPlayAlertSettings.coverageAlertsEnabled
    }

    override func tearDown() {
        UserDefaults.standard.set(alertsWereEnabled, forKey: CarPlayAlertSettings.coverageAlertsKey)
        super.tearDown()
    }

    private func makeCoordinator(interface: FakeCarPlayInterface,
                                 services: AppServices = AppServices(config: .test)) -> CarPlayCoordinator {
        CarPlayCoordinator(
            interface: interface,
            services: services,
            session: AuthSessionViewModel(service: MockAuthService())
        )
    }

    // MARK: - Cycle de vie

    /// CarPlay exige une racine sans délai : laisser l'écran vide le temps d'un
    /// appel réseau donnerait une app figée au démarrage du véhicule.
    func testRootIsInstalledSynchronouslyOnConnect() {
        let interface = FakeCarPlayInterface()
        let coordinator = makeCoordinator(interface: interface)

        coordinator.start()

        XCTAssertEqual(interface.templateCount, 1, "la racine doit être posée sans attendre le réseau")
        XCTAssertTrue(interface.stack.first is CPListTemplate)
    }

    // MARK: - Alertes de couverture

    /// Le réglage existait dans l'app et n'avait AUCUN effet : l'observateur
    /// n'était posé que par l'ancienne carte, jamais installée en « driving task ».
    func testCoverageAlertsAreObservedOnConnect() {
        UserDefaults.standard.set(true, forKey: CarPlayAlertSettings.coverageAlertsKey)
        let services = AppServices(config: .test)
        let coordinator = makeCoordinator(interface: FakeCarPlayInterface(), services: services)

        coordinator.start()

        XCTAssertTrue(services.location.wantsTracking,
                      "s'abonner aux positions doit suffire à les recevoir")
    }

    /// Le pendant : au débranchement, le GPS haute précision et
    /// `allowsBackgroundLocationUpdates` doivent retomber. Ils restaient actifs
    /// indéfiniment, pour un écran qui n'existe plus.
    func testStopReleasesLocationTracking() {
        UserDefaults.standard.set(true, forKey: CarPlayAlertSettings.coverageAlertsKey)
        let services = AppServices(config: .test)
        let coordinator = makeCoordinator(interface: FakeCarPlayInterface(), services: services)
        coordinator.start()
        XCTAssertTrue(services.location.wantsTracking)

        coordinator.stop()

        XCTAssertFalse(services.location.wantsTracking,
                       "le suivi doit s'arrêter quand le dernier abonné se retire")
        XCTAssertFalse(services.isCarPlayConnected)
    }

    /// Alertes désactivées : on ne doit RIEN allumer. Une app qui suit la
    /// position sans raison est un problème de batterie et de vie privée.
    func testNoTrackingWhenCoverageAlertsAreOff() {
        UserDefaults.standard.set(false, forKey: CarPlayAlertSettings.coverageAlertsKey)
        let services = AppServices(config: .test)
        let coordinator = makeCoordinator(interface: FakeCarPlayInterface(), services: services)

        coordinator.start()

        XCTAssertFalse(services.location.wantsTracking)
    }

    // MARK: - Profondeur de pile

    /// Garde-fou du harnais : sans lui, les tests de navigation valideraient une
    /// arborescence que le véhicule refuse.
    func testFakeRefusesPushesBeyondTheAllowedDepth() {
        let interface = FakeCarPlayInterface()
        interface.setRoot(CPListTemplate(title: "racine", sections: []), animated: false)
        interface.push(CPListTemplate(title: "niveau 2", sections: []), animated: false)

        interface.push(CPInformationTemplate(title: "niveau 3", layout: .twoColumn,
                                             items: [], actions: []), animated: false)

        XCTAssertEqual(interface.templateCount, 2)
        XCTAssertEqual(interface.refused, ["CPInformationTemplate"],
                       "le troisième niveau doit être refusé, comme dans un véhicule")
    }

    /// Un refus ne doit jamais interrompre l'app. Le contrat CarPlay est
    /// explicite : sans bloc de complétion, un échec de présentation LÈVE une
    /// exception — donc un crash au volant. Le protocole en fournit un partout.
    func testRefusedPushIsReportedAndSurvived() {
        let interface = FakeCarPlayInterface()
        interface.maximumDepth = 1
        interface.setRoot(CPListTemplate(title: "racine", sections: []), animated: false)

        var reported: (any Error)?
        interface.push(CPListTemplate(title: "trop profond", sections: []), animated: false) { success, error in
            XCTAssertFalse(success)
            reported = error
        }

        XCTAssertNotNil(reported, "le refus doit remonter à l'appelant, pas disparaître")
    }

    // MARK: - États de liste

    /// Trois états, pas deux : un échec réseau annonçait « rien ici »,
    /// c'est-à-dire un fait faux présenté comme certain.
    func testFailureOffersRetryInsteadOfClaimingEmptiness() {
        let template = CPListTemplate(title: "Antennes autour", sections: [])
        var retried = false

        CarPlayListPlaceholder.applyFailure(to: template) { retried = true }

        let items = template.sections.flatMap(\.items)
        XCTAssertEqual(items.count, 1, "l'échec doit offrir une action, pas un message inerte")
        let item = try? XCTUnwrap(items.first as? CPListItem)
        item?.handler?(item!) {}
        XCTAssertTrue(retried)
    }

    func testLoadingIsNotPresentedAsEmptiness() {
        let template = CPListTemplate(title: "Antennes autour", sections: [])
        CarPlayListPlaceholder.applyEmpty(to: template, title: "Rien à proximité", subtitle: "…")

        CarPlayListPlaceholder.applyLoading(to: template)

        XCTAssertEqual(template.emptyViewTitleVariants, ["Chargement…"])
        XCTAssertTrue(template.emptyViewSubtitleVariants.isEmpty,
                      "pendant le chargement, on n'affirme rien sur le contenu")
    }

}

extension CarPlayCoordinatorTests {
    func testPOIReloadsAndAlertSettingAreTracked() throws {
        let carPlay = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("SignalQuestApp/Features/CarPlay")
        let coordinator = try String(contentsOf: carPlay.appendingPathComponent("CarPlayCoordinator.swift"))
        // Seule la zone la plus récente repeint la carte.
        XCTAssertTrue(coordinator.contains("let generation = beginScreen(.poi)"))
        XCTAssertTrue(coordinator.contains("isCurrent(.poi, generation)"))
        // Le réglage des alertes est suivi pendant le trajet.
        XCTAssertTrue(coordinator.contains("forName: UserDefaults.didChangeNotification"))
        XCTAssertTrue(coordinator.contains("syncCoverageAlertObserver()"))
    }
}

/// La session de la voiture peut dépasser celle du compte iPhone.
@MainActor
final class CarPlaySessionLifecycleTests: XCTestCase {
    private func settle() async {
        for _ in 0..<6 {
            await withCheckedContinuation { c in RunLoop.main.perform { c.resume() } }
        }
    }
    func testTripObservationAfterAccountReset() async throws {
        let initial = CarPlayAlertSettings.coverageAlertsEnabled
        UserDefaults.standard.set(false, forKey: CarPlayAlertSettings.coverageAlertsKey)
        defer { UserDefaults.standard.set(initial, forKey: CarPlayAlertSettings.coverageAlertsKey) }
        let services = AppServices(config: .test, location: LocationService(manager: LocationTestDriver(), makeOneShotManager: { LocationTestDriver() }))
        let auth = MockAuthService()
        let session = AuthSessionViewModel(service: auth)
        let ui = FakeCarPlayInterface()
        let vehicle = CarPlayCoordinator(interface: ui, services: services, session: session)
        vehicle.start()
        defer { vehicle.stop() }
        await services.bootstrapIfNeeded(session: session)
        await settle()
        auth.storedCredentials = true
        await session.bootstrap()
        services.resetAccountPresentationState()
        await settle()
        guard let tabs = ui.stack.first as? CPTabBarTemplate, tabs.templates.count >= 3,
              let trip = tabs.templates[2] as? CPInformationTemplate else { return XCTFail("Missing trip tab") }
        let path = services.networkPath.status.connection
        guard path == .wifi || path == .wired else { throw XCTSkip("Requires paused network") }
        services.driveTest.startFromCarPlay()
        defer { if services.driveTest.isRunning { services.driveTest.stop() } }
        await settle()
        XCTAssertTrue(services.driveTest.isRunning)
        XCTAssertTrue(services.driveTest.isPausedForWiFi)
        XCTAssertTrue(vehicle.isObservingCoverageAlerts, "Missing observation after account reset")
        XCTAssertTrue(trip.actions.contains { $0.title == String(localized: "Arrêter") })
        services.driveTest.stop()
        await settle()
        XCTAssertFalse(vehicle.isObservingCoverageAlerts)
        XCTAssertFalse(trip.actions.contains { $0.title == String(localized: "Arrêter") })
    }

    func testLateFallbackAfterDisconnect() async throws {
        let auth = MockAuthService()
        let session = AuthSessionViewModel(service: auth)
        let services = AppServices(config: .test, location: LocationService(manager: LocationTestDriver(), makeOneShotManager: { LocationTestDriver() }))
        let ui = FakeCarPlayInterface()
        ui.deferTabs = true
        let car = CarPlayCoordinator(interface: ui, services: services, session: session)
        car.start()
        await services.bootstrapIfNeeded(session: session)
        await settle()
        auth.storedCredentials = true
        await session.bootstrap()
        await settle()
        let completion = try XCTUnwrap(ui.pendingTabs)
        car.stop()
        let before = ui.stack.first
        completion(false, FakeCarPlayInterface.Failure.depthExceeded)
        XCTAssertTrue(before === ui.stack.first, "A late failure replaced the root after disconnect")
    }


    func testOnlyCurrentTabRejectionCanInstallFallback() async throws {
        let auth = MockAuthService()
        let session = AuthSessionViewModel(service: auth)
        let services = AppServices(config: .test, location: LocationService(
            manager: LocationTestDriver(), makeOneShotManager: { LocationTestDriver() }))
        let ui = FakeCarPlayInterface()
        ui.deferTabs = true
        let car = CarPlayCoordinator(interface: ui, services: services, session: session)
        car.start()
        defer { car.stop() }
        await services.bootstrapIfNeeded(session: session)
        await settle()
        auth.storedCredentials = true
        await session.bootstrap()
        await settle()
        let obsolete = try XCTUnwrap(ui.pendingTabs)
        ui.pendingTabs = nil
        auth.storedCredentials = false
        await session.logout()
        await settle()
        let signedOut = try XCTUnwrap(ui.stack.first)
        obsolete(false, FakeCarPlayInterface.Failure.depthExceeded)
        XCTAssertTrue(ui.stack.first === signedOut)
        auth.storedCredentials = true
        await session.bootstrap()
        await settle()
        let current = try XCTUnwrap(ui.pendingTabs)
        current(false, FakeCarPlayInterface.Failure.depthExceeded)
        XCTAssertTrue(ui.stack.first is CPListTemplate)
        XCTAssertFalse(ui.stack.first === signedOut)
    }
}
