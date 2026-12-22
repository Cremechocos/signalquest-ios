import Foundation
import os

enum MessageSyncLog {
    static let logger = Logger(subsystem: "fr.signalquest.ios", category: "MessageSync")
}

/// Déclencheur de synchronisation d'une conversation — parité Android
/// (`MessageSyncEngine.kt`). Le SSE ne porte jamais l'état : il signale qu'un
/// re-sync est nécessaire, le polling delta reste la source de vérité.
enum SyncTrigger: Sendable, Equatable {
    case polling
    case serverEvent
    /// Réaction, vote, édition ou suppression : le delta ne porte pas ces
    /// changements, la conversation relit sa dernière page (SOC-05).
    case stateEvent
    /// Accusé « distribué » ou « lu » d'un participant : seuls les accusés sont
    /// relus, jamais les messages. `userId` est l'auteur annoncé, s'il l'est.
    case receiptsEvent(userId: String?)
    /// Auteurs annoncés par l'événement : le serveur le renvoie aussi à celui qui écrit.
    case typingEvent(userIds: [String])
    case viewingEvent
    /// Un appel vient de se terminer dans la conversation : l'appel annoncé, ou
    /// `nil` si le corps n'a pas pu être lu (la page récente est alors relue).
    case callEvent(CallThreadEvent?)
    /// Le membre a changé la protection de cette conversation sur un de ses appareils.
    case secretPolicyEvent

    /// Le flux ne rejoue pas ce qui est arrivé pendant une coupure (appels terminés,
    /// accusés « distribué » et « lu », état d'une demande) : seul le tick de repli,
    /// qui suit aussi chaque (re)connexion, les relit.
    var catchesUpMissedEvents: Bool { self == .polling }

    /// Événements relayés par le flux de la conversation.
    static let relayedEvents: Set<String> = [
        "update", "message", "read_state", "delivered_state", "feature_sync", "thread_reply",
        "poll_created", "poll_voted", "poll_closed",
        "task_created", "task_updated", "task_completed",
        "mention", "typing", "viewing", "reaction", "call_event"
    ]

    /// Types d'événement (champ `type` du payload) qui changent l'état d'un
    /// message déjà affiché plutôt que d'en ajouter un.
    private static let stateTypes: Set<String> = [
        "message_updated", "message_reaction", "reaction", "message_edited", "message_deleted",
        "message_pinned", "message_unpinned", "poll_created", "poll_voted", "poll_closed"
    ]

    /// Types d'événement qui avancent l'accusé « distribué » ou « lu » d'un participant.
    private static let receiptTypes: Set<String> = ["read_state", "delivered_state"]

    /// Le serveur envoie un événement nommé (ex. `poll_voted`) PUIS un `update`
    /// générique portant le même `type` : on lit le `type` du payload pour ne pas
    /// traiter une réaction comme un nouveau message.
    /// `{ userId, typing: [{ userId, name }] }` : la liste si elle est là, sinon l'auteur.
    static func typingUserIds(in data: String) -> [String] {
        guard let payload = data.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return [] }
        if let typing = object["typing"] as? [[String: Any]] {
            return typing.compactMap { $0["userId"] as? String }
        }
        return (object["userId"] as? String).map { [$0] } ?? []
    }

    var isReceiptsEvent: Bool {
        if case .receiptsEvent = self { return true }
        return false
    }

    static func from(event: String, data: String) -> SyncTrigger {
        let name = event.lowercased()
        if name == "typing" { return .typingEvent(userIds: typingUserIds(in: data)) }
        if name == "viewing" { return .viewingEvent }
        if name == "call_event" {
            let payload = data.data(using: .utf8).flatMap { try? JSONDecoder.signalQuest.decode(CallThreadStreamPayload.self, from: $0) }
            return .callEvent(payload?.call)
        }
        let object = data.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        if object?["feature"] as? String == "secret_policy" { return .secretPolicyEvent }
        if receiptTypes.contains(name) || receiptTypes.contains((object?["type"] as? String)?.lowercased() ?? "") {
            return .receiptsEvent(userId: object?["userId"] as? String)
        }
        if stateTypes.contains(name) { return .stateEvent }
        if let type = (object?["type"] as? String)?.lowercased(), stateTypes.contains(type) {
            return .stateEvent
        }
        return .serverEvent
    }
}

struct MessageSyncEngine: Sendable {
    private let sse: SSEClient
    private let pollInterval: Duration
    private static let minPollInterval: Duration = .seconds(5)
    /// Flux ouvert : un seul delta de sécurité par minute, au cas où un
    /// intermédiaire retiendrait des événements sans couper la connexion.
    static let connectedSafetyInterval: Duration = .seconds(60)

    init(sse: SSEClient, pollInterval: Duration = .seconds(12)) {
        self.sse = sse
        self.pollInterval = pollInterval < Self.minPollInterval ? Self.minPollInterval : pollInterval
    }

    /// Le ticker ne relance un delta que si rien n'a rafraîchi la conversation
    /// depuis l'intervalle : 12 s quand le flux est coupé, une minute quand il vit.
    /// Avant, il sondait toutes les 12 s une conversation calme, même avec un
    /// flux en bonne santé (SOC-43).
    static func shouldPoll(sinceLastRefresh: Duration, sseConnected: Bool, interval: Duration) -> Bool {
        sinceLastRefresh >= (sseConnected ? max(interval, connectedSafetyInterval) : interval)
    }

    /// Fenêtre où un même déclencheur n'en fait qu'un.
    static let coalescingWindow: Duration = .milliseconds(500)

    enum Coalescing: Equatable {
        /// Transmis tout de suite.
        case deliver
        /// Écarté, mais un nouveau message peut être arrivé entre-temps : un seul
        /// rattrapage est rejoué à la fin de la fenêtre.
        case replay(after: Duration)
        /// Écarté (typing, accusés…) : rien à rattraper.
        case drop
    }

    /// Le serveur double certains événements : un même déclencheur reçu dans la
    /// fenêtre n'est pas transmis deux fois, mais un message ou un état n'est jamais perdu.
    static func coalescing(
        _ trigger: SyncTrigger,
        previous: (trigger: SyncTrigger, at: ContinuousClock.Instant)?,
        now: ContinuousClock.Instant
    ) -> Coalescing {
        guard let previous, previous.trigger == trigger, now - previous.at < coalescingWindow else { return .deliver }
        switch trigger {
        case .serverEvent, .stateEvent: return .replay(after: coalescingWindow - (now - previous.at))
        default: return .drop
        }
    }

    /// Fusionne le flux SSE de la conversation et un ticker de polling de repli.
    /// Se termine à l'annulation de la Task consommatrice.
    func refreshEvents(conversationId: String) -> AsyncStream<SyncTrigger> {
        AsyncStream { continuation in
            let clock = ContinuousClock()
            // MSG-PERF-02 — Dernier rafraîchissement : événement serveur traité,
            // delta de rattrapage ou tick de repli.
            let lastRefresh = OSAllocatedUnfairLock<ContinuousClock.Instant>(initialState: clock.now)
            let sseConnected = OSAllocatedUnfairLock(initialState: false)
            let interval = pollInterval
            let sseTask = Task {
                // Le serveur double certains événements (`poll_voted` puis `update`) :
                // un même déclencheur reçu à moins d'une demi-seconde n'en fait qu'un.
                var lastYield: (trigger: SyncTrigger, at: ContinuousClock.Instant)?
                let replayScheduled = OSAllocatedUnfairLock(initialState: false)
                let frames = sse.dataStream(
                    path: "/api/messages/conversations/\(conversationId)/events",
                    keep: SyncTrigger.relayedEvents,
                    onConnectionChange: { connected in
                        sseConnected.withLock { $0 = connected }
                        // Le flux ne rejoue pas ce qui est arrivé pendant la coupure :
                        // un delta de rattrapage à chaque (re)connexion.
                        guard connected else { return }
                        lastRefresh.withLock { $0 = clock.now }
                        continuation.yield(.polling)
                    }
                )
                for await frame in frames {
                    let trigger = SyncTrigger.from(event: frame.event, data: frame.data)
                    // Seuls les événements serveur « rafraîchissent » le compteur de
                    // repli (pas typing/viewing).
                    if trigger == .serverEvent || trigger == .stateEvent || trigger.isReceiptsEvent {
                        lastRefresh.withLock { $0 = clock.now }
                    }
                    let now = clock.now
                    switch Self.coalescing(trigger, previous: lastYield, now: now) {
                    case .drop:
                        continue
                    case .replay(let delay):
                        // Un seul rattrapage en attente : celui-ci couvre aussi les suivants de la fenêtre.
                        let alreadyScheduled = replayScheduled.withLock { (scheduled: inout Bool) -> Bool in
                            let was = scheduled
                            scheduled = true
                            return was
                        }
                        guard !alreadyScheduled else { continue }
                        Task {
                            try? await Task.sleep(for: delay)
                            replayScheduled.withLock { $0 = false }
                            continuation.yield(trigger)
                        }
                        continue
                    case .deliver:
                        lastYield = (trigger, now)
                        continuation.yield(trigger)
                    }
                }
                // Refus définitif (403/404) : le flux s'arrête, le repli reprend seul.
                sseConnected.withLock { $0 = false }
            }
            let pollTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: interval)
                    if Task.isCancelled { break }
                    let now = clock.now
                    let connected = sseConnected.withLock { $0 }
                    let due = lastRefresh.withLock { last -> Bool in
                        guard Self.shouldPoll(sinceLastRefresh: now - last, sseConnected: connected,
                                              interval: interval) else { return false }
                        last = now
                        return true
                    }
                    if due { continuation.yield(.polling) }
                }
            }
            continuation.onTermination = { _ in
                sseTask.cancel()
                pollTask.cancel()
            }
        }
    }
}
