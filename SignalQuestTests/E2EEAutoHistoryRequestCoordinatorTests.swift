import XCTest
@testable import SignalQuest

/// Minutage et replis de « C'est moi » (E2EE-AUTO §5.3), avec une horloge simulée.
@MainActor
final class E2EEAutoHistoryRequestCoordinatorTests: XCTestCase {
    private typealias Coordinator = E2EEAutoHistoryRequestCoordinator
    nonisolated private static let open = E2EEAutoHistoryRequests.OpenRequest(requestId: "hreq_000000000000000001", expiresAtMs: .max)
    nonisolated private static let pending = E2EEAutoHistoryRequests.Pending(
        requestId: "hreq_000000000000000002", deviceId: "android_device_0000000001", platform: .android,
        addedAtMs: 7_000, fingerprint: ["11111", "22222", "33333", "44444"], expiresAtMs: .max
    )

    private final class World: @unchecked Sendable {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        var held = false
        var heldAfterChecks: Int?
        var keyChecks = 0
        var hasOpenRequest = false
        var startOutcomes: [E2EEAutoHistoryRequests.RequestOutcome] = []
        var checkOutcomes: [E2EEAutoHistoryRequests.RequestOutcome] = []
        var starts = 0
        var checks = 0
        var continued = 0
        /// Restauration lancée depuis une tâche déjà annulée (celle de l'écran).
        var continuedWhileCancelled = 0
        /// Première restauration suspendue jusqu'à `resumeContinue` : une demande peut arriver pendant ce temps.
        var suspendsFirstContinue = false
        var resumeContinue: CheckedContinuation<Void, Never>?
        var removed: [String] = []
        var listing: E2EEAutoHistoryRequests.Listing = .requests([])
        var approveOutcome: E2EEAutoHistoryRequests.ApproveOutcome = .served
        var approved: [String] = []
        var hasPasskey = false
        var passkeyOutcomes: [Coordinator.PasskeyRecovery] = []
        var passkeyUses = 0
        var offers: [E2EEAutoPasskeyContract.Offer] = []
        var gestures: [E2EEAutoPasskeyContract.Offer] = []
        var gestureResult: E2EEAutoPasskeyGesture.Result = .done
        var creationDismissed = false
        var snoozedUntil: Date?
        /// Attente interrompue (tâche annulée) : l'écran reste où il en était.
        var sleepFails = false

        @MainActor
        func coordinator() -> Coordinator {
            Coordinator(dependencies: .init(
                client: {
                    .init(
                        start: { self.starts += 1; return self.startOutcomes.isEmpty ? .waiting(E2EEAutoHistoryRequestCoordinatorTests.open) : self.startOutcomes.removeFirst() },
                        check: { self.checks += 1; return self.checkOutcomes.isEmpty ? .waiting(E2EEAutoHistoryRequestCoordinatorTests.open) : self.checkOutcomes.removeFirst() },
                        hasOpenRequest: { self.hasOpenRequest },
                        ownFingerprint: { ["48213", "09177", "66402", "31958"] },
                        openRequests: { self.listing },
                        approve: { self.approved.append($0); return self.approveOutcome },
                        hasPasskey: { self.hasPasskey },
                        usePasskey: { self.passkeyUses += 1; return self.passkeyOutcomes.isEmpty ? .failed : self.passkeyOutcomes.removeFirst() },
                        passkeyOffer: { self.offers.isEmpty ? .none : self.offers.removeFirst() },
                        performPasskey: { self.gestures.append($0); return self.gestureResult },
                        creationDismissed: { self.creationDismissed },
                        dismissCreation: { self.creationDismissed = true }
                    )
                },
                historyKeyHeld: { _ in
                    self.keyChecks += 1
                    if let after = self.heldAfterChecks, self.keyChecks > after { return true }
                    return self.held
                },
                continueWithHistoryKey: {
                    self.continued += 1
                    if Task.isCancelled { self.continuedWhileCancelled += 1 }
                    if self.suspendsFirstContinue, self.continued == 1 {
                        await withCheckedContinuation { self.resumeContinue = $0 }
                    }
                },
                removeDelivered: { self.removed.append($0) },
                sleep: { duration in
                    if self.sleepFails { throw CancellationError() }
                    self.clock.addTimeInterval(TimeInterval(duration.components.seconds))
                },
                now: { self.clock },
                bannerSnoozedUntil: { self.snoozedUntil },
                snoozeBanner: { self.snoozedUntil = $0 }
            ))
        }
    }

    private func settle(_ coordinator: Coordinator) async {
        for _ in 0..<200 { await Task.yield() }
        // Les fermetures du client passent hors du fil principal : Mac chargé, céder
        // son tour ne suffit pas toujours à les laisser finir.
        try? await Task.sleep(nanoseconds: 20_000_000)
        for _ in 0..<200 { await Task.yield() }
    }

    /// HK arrivée par le trousseau pendant l'attente : aucune demande.
    func testHistoryKeyArrivingBySyncOpensNoRequest() async {
        let world = World()
        world.heldAfterChecks = 3
        let coordinator = world.coordinator()
        coordinator.historyKeyMissing(hkPubB64: "hk")
        await settle(coordinator)
        XCTAssertEqual(world.starts, 0)
        XCTAssertEqual(world.continued, 1)
        XCTAssertNil(coordinator.requester)
    }

    /// Sans synchro, la demande part après 120 s, pas avant.
    func testRequestOpensAfterTheSyncWait() async {
        let world = World()
        let start = world.clock
        let coordinator = world.coordinator()
        coordinator.historyKeyMissing(hkPubB64: "hk")
        await settle(coordinator)
        XCTAssertEqual(world.starts, 1)
        XCTAssertEqual(world.clock.timeIntervalSince(start), Coordinator.syncWait)
        XCTAssertEqual(world.keyChecks, 12)
        XCTAssertEqual(coordinator.requester?.phase, .waiting)
        XCTAssertEqual(coordinator.requester?.fingerprint, ["48213", "09177", "66402", "31958"])
        // L'écran ne s'impose plus : le bandeau de Messages l'ouvre.
        XCTAssertFalse(coordinator.presentsRequester)
        XCTAssertTrue(coordinator.showsHistoryBanner)
        coordinator.openRequester()
        XCTAssertTrue(coordinator.presentsRequester)
        XCTAssertFalse(coordinator.showsHistoryBanner)
    }

    /// A3 (§5.1 r23) : après « C'est moi » sur l'alerte « Nouvelle clé d'historique », l'écran
    /// s'ouvre dès la demande, pendant la synchro, avec « Ta clé d'historique a changé ».
    func testKeyChangeOpensTheScreenDuringTheSyncWait() async {
        let syncing = World()
        syncing.sleepFails = true
        let during = syncing.coordinator()
        during.expectKeyChange()
        XCTAssertTrue(during.keyChanged)
        during.historyKeyMissing(hkPubB64: "hk")
        await settle(during)
        XCTAssertEqual(during.requester?.phase, .syncing)
        XCTAssertTrue(during.presentsRequester, "ouvert sans passer par le bandeau")
        XCTAssertFalse(during.showsHistoryBanner)
        XCTAssertEqual(syncing.starts, 0)

        let world = World()
        let coordinator = world.coordinator()
        coordinator.expectKeyChange()
        coordinator.historyKeyMissing(hkPubB64: "hk")
        await settle(coordinator)
        XCTAssertEqual(world.starts, 1)
        XCTAssertEqual(coordinator.requester?.phase, .waiting)
        XCTAssertEqual(coordinator.requester?.fingerprint, ["48213", "09177", "66402", "31958"])
        XCTAssertTrue(coordinator.presentsRequester)
        XCTAssertTrue(coordinator.keyChanged)
        coordinator.reset()
        XCTAssertFalse(coordinator.keyChanged)
    }

    /// A3, clé arrivée par le trousseau pendant la synchro : l'écran le dit, sans demande.
    func testKeyChangeArrivingBySyncShowsItWasReceived() async {
        let world = World()
        world.heldAfterChecks = 2
        let coordinator = world.coordinator()
        coordinator.expectKeyChange()
        coordinator.historyKeyMissing(hkPubB64: "hk")
        await settle(coordinator)
        XCTAssertEqual(world.starts, 0)
        XCTAssertEqual(world.continued, 1)
        XCTAssertEqual(coordinator.requester?.phase, .received)
        XCTAssertTrue(coordinator.presentsRequester)
    }

    /// Une demande déjà ouverte n'attend pas la synchro.
    func testOpenRequestSkipsTheSyncWait() async {
        let world = World()
        world.hasOpenRequest = true
        let start = world.clock
        let coordinator = world.coordinator()
        coordinator.historyKeyMissing(hkPubB64: "hk")
        await settle(coordinator)
        XCTAssertEqual(world.starts, 1)
        XCTAssertEqual(world.clock, start)
    }

    /// Relue toutes les 10 s pendant 15 min, puis « Vérifier ».
    func testPollingStopsAfterFifteenMinutes() async {
        let world = World()
        world.hasOpenRequest = true
        let coordinator = world.coordinator()
        coordinator.historyKeyMissing(hkPubB64: "hk")
        await settle(coordinator)
        await coordinator.pollWhileVisible()
        XCTAssertEqual(coordinator.requester?.phase, .paused)
        XCTAssertEqual(world.checks, 90)
        await coordinator.verify()
        XCTAssertEqual(world.checks, 91)
        XCTAssertEqual(coordinator.requester?.phase, .paused)
    }

    /// Servie pendant l'attente : HK suit la chaîne habituelle, l'écran le dit.
    func testServedRequestContinuesWithTheHistoryKey() async {
        let world = World()
        world.hasOpenRequest = true
        world.checkOutcomes = [.waiting(Self.open), .present(hkPubB64: "hk")]
        let coordinator = world.coordinator()
        coordinator.historyKeyMissing(hkPubB64: "hk")
        await settle(coordinator)
        coordinator.openRequester()
        await coordinator.pollWhileVisible()
        XCTAssertEqual(world.checks, 2)
        XCTAssertEqual(world.continued, 1)
        XCTAssertEqual(coordinator.requester?.phase, .received)
    }

    /// CHG-9 : le passage à « Messages retrouvés » annule la tâche de l'écran ; la restauration
    /// des anciennes clés ne doit pas en dépendre, et la conversation ouverte est relue ensuite.
    func testRestorationSurvivesTheScreenTaskBeingCancelled() async {
        let world = World()
        world.hasOpenRequest = true
        world.checkOutcomes = [.present(hkPubB64: "hk")]
        let coordinator = world.coordinator()
        final class Counter: @unchecked Sendable { var value = 0 }
        let reloads = Counter()
        let observer = NotificationCenter.default.addObserver(
            forName: PushNotificationService.e2eeV2EnvelopeReceived, object: nil, queue: nil
        ) { _ in reloads.value += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        let screenTask = Task { @MainActor in
            await Task.yield()
            await coordinator.refresh()
        }
        screenTask.cancel()
        await screenTask.value
        XCTAssertEqual(world.continued, 1)
        XCTAssertEqual(world.continuedWhileCancelled, 0, "la restauration tourne hors de la tâche de l'écran")
        XCTAssertEqual(reloads.value, 1, "la conversation ouverte est relue")
    }

    /// Une demande qui arrive pendant la restauration la fait refaire une fois.
    func testRestorationRunsAgainWhenAnotherRequestArrivesMeanwhile() async {
        let world = World()
        world.hasOpenRequest = true
        world.suspendsFirstContinue = true
        world.checkOutcomes = [.present(hkPubB64: "hk"), .present(hkPubB64: "hk")]
        let coordinator = world.coordinator()
        let first = Task { @MainActor in await coordinator.refresh() }
        await settle(coordinator)
        XCTAssertEqual(world.continued, 1)
        let second = Task { @MainActor in await coordinator.refresh() }
        await settle(coordinator)
        XCTAssertEqual(world.continued, 1, "la seconde attend la fin de la première")
        world.resumeContinue?.resume()
        await first.value
        await second.value
        XCTAssertEqual(world.continued, 2)
    }

    /// « Continuer sans l'historique » : l'écran se ferme, une réponse arrivée
    /// au retour au premier plan est prise sans rien afficher.
    func testHiddenRequesterStillReceivesQuietly() async {
        let world = World()
        world.hasOpenRequest = true
        let coordinator = world.coordinator()
        coordinator.historyKeyMissing(hkPubB64: "hk")
        await settle(coordinator)
        coordinator.openRequester()
        coordinator.hideRequester()
        XCTAssertFalse(coordinator.presentsRequester)
        XCTAssertTrue(coordinator.showsHistoryBanner)
        world.checkOutcomes = [.present(hkPubB64: "hk")]
        await coordinator.refresh()
        XCTAssertEqual(world.continued, 1)
        XCTAssertNil(coordinator.requester)
    }

    /// « Plus tard » sur le bandeau : une semaine de silence, puis il revient.
    func testBannerLaterSnoozesForAWeek() async {
        let world = World()
        world.hasOpenRequest = true
        let coordinator = world.coordinator()
        coordinator.historyKeyMissing(hkPubB64: "hk")
        await settle(coordinator)
        coordinator.snoozeBanner()
        XCTAssertFalse(coordinator.showsHistoryBanner)
        XCTAssertEqual(world.snoozedUntil, world.clock.addingTimeInterval(Coordinator.bannerSnooze))
        world.clock.addTimeInterval(Coordinator.bannerSnooze + 1)
        coordinator.reloadBannerSnooze()
        XCTAssertTrue(coordinator.showsHistoryBanner)
    }

    /// Mode renforcé : l'appareil ne lit rien sans activation, l'écran s'impose encore.
    func testActivationStillPresentsTheScreen() async {
        let world = World()
        world.startOutcomes = [.waiting(.init(requestId: "hreq_000000000000000001", expiresAtMs: .max, activate: true))]
        let coordinator = world.coordinator()
        coordinator.activationNeeded()
        await settle(coordinator)
        XCTAssertTrue(coordinator.presentsRequester)
        XCTAssertFalse(coordinator.showsHistoryBanner)
    }

    /// « C'est moi » servi : la notification livrée se retire.
    func testApprovalServedRemovesTheNotification() async {
        let world = World()
        world.listing = .requests([Self.pending])
        let coordinator = world.coordinator()
        await coordinator.refreshApprovals()
        XCTAssertEqual(coordinator.approval?.pending, Self.pending)
        await coordinator.approve()
        XCTAssertEqual(world.approved, [Self.pending.requestId])
        XCTAssertEqual(coordinator.approval?.phase, .served)
        XCTAssertEqual(world.removed, [Self.pending.requestId])
    }

    /// « C'est fait » laissé ouvert : au retour au premier plan il tombe, et la demande
    /// suivante s'affiche (14/11 : l'activation d'un Safari n'était jamais relue).
    /// Une demande encore à servir reste à l'écran.
    func testSettledApprovalDoesNotHoldTheNextRequest() async {
        let world = World()
        world.listing = .requests([Self.pending])
        let coordinator = world.coordinator()
        await coordinator.refreshApprovals()
        await coordinator.approve()
        XCTAssertEqual(coordinator.approval?.phase, .served)

        let next = Self.browser("5", expiresAtMs: 3_000)
        world.listing = .requests([next])
        await coordinator.refreshApprovals()
        XCTAssertEqual(coordinator.approval?.pending, Self.pending, "jamais remplacé pendant qu'il est affiché")

        coordinator.becameActive()
        coordinator.resignedActive()
        XCTAssertNil(coordinator.approval)
        await coordinator.refreshApprovals()
        XCTAssertEqual(coordinator.approval, .init(pending: next, phase: .ready))

        coordinator.becameActive()
        coordinator.resignedActive()
        XCTAssertEqual(coordinator.approval, .init(pending: next, phase: .ready), "une demande à servir reste")
    }

    /// Servie par un autre appareil (`_closed`) : l'écran non servi se ferme.
    func testClosedPushDismissesAnUnservedApproval() async {
        let world = World()
        world.listing = .requests([Self.pending])
        let coordinator = world.coordinator()
        await coordinator.refreshApprovals()
        world.listing = .requests([])
        await coordinator.requestClosed(Self.pending.requestId)
        XCTAssertNil(coordinator.approval)
        XCTAssertEqual(world.removed, [Self.pending.requestId])
        XCTAssertTrue(world.approved.isEmpty)
    }

    nonisolated private static func browser(_ suffix: String, expiresAtMs: Int64) -> E2EEAutoHistoryRequests.Pending {
        E2EEAutoHistoryRequests.Pending(
            requestId: "hreq_00000000000000000\(suffix)", deviceId: "web_device_000000000\(suffix)", platform: .web,
            addedAtMs: 8_000, fingerprint: ["5555\(suffix)", "66666", "77777", "88888"], expiresAtMs: expiresAtMs
        )
    }

    /// Plusieurs demandes ouvertes : la plus récente d'abord, celle que l'autre écran affiche
    /// (le serveur liste de la plus ancienne à la plus récente).
    func testNewestOpenRequestIsShownFirst() async {
        let world = World()
        let older = Self.browser("3", expiresAtMs: 1_000), newer = Self.browser("4", expiresAtMs: 2_000)
        world.listing = .requests([older, newer])
        let coordinator = world.coordinator()
        await coordinator.refreshApprovals()
        XCTAssertEqual(coordinator.approval?.pending, newer)
        XCTAssertEqual(coordinator.approval?.replacesClosed, false)
    }

    /// Demande close entre-temps : la liste est relue et la suivante s'affiche, à revérifier ;
    /// rien n'est servi sans un nouveau « C'est moi ».
    func testClosedApprovalOffersTheNextOpenRequest() async {
        let world = World()
        let closed = Self.browser("3", expiresAtMs: 1_000), next = Self.browser("4", expiresAtMs: 2_000)
        world.listing = .requests([closed])
        let coordinator = world.coordinator()
        await coordinator.refreshApprovals()
        world.approveOutcome = .closed
        world.listing = .requests([next])
        await coordinator.approve()
        XCTAssertEqual(world.approved, [closed.requestId])
        XCTAssertEqual(world.removed, [closed.requestId])
        XCTAssertEqual(coordinator.approval, .init(pending: next, phase: .ready, replacesClosed: true))
    }

    /// Demande close et aucune autre : « Cette demande n'est plus ouverte. »
    func testClosedApprovalWithoutAnotherRequestSaysSo() async {
        let world = World()
        world.listing = .requests([Self.pending])
        let coordinator = world.coordinator()
        await coordinator.refreshApprovals()
        world.approveOutcome = .closed
        world.listing = .requests([])
        await coordinator.approve()
        XCTAssertEqual(coordinator.approval, .init(pending: Self.pending, phase: .closed))
    }

    /// « Pas maintenant » : plus présentée avant le prochain lancement.
    func testPostponedApprovalIsNotShownAgain() async {
        let world = World()
        world.listing = .requests([Self.pending])
        let coordinator = world.coordinator()
        await coordinator.refreshApprovals()
        coordinator.closeApproval()
        await coordinator.refreshApprovals()
        XCTAssertNil(coordinator.approval)
    }

    /// §5.3 point 2 : après la synchro, une passkey du compte passe avant « C'est moi ».
    func testPasskeyComesBeforeTheRequest() async {
        let world = World()
        world.hasPasskey = true
        let coordinator = world.coordinator()
        coordinator.historyKeyMissing(hkPubB64: "hk")
        await settle(coordinator)
        XCTAssertEqual(world.starts, 0)
        XCTAssertEqual(coordinator.requester?.phase, .passkey)
        XCTAssertTrue(coordinator.showsHistoryBanner)
        coordinator.openRequester()

        world.passkeyOutcomes = [.present(hkPubB64: "hk")]
        await coordinator.usePasskey()
        XCTAssertEqual(world.passkeyUses, 1)
        XCTAssertEqual(world.continued, 1)
        XCTAssertEqual(world.starts, 0)
        XCTAssertEqual(coordinator.requester?.phase, .received)
    }

    /// Passkey périmée ou annulée : l'écran reste, « Valider depuis un autre appareil » ouvre la demande.
    func testStalePasskeyFallsBackToARequest() async {
        let world = World()
        world.hasPasskey = true
        let coordinator = world.coordinator()
        coordinator.historyKeyMissing(hkPubB64: "hk")
        await settle(coordinator)
        world.passkeyOutcomes = [.cancelled, .older]
        await coordinator.usePasskey()
        XCTAssertEqual(coordinator.requester?.phase, .passkey)
        XCTAssertNil(coordinator.requester?.passkeyIssue)
        await coordinator.usePasskey()
        XCTAssertEqual(coordinator.requester?.passkeyIssue, .older)
        XCTAssertEqual(world.continued, 0)

        await coordinator.askAnotherDevice()
        XCTAssertEqual(world.starts, 1)
        XCTAssertEqual(coordinator.requester?.phase, .waiting)
    }

    // MARK: Écran unique et invitation passkey (§5.5 r22)

    /// Après « C'est moi » ou une passkey d'un autre appareil, l'écran propose aussitôt la passkey
    /// locale ; un appui la crée, puis l'invitation tombe.
    func testReceivedScreenOffersTheLocalPasskeyAtOnce() async {
        let world = World()
        world.hasPasskey = true
        let coordinator = world.coordinator()
        coordinator.historyKeyMissing(hkPubB64: "hk")
        await settle(coordinator)
        coordinator.openRequester()
        world.passkeyOutcomes = [.present(hkPubB64: "hk")]
        world.offers = [.create, .none]
        await coordinator.usePasskey()
        XCTAssertEqual(coordinator.requester?.phase, .received)
        XCTAssertEqual(coordinator.passkeyInvitation, .create)
        XCTAssertFalse(coordinator.showsPasskeyBanner, "l'écran la montre, pas le bandeau")

        await coordinator.acceptPasskeyInvitation()
        XCTAssertEqual(world.gestures, [.create])
        XCTAssertEqual(coordinator.passkeyMessage?.text, String(localized: "Ta passkey ouvre maintenant tes messages sur tes autres appareils."))
        XCTAssertEqual(coordinator.passkeyInvitation, .none)
        coordinator.hideRequester()
        XCTAssertNil(coordinator.passkeyMessage, "lu sur l'écran, Messages ne le redit pas")
    }

    /// « Plus tard » : une création ne revient plus (drapeau « déjà proposée ») ; une mise à jour
    /// revient au prochain lancement seulement.
    func testLaterOnTheInvitation() async {
        let world = World()
        let coordinator = world.coordinator()
        world.offers = [.create]
        await coordinator.refreshPasskeyInvitation()
        XCTAssertTrue(coordinator.showsPasskeyBanner)
        coordinator.postponePasskeyInvitation()
        XCTAssertTrue(world.creationDismissed)
        world.offers = [.create]
        await coordinator.refreshPasskeyInvitation()
        XCTAssertEqual(coordinator.passkeyInvitation, .none)

        world.offers = [.update(credentialIds: ["AQID"])]
        await coordinator.refreshPasskeyInvitation()
        XCTAssertEqual(coordinator.passkeyInvitation, .update(credentialIds: ["AQID"]))
        coordinator.postponePasskeyInvitation()
        world.offers = [.update(credentialIds: ["AQID"])]
        await coordinator.refreshPasskeyInvitation()
        XCTAssertEqual(coordinator.passkeyInvitation, .none)
        coordinator.reset()
        world.offers = [.update(credentialIds: ["AQID"])]
        await coordinator.refreshPasskeyInvitation()
        XCTAssertEqual(coordinator.passkeyInvitation, .update(credentialIds: ["AQID"]))

        // H1 : un appareil récent n'est pas invité à mettre à jour.
        world.offers = [.updateTomorrow]
        await coordinator.refreshPasskeyInvitation()
        XCTAssertEqual(coordinator.passkeyInvitation, .none)
    }

    /// Un geste refusé (24 h) se dit sans alerte et l'invitation reste lisible.
    func testTooRecentGestureSaysTryTomorrow() async {
        let world = World()
        let coordinator = world.coordinator()
        world.offers = [.update(credentialIds: ["AQID"]), .update(credentialIds: ["AQID"])]
        world.gestureResult = .tooRecent
        await coordinator.refreshPasskeyInvitation()
        await coordinator.acceptPasskeyInvitation()
        XCTAssertEqual(coordinator.passkeyMessage, .problem(String(localized: "Réessaie demain : cet appareil a été ajouté il y a moins de 24 h.")))
    }

    /// Dans l'attente de « C'est moi », la passkey reste à un appui ; sans passkey, rien.
    func testWaitingScreenLeadsBackToThePasskey() async {
        let world = World()
        world.hasPasskey = true
        let coordinator = world.coordinator()
        coordinator.historyKeyMissing(hkPubB64: "hk")
        await settle(coordinator)
        await coordinator.askAnotherDevice()
        XCTAssertEqual(coordinator.requester?.phase, .waiting)
        XCTAssertEqual(coordinator.requester?.passkeyAvailable, true)
        coordinator.usePasskeyInstead()
        XCTAssertEqual(coordinator.requester?.phase, .passkey)

        let plain = World()
        let other = plain.coordinator()
        other.historyKeyMissing(hkPubB64: "hk")
        await settle(other)
        XCTAssertEqual(other.requester?.phase, .waiting)
        other.usePasskeyInstead()
        XCTAssertEqual(other.requester?.phase, .waiting)
    }
}
