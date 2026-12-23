import Foundation

/// Récap d'un trajet Drive Test à envoyer (MES-14, contrat
/// `coverage-drive-summary-v1`, figé le 05/11) : le trajet apparaît alors dans
/// « Mes trajets » comme ceux d'Android, sans tracé. Aucune position ici.
struct DriveTripSummaryDraft: Codable, Equatable, Sendable {
    /// « ios-drive-<uuid> », tiré au hasard : il devient l'id de la session serveur.
    let clientTripId: String
    let ownerScopeId: String
    let startedAt: Date
    let endedAt: Date
    let distanceMeters: Double
    let testCount: Int
    let bytesUsed: Int
    let stoppedByDataCap: Bool
    /// VPN vu à un moment du trajet : le serveur garde alors le trajet privé.
    let vpnActive: Bool
    let downloadAvgMbps: Double?
    let downloadMaxMbps: Double?
    /// Réseau du trajet, seulement quand tous les tests l'ont vu identique : le
    /// contrat demande de l'omettre plutôt que d'en choisir un.
    let marketCode: String?
    let operatorKey: String?
    /// Ids locaux des speedtests du trajet ; traduits en ids serveur à l'envoi.
    let speedtestClientIds: [UUID]
    let deviceModel: String?
    let osVersion: String?
    let appVersion: String?
    /// Ids serveur déjà liés au dernier envoi réussi, pour ne renvoyer que si
    /// d'autres tests ont été enregistrés depuis.
    var sentServerIdCount: Int? = nil

    static func newTripId() -> String { "ios-drive-\(UUID().uuidString.lowercased())" }

    /// Corps de `POST /api/coverage/session/drive-summary`.
    func body(serverSpeedtestIds: [String]) -> [String: Any] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        var body: [String: Any] = [
            "clientTripId": clientTripId,
            "startedAt": formatter.string(from: startedAt),
            "endedAt": formatter.string(from: endedAt),
            "distanceMeters": Int(max(0, distanceMeters).rounded()),
            "testCount": testCount,
            "bytesUsed": max(0, bytesUsed),
            "stoppedByDataCap": stoppedByDataCap,
            "vpnActive": vpnActive,
            // Sans test, pas de débit : null, comme le contrat l'attend.
            "downloadAvgMbps": testCount > 0 ? (downloadAvgMbps as Any? ?? NSNull()) : NSNull(),
            "downloadMaxMbps": testCount > 0 ? (downloadMaxMbps as Any? ?? NSNull()) : NSNull(),
            "speedtestIds": serverSpeedtestIds,
        ]
        if let marketCode, let operatorKey {
            body["operator"] = ["marketCode": marketCode, "operatorKey": operatorKey]
        }
        if let deviceModel { body["deviceModel"] = deviceModel }
        if let osVersion { body["osVersion"] = osVersion }
        if let appVersion { body["appVersion"] = appVersion }
        return body
    }
}

struct DriveTripSummaryResponse: Decodable, Equatable, Sendable {
    let sessionId: String?
    let created: Bool?
    let linkedSpeedtests: Int?
    let ignoredSpeedtests: Int?
}

/// File des récaps de trajet, par compte, rejouée jusqu'à l'envoi.
///
/// L'envoi est idempotent côté serveur (même `clientTripId` → 200 et récap
/// réécrit) : on peut le rejouer après une coupure, et le renvoyer quand des
/// speedtests restés en file locale ont fini par recevoir leur id serveur.
actor DriveTripSummaryService {
    /// Au-delà, un trajet non envoyé (ou dont des tests n'ont jamais reçu d'id)
    /// n'est plus rejoué.
    static let maxAge: TimeInterval = 7 * 24 * 60 * 60
    static let maxQueued = 20

    private let api: APIClientProtocol
    private let serverId: @Sendable (UUID) async -> String?
    private let defaults: UserDefaults
    private let now: @Sendable () -> Date
    private let checkpointDirectory: URL
    private var flushing = false
    /// Trajets suivis par ce processus : leur brouillon n'est jamais clos par un
    /// `flush` (ils tournent encore), et une écriture tardive d'un trajet terminé
    /// est ignorée.
    private var activeTripIds: Set<String> = []
    private var finishedTripIds: Set<String> = []
    private var deletedTripIds: Set<String> = []
    private var lastRevision: [String: Int] = [:]

    init(
        api: APIClientProtocol,
        serverId: @escaping @Sendable (UUID) async -> String?,
        defaults: UserDefaults = .standard,
        now: @escaping @Sendable () -> Date = { Date() },
        checkpointDirectory: URL? = nil
    ) {
        self.api = api
        self.serverId = serverId
        self.defaults = defaults
        self.now = now
        self.checkpointDirectory = checkpointDirectory ?? Self.defaultCheckpointDirectory
    }

    private static var defaultCheckpointDirectory: URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("DriveTripCheckpoints", isDirectory: true)
    }

    private static func storageKey(_ namespace: String) -> String { "drive_trip_summary_outbox.\(namespace)" }
    private static func checkpointName(_ namespace: String) -> String { "drive-trip.\(namespace).json" }

    private var storageKey: String { Self.storageKey(LocalAccountScope.storageNamespace) }

    /// Déconnexion voulue ou compte supprimé : récaps en attente et brouillon de trajet du compte.
    nonisolated static func erase(ownerScopeId: String) {
        let namespace = LocalAccountScope.storageNamespace(for: ownerScopeId)
        UserDefaults.standard.removeObject(forKey: storageKey(namespace))
        try? FileManager.default.removeItem(at: defaultCheckpointDirectory.appendingPathComponent(checkpointName(namespace)))
    }

    /// Trajet encore en cours : son brouillon seul existe, la déconnexion l'effacerait.
    func runningCount(ownerScopeId: String) -> Int {
        guard let draft = checkpoint(), draft.ownerScopeId == ownerScopeId else { return 0 }
        return activeTripIds.contains(draft.clientTripId) ? 1 : 0
    }

    /// Trajets du compte pas encore partis, trajet interrompu compris.
    func pendingCount(ownerScopeId: String) -> Int {
        recoverInterruptedTrip()
        return queued().filter { $0.ownerScopeId == ownerScopeId }.count
    }

    func queued() -> [DriveTripSummaryDraft] {
        defaults.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode([DriveTripSummaryDraft].self, from: $0) } ?? []
    }

    private func store(_ drafts: [DriveTripSummaryDraft]) {
        if drafts.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else if let data = try? JSONEncoder().encode(drafts) {
            defaults.set(data, forKey: storageKey)
        }
    }

    func enqueue(_ draft: DriveTripSummaryDraft) {
        var drafts = queued().filter { $0.clientTripId != draft.clientTripId }
        drafts.append(draft)
        store(Array(drafts.suffix(Self.maxQueued)))
    }

    // MARK: - Brouillon du trajet en cours (TRJ-1)

    /// Un seul brouillon par compte : le trajet en cours, réécrit au fil de la route.
    private var checkpointURL: URL {
        checkpointDirectory.appendingPathComponent(Self.checkpointName(LocalAccountScope.storageNamespace))
    }

    func checkpoint() -> DriveTripSummaryDraft? {
        (try? Data(contentsOf: checkpointURL))
            .flatMap { try? JSONDecoder().decode(DriveTripSummaryDraft.self, from: $0) }
    }

    /// Garde l'état du trajet en cours sur le disque (écriture atomique). Le
    /// brouillon est un récap complet dont la fin est le dernier point gardé.
    /// `revision` croît à chaque appel : une écriture arrivée en retard est ignorée.
    func saveCheckpoint(_ draft: DriveTripSummaryDraft, revision: Int) {
        guard !finishedTripIds.contains(draft.clientTripId),
              revision > (lastRevision[draft.clientTripId] ?? 0),
              draft.ownerScopeId == LocalAccountScope.currentOwnerScopeId,
              let data = try? JSONEncoder().encode(draft) else { return }
        // Un seul brouillon par compte : celui d'un trajet interrompu est clos avant d'être remplacé.
        if lastRevision[draft.clientTripId] == nil { recoverInterruptedTrip() }
        do {
            try FileManager.default.createDirectory(at: checkpointDirectory, withIntermediateDirectories: true)
            try data.write(to: checkpointURL, options: .atomic)
            lastRevision[draft.clientTripId] = revision
            activeTripIds.insert(draft.clientTripId)
        } catch {
            // Le brouillon est un filet de sécurité : l'arrêt normal reste la voie principale.
        }
    }

    /// Arrêt normal : le récap final part en file et le brouillon disparaît, dans
    /// la même étape, pour qu'aucun trajet ne soit clos deux fois.
    func complete(_ draft: DriveTripSummaryDraft) {
        enqueue(draft)
        discardCheckpoint(clientTripId: draft.clientTripId)
    }

    /// Trajet vide ou abandonné : plus rien à garder.
    func discardCheckpoint(clientTripId: String) {
        finishedTripIds.insert(clientTripId)
        activeTripIds.remove(clientTripId)
        if checkpoint()?.clientTripId == clientTripId {
            try? FileManager.default.removeItem(at: checkpointURL)
        }
    }

    /// Trajet effacé par le membre : son récap ne part plus, même si un envoi est en train de se préparer.
    func discardTrip(clientTripId: String) {
        deletedTripIds.insert(clientTripId)
        remove(clientTripId)
        discardCheckpoint(clientTripId: clientTripId)
    }

    /// Clôt le trajet interrompu (app fermée par iOS, plantage) : il rejoint la
    /// file comme un trajet arrêté normalement, avec la distance et la durée du
    /// dernier point gardé. Un trajet suivi par ce processus n'est pas touché.
    @discardableResult
    func recoverInterruptedTrip() -> Bool {
        guard let draft = checkpoint(),
              !activeTripIds.contains(draft.clientTripId),
              !finishedTripIds.contains(draft.clientTripId) else { return false }
        defer { try? FileManager.default.removeItem(at: checkpointURL) }
        guard draft.ownerScopeId == LocalAccountScope.currentOwnerScopeId,
              !queued().contains(where: { $0.clientTripId == draft.clientTripId }),
              draft.testCount > 0 || draft.distanceMeters >= 50 else { return false }
        enqueue(draft)
        return true
    }

    /// Envoie ce qui attend. Une erreur passagère (réseau, 401, 426, 429, 5xx)
    /// garde le récap ; un refus définitif (400, 409) l'abandonne, il ne passerait
    /// jamais.
    func flush() async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        let owner = LocalAccountScope.currentOwnerScopeId
        guard owner != "guest" else { return }
        recoverInterruptedTrip()
        let current = now()
        for draft in queued() {
            guard draft.ownerScopeId == owner else { continue }
            guard current.timeIntervalSince(draft.endedAt) <= Self.maxAge else {
                remove(draft.clientTripId)
                // Déjà reçu par le serveur, il ne manquait que des tests : rien à annoncer.
                if draft.sentServerIdCount == nil {
                    SQReturnedSubmission.announce(
                        title: String(localized: "Trajet non envoyé"),
                        body: String(localized: "Un trajet est resté plus de 7 jours sans partir : il n’apparaîtra pas dans tes trajets.")
                    )
                }
                continue
            }
            var serverIds: [String] = []
            for clientId in draft.speedtestClientIds {
                if let id = await serverId(clientId) { serverIds.append(id) }
            }
            // L'acteur est réentrant : le trajet a pu être effacé pendant la lecture des ids.
            guard !deletedTripIds.contains(draft.clientTripId) else { continue }
            if let sent = draft.sentServerIdCount, serverIds.count <= sent { continue }
            do {
                let body = try JSONSerialization.data(withJSONObject: draft.body(serverSpeedtestIds: serverIds))
                _ = try await api.request(
                    APIEndpoint(
                        path: "/api/coverage/session/drive-summary",
                        method: .post,
                        headers: ["Content-Type": "application/json"],
                        body: body,
                        idempotencyKey: "\(draft.clientTripId)-\(serverIds.count)"
                    ),
                    as: DriveTripSummaryResponse.self
                )
                if serverIds.count >= draft.speedtestClientIds.count {
                    remove(draft.clientTripId)
                } else {
                    // Des tests attendent encore leur id : on renverra quand ils l'auront.
                    update(draft.clientTripId) { $0.sentServerIdCount = serverIds.count }
                }
            } catch let APIError.http(status, _, _, _, _) where status == 400 || status == 409 {
                remove(draft.clientTripId)
            } catch {
                // Passager : on réessaiera au prochain passage.
                continue
            }
        }
    }

    private func remove(_ clientTripId: String) {
        store(queued().filter { $0.clientTripId != clientTripId })
    }

    private func update(_ clientTripId: String, _ change: (inout DriveTripSummaryDraft) -> Void) {
        store(queued().map { draft in
            guard draft.clientTripId == clientTripId else { return draft }
            var copy = draft
            change(&copy)
            return copy
        })
    }
}
