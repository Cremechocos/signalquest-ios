import Foundation
import os

/// Journal radio du compte : lecture incrémentale, balayage du catalogue, et
/// résolution d'une hypothèse de site à la demande.
///
/// iOS est en LECTURE SEULE sur ce journal : il ne pousse jamais (`push` reste
/// l'affaire d'Android, qui capte). Il lit, il agrège en sites, il demande au
/// serveur lesquels sont déjà identifiés — et il n'attribue rien de lui-même.
protocol RadioLogsServicing: Sendable {
    /// Instantané local, sans réseau (affichage immédiat à l'ouverture).
    func cachedSnapshot() -> RadioLogSnapshot
    /// Rattrape le journal depuis la position du curseur local. Émet un instantané
    /// à chaque page pour que la liste se remplisse au fil de l'eau.
    func syncStream() -> AsyncStream<RadioLogSyncProgress>
    /// Statuts d'identification encore FRAIS, sans réseau.
    func cachedSiteStates() -> [String: RadioLogSiteState]
    /// Supports proposés par la dernière vérification, encore frais, sans réseau.
    func cachedSiteProposals() -> [String: RadioLogSiteHypothesis]
    /// Qui a validé chaque site identifié et quand (C18), encore frais, sans réseau.
    func cachedSiteProvenances() -> [String: RadioLogIdentificationProvenance]
    /// Persiste une identification faite par l'utilisateur, pour qu'elle survive au retour sur
    /// l'écran — le balayage n'en sait rien tant qu'il n'a pas retourné ce site.
    func markIdentified(siteKey: String, siteId: String)
    /// L'identification vient d'être retirée ou supprimée : le site est de nouveau à identifier.
    func markWithdrawn(siteKey: String)
    /// Balaie le catalogue par fenêtres, en émettant chaque fenêtre résolue.
    func scanStream(sites: [RadioLogSite]) -> AsyncStream<RadioLogScanUpdate>
    /// Hypothèse de site pour UN site non identifié — charge complète, position
    /// comprise. Coûteuse : réservée à l'écran où l'on regarde un site à la fois.
    /// `nil` = le serveur n'a pas de piste ; une erreur = la piste n'a pas pu être demandée.
    func hypothesis(for site: RadioLogSite) async throws -> RadioLogSiteHypothesis?
    /// TA-VISION : les relevés du nœud étiquetés par le serveur et les antennes classées par
    /// les anneaux TA. Une erreur = classement indisponible : l'écran revient au tracé local.
    func taCandidates(for site: RadioLogSite) async throws -> RadioLogTaCandidates
    /// Supports où l'opérateur du relevé peut être déclaré (OP-DECL-1 lot 1b), par identify/quick :
    /// le repli quand la route TA est refusée (403 PREMIUM_REQUIRED) ou indisponible.
    func declarableCandidates(for site: RadioLogSite) async throws -> [RadioLogDeclarableCandidate]
    /// Purge serveur du journal. Jamais gatée côté serveur : révoquer son
    /// consentement doit toujours aboutir.
    func purge() async throws
    /// Efface le cache local (journal + statuts).
    func clearLocalCache()
}

/// Une fenêtre de balayage résolue : le statut de chaque site, et pour les sites non
/// identifiés le support que le serveur propose, quand il en propose un. La
/// proposition vient de la MÊME réponse que le statut : aucun appel de plus.
extension RadioLogsServicing {
    func cachedSiteProvenances() -> [String: RadioLogIdentificationProvenance] { [:] }
    /// Sans serveur (aperçus, doublures de test) : classement indisponible.
    func taCandidates(for site: RadioLogSite) async throws -> RadioLogTaCandidates {
        throw URLError(.unsupportedURL)
    }
    func declarableCandidates(for site: RadioLogSite) async throws -> [RadioLogDeclarableCandidate] { [] }
}

struct RadioLogScanUpdate: Sendable, Equatable {
    var states: [String: RadioLogSiteState] = [:]
    var proposals: [String: RadioLogSiteHypothesis] = [:]
    /// Qui a validé et quand, pour les sites identifiés (C18).
    var provenances: [String: RadioLogIdentificationProvenance] = [:]
}

/// Avancement d'un rattrapage.
struct RadioLogSyncProgress: Sendable {
    let snapshot: RadioLogSnapshot
    /// Lignes reçues depuis le début du rattrapage (recouvrements compris).
    let received: Int
    let hasMore: Bool
    let readOnly: Bool
    /// Renseigné sur le DERNIER événement quand le rattrapage s'est interrompu.
    /// Un flux qui se termine sans rien dire laisserait l'écran afficher un
    /// journal tronqué comme s'il était complet.
    let failure: RadioLogSyncFailure?

    init(
        snapshot: RadioLogSnapshot,
        received: Int,
        hasMore: Bool,
        readOnly: Bool,
        failure: RadioLogSyncFailure? = nil
    ) {
        self.snapshot = snapshot
        self.received = received
        self.hasMore = hasMore
        self.readOnly = readOnly
        self.failure = failure
    }
}

/// Cause d'interruption d'un rattrapage, à présenter différemment à l'écran.
enum RadioLogSyncFailure: Sendable, Equatable {
    /// Refus de DROIT (403) : la sauvegarde cloud est réservée au Premium. Ce
    /// n'est pas un incident, et l'afficher comme tel serait mensonger.
    case premiumRequired(String)
    case network(String)
}

final class RadioLogsService: RadioLogsServicing, @unchecked Sendable {
    private let api: APIClient
    private let store: RadioLogStoring
    private let statusStore: RadioLogSiteStatusStoring
    private let logger = Logger(subsystem: "fr.signalquest.ios", category: "RadioLogs")

    /// Taille de page du `pull`. Le serveur plafonne à 1 000 ; on prend le maximum
    /// parce que le rattrapage initial porte sur des dizaines de milliers de lignes.
    private let pullLimit = 1000
    /// Sites par fenêtre du balayage. La route plafonne à 200 : 150 laisse la marge
    /// qu'Android s'est donnée après avoir pris des 413 en pleine passe.
    private let scanWindow = 150
    /// Fenêtres de balayage en vol. Trois : chacune coûte cher au serveur, qui y
    /// rejoue la résolution item par item.
    private let scanWindowsInFlight = 3
    /// Fraîcheur du cache de statut — DISSYMÉTRIQUE, parce que les deux verdicts
    /// ne vieillissent pas pareil.
    ///
    /// Un site IDENTIFIÉ ne redevient pas inconnu : sa validation reste en base.
    /// Le revérifier n'apprend rien, et sur un catalogue de 5 700 sites c'est une
    /// quarantaine de requêtes pour confirmer ce qu'on savait. Sept jours.
    ///
    /// Un site NON identifié, lui, peut devenir identifié à tout moment —
    /// quelqu'un d'autre le fait, ou soi-même depuis un autre appareil. Vingt-
    /// quatre heures, pour que l'information arrive sans marteler le serveur.
    ///
    /// Avant : trente minutes pour les deux, donc un balayage COMPLET à chaque
    /// ouverture passé ce délai. C'est ce que l'utilisateur ressentait.
    private let identifiedTtlMs = 7 * 24 * 60 * 60 * 1000
    private let unidentifiedTtlMs = 24 * 60 * 60 * 1000
    private static let maxPlausibleSiteDistanceMeters = 100_000.0

    /// Recul appliqué au curseur STOCKÉ avant de reprendre un rattrapage. Il
    /// s'ajoute à celui du serveur : un rattrapage repris des jours plus tard ne
    /// doit pas manquer une ligne committée hors ordre juste après le dernier
    /// passage. Le surcoût est nul, l'application étant idempotente.
    private let resumeRewind: TimeInterval = 60

    init(
        api: APIClient,
        store: RadioLogStoring = RadioLogStore(),
        statusStore: RadioLogSiteStatusStoring = RadioLogSiteStatusStore()
    ) {
        self.api = api
        self.store = store
        self.statusStore = statusStore
    }

    private func nowMs() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

    // MARK: - Lecture incrémentale

    func cachedSnapshot() -> RadioLogSnapshot { store.load() }

    func syncStream() -> AsyncStream<RadioLogSyncProgress> {
        AsyncStream { continuation in
            let task = Task { [weak self] in
                guard let self else { continuation.finish(); return }
                await self.runSync(emitting: continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Rattrapage complet.
    ///
    /// Les pages sont appliquées EN MÉMOIRE et diffusées au fil de l'eau — la
    /// liste se remplit pendant le rattrapage — mais le disque n'est écrit
    /// qu'une fois, à la fin. Le journal du compte de test pèse ~2 Mo : écrire à
    /// chaque page, c'est seize décodages et seize encodages de 2 Mo pour un
    /// seul rattrapage, payés pendant que l'utilisateur regarde l'écran.
    private func runSync(emitting continuation: AsyncStream<RadioLogSyncProgress>.Continuation) async {
        let initial = store.load()
        var cursor = initial.cursor.map {
            // Recul de reprise : on repart un peu avant la dernière position connue.
            RadioLogCursor(sinceAt: $0.sinceAt.addingTimeInterval(-resumeRewind), sinceId: $0.sinceId)
        }
        var entries = initial.entries
        var incoming: [RadioLogEntry] = []
        var lastCursor = initial.cursor
        var seenKeys = Set<String>()
        var received = 0
        var readOnly = false
        var completed = false
        var failure: RadioLogSyncFailure?

        while !Task.isCancelled {
            let page: RadioLogPullPage
            do {
                page = try await pull(cursor: cursor)
            } catch {
                if error.isCancellation { break }
                logger.error("pull échoué: \(error.localizedDescription, privacy: .public)")
                if case let RadioLogSyncError.premiumRequired(message) = error {
                    failure = .premiumRequired(message)
                } else {
                    failure = .network(error.localizedDescription)
                }
                break
            }

            readOnly = page.readOnly
            received += page.items.count
            incoming.append(contentsOf: page.items)
            entries = RadioLogStore.applying(incoming: page.items, to: entries)
            if let next = page.nextCursor { lastCursor = next }

            // Progression réelle : combien de lignes de cette page n'avaient pas
            // déjà été vues DANS CE RATTRAPAGE. Le serveur utilise un keyset strict ;
            // l'absence totale de nouveauté signale donc un curseur bloqué.
            let freshCount = page.items.reduce(into: 0) { count, entry in
                if seenKeys.insert(entry.dedupeKey).inserted { count += 1 }
            }

            continuation.yield(
                RadioLogSyncProgress(
                    snapshot: RadioLogSnapshot(entries: entries, cursor: lastCursor, lastSyncedAtMs: initial.lastSyncedAtMs),
                    received: received,
                    hasMore: page.hasMore,
                    readOnly: readOnly
                )
            )

            guard page.hasMore else {
                completed = true
                break
            }

            guard let next = page.nextCursor else {
                logger.error("pagination sans curseur suivant — rattrapage interrompu")
                failure = .network(String(localized: "Le serveur a renvoyé une pagination incomplète : synchronisation interrompue."))
                break
            }

            if freshCount == 0 || next == cursor {
                logger.error("curseur bloqué — rattrapage interrompu")
                failure = .network(String(localized: "Le serveur renvoie toujours les mêmes relevés : synchronisation incomplète."))
                break
            }
            cursor = next
        }

        // Écriture UNIQUE. Y compris après un échec en cours de route : les pages
        // déjà reçues sont bonnes, les jeter obligerait à tout retélécharger au
        // prochain essai.
        guard !incoming.isEmpty || failure != nil || completed else { return }
        let snapshot = store.merge(
            incoming: incoming,
            cursor: lastCursor,
            nowMs: nowMs(),
            markSynced: completed
        )
        continuation.yield(
            RadioLogSyncProgress(
                snapshot: snapshot,
                received: received,
                hasMore: false,
                readOnly: readOnly,
                failure: failure
            )
        )
    }

    /// Une page du journal.
    ///
    /// La pagination est strictement keysetée par `(updatedAt, id)`. Le curseur
    /// est donc transmis tel quel : aucune compensation temporelle locale ne
    /// doit pouvoir créer un trou entre deux pages.
    private func pull(cursor: RadioLogCursor?) async throws -> RadioLogPullPage {
        var query = [URLQueryItem(name: "limit", value: String(pullLimit))]
        if let cursor {
            query.append(URLQueryItem(name: "sinceAt", value: cursor.sinceAtParameter))
            query.append(URLQueryItem(name: "sinceId", value: cursor.sinceId))
        }
        do {
            return try await api.request(
                APIEndpoint(path: "/api/android/radio-logs/pull", query: query),
                as: RadioLogPullPage.self
            )
        } catch let APIError.http(status, code, _, _, _) where status == 403 && code == "PREMIUM_REQUIRED" {
            // Refus de DROIT, pas incident réseau : la page doit le dire autrement.
            // Seul ce code parle de Premium ; un autre 403 (e-mail non vérifié…)
            // garde son propre message (TRX-34).
            throw RadioLogSyncError.premiumRequired(
                String(localized: "La sauvegarde du journal radio est réservée aux membres Premium.")
            )
        }
    }

    func purge() async throws {
        try await api.request(APIEndpoint(path: "/api/android/radio-logs/all", method: .delete))
        clearLocalCache()
    }

    func clearLocalCache() {
        store.clear()
        statusStore.clear()
    }

    // MARK: - Balayage du catalogue

    func cachedSiteStates() -> [String: RadioLogSiteState] {
        statusStore.fresh(
            identifiedTtlMs: identifiedTtlMs,
            unidentifiedTtlMs: unidentifiedTtlMs,
            nowMs: nowMs()
        )
    }

    func cachedSiteProposals() -> [String: RadioLogSiteHypothesis] {
        statusStore.freshProposals(unidentifiedTtlMs: unidentifiedTtlMs, nowMs: nowMs())
    }

    func cachedSiteProvenances() -> [String: RadioLogIdentificationProvenance] {
        statusStore.freshProvenances(identifiedTtlMs: identifiedTtlMs, nowMs: nowMs())
    }

    /// Inscrit une identification que L'UTILISATEUR vient de faire.
    ///
    /// Sans cela, le statut ne vivait qu'en mémoire : le magasin n'était alimenté que par le
    /// balayage, donc la liste réaffichait « Non identifié » dès qu'elle relisait le cache —
    /// au retour sur l'écran, au rafraîchissement, au redémarrage. L'utilisateur voyait son
    /// travail disparaître alors que le serveur l'avait bien accepté.
    ///
    /// On n'attend pas la confirmation d'un balayage : l'écriture serveur a déjà réussi (on
    /// tient son `siteId`), et le prochain scan ne ferait que reconfirmer ce qu'on sait.
    func markIdentified(siteKey: String, siteId: String) {
        // Le geste vient du membre : « Par toi », vérifié à l'instant, comme le servira quick.
        let now = nowMs()
        statusStore.merge(
            [siteKey: .identified(siteId: siteId)],
            proposals: [:],
            provenances: [siteKey: RadioLogIdentificationProvenance(
                kind: .mine,
                lastHumanValidatedAt: Date(timeIntervalSince1970: Double(now) / 1000)
            )],
            nowMs: now
        )
    }

    func markWithdrawn(siteKey: String) {
        statusStore.merge([siteKey: .unidentified], nowMs: nowMs())
    }

    /// Balaie les sites par fenêtres concurrentes bornées.
    ///
    /// Le lot reste borné, mais chaque item transporte la preuve disponible :
    /// PLMN exact, position médiane et cellule représentative. Un gNB logique
    /// seul ne peut pas désigner un site physique.
    func scanStream(sites: [RadioLogSite]) -> AsyncStream<RadioLogScanUpdate> {
        AsyncStream { continuation in
            let task = Task { [weak self] in
                guard let self else { continuation.finish(); return }
                let windows = sites.chunked(into: self.scanWindow)
                await withTaskGroup(of: RadioLogScanUpdate.self) { group in
                    var iterator = windows.makeIterator()
                    var inFlight = 0
                    for _ in 0..<self.scanWindowsInFlight {
                        guard let window = iterator.next() else { break }
                        group.addTask { await self.scanWindow(window) }
                        inFlight += 1
                    }
                    while inFlight > 0, let resolved = await group.next() {
                        inFlight -= 1
                        if Task.isCancelled { break }
                        if !resolved.states.isEmpty {
                            self.statusStore.merge(
                                resolved.states,
                                proposals: resolved.proposals,
                                provenances: resolved.provenances,
                                nowMs: self.nowMs()
                            )
                            continuation.yield(resolved)
                        }
                        if let window = iterator.next() {
                            group.addTask { await self.scanWindow(window) }
                            inFlight += 1
                        }
                    }
                    group.cancelAll()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func scanWindow(_ window: [RadioLogSite]) async -> RadioLogScanUpdate {
        // Un nœud sans PLMN exact n'est pas une recherche mondiale : l'API
        // historique pourrait appliquer son marché par défaut. Il reste lisible,
        // mais aucune réponse ne doit lui fabriquer un rattachement.
        let eligible = window.filter(\.isCheckable)
        guard !eligible.isEmpty else { return RadioLogScanUpdate() }
        let items = eligible.map(Self.batchItem)
        do {
            let response: QuickIdentifyBatchResponse = try await api.requestJSON(
                "/api/android/map/identify/quick/batch",
                method: .post,
                body: QuickIdentifyBatchRequest(items: items)
            )
            let byId = Dictionary(
                response.results.compactMap { result -> (String, QuickIdentifyBatchResult)? in
                    guard let id = result.id else { return nil }
                    return (id, result)
                },
                uniquingKeysWith: { first, _ in first }
            )
            // Un statut pour CHAQUE site demandé, non trouvés compris. Ne rien
            // rendre pour un site le laisserait « jamais vérifié » et le ferait
            // revenir à la passe suivante, indéfiniment.
            return eligible.reduce(into: RadioLogScanUpdate()) { update, site in
                let resolution = byId[site.id]?.result
                let state = Self.state(from: resolution, site: site)
                update.states[site.id] = state
                if state.isUnidentified, let resolution, let proposal = Self.proposal(from: resolution) {
                    update.proposals[site.id] = proposal
                }
                if state.isIdentified, let provenance = resolution?.provenance {
                    update.provenances[site.id] = provenance
                }
            }
        } catch {
            // Fenêtre en échec : on n'écrit RIEN plutôt qu'un « non identifié »
            // qui serait un mensonge. Ces sites repasseront au balayage suivant.
            if !error.isCancellation {
                logger.error("fenêtre de balayage échouée: \(error.localizedDescription, privacy: .public)")
            }
            return RadioLogScanUpdate()
        }
    }

    static func batchItem(for site: RadioLogSite) -> QuickIdentifyBatchItem {
        let cell = site.quickIdentifyCell
        return QuickIdentifyBatchItem(
            id: site.id,
            operator: site.resolvedOperatorKey,
            market: site.resolvedMarketCode,
            observedPlmn: site.observedPlmn,
            mcc: site.mcc,
            mnc: site.mnc,
            enb: site.kind == .enb ? site.node : nil,
            gnb: site.kind == .gnb ? site.node : nil,
            pci: cell?.pci.map(String.init),
            cellId: cell?.eciCellId,
            ci: cell?.ci.map(String.init),
            lat: site.latitude,
            lng: site.longitude,
            band: site.band,
            earfcn: site.earfcn,
            tech: site.techLabel
        )
    }

    /// Un eNB validé peut identifier l'ancre LTE. Un gNB, lui, est un nœud
    /// logique potentiellement multi-site : il exige en plus une cellule/PCI
    /// reconnue. Les réponses ambiguës, non résolues ou physiquement absurdes
    /// restent toujours non identifiées.
    static func state(from resolution: QuickIdentifyResolution?, site: RadioLogSite) -> RadioLogSiteState {
        guard site.observedPlmn != nil else { return .unchecked }
        guard let resolution, resolution.found == true else { return .unidentified }
        guard !resolution.isAmbiguousOrUnresolved else { return .unidentified }
        if let distance = resolution.distanceMeters,
           distance > maxPlausibleSiteDistanceMeters {
            return .unidentified
        }
        guard let siteId = resolution.canonicalSiteId ?? resolution.siteId, !siteId.isEmpty else {
            return .unidentified
        }

        // Position calculée (multilatération TA ou centroïde) : jamais une identification,
        // et pas de fiche à lire pour un id `estimated:…` (Android, LG2 ; décision du 16/11).
        // Seule une estimation qui porte sur CE nœud est annoncée comme telle.
        if resolution.isEstimatedPosition {
            guard resolution.matchesNode(site) || resolution.matchedRadio.isEmpty else { return .unidentified }
            return .estimated(uncertaintyMeters: resolution.positionUncertaintyMeters)
        }

        // « À confirmer » (AUDIT-ID-1 lot 3, comme Android) : quand le serveur demande une
        // confirmation (validation automatique sans geste humain, site d'un autre opérateur,
        // hypothèse Belgique ou Suisse), le site n'est jamais « Identifié », même si le nœud
        // figure dans `matchedRadio`. La ligne garde la piste et son bouton « Confirmer ».
        if resolution.requiresUserConfirmation == true { return .unidentified }

        if resolution.matchesNode(site) {
            if site.kind == .gnb && !resolution.matchesPhysicalCell(of: site) {
                return .unidentified
            }
            return .identified(siteId: siteId)
        }
        // D'autres identifiants correspondent (PCI, cellId) mais pas le nœud :
        // l'unité de la page est le SITE, une cellule ne l'identifie pas.
        if !resolution.matchedRadio.isEmpty { return .unidentified }

        // Compatibilité eNB sans détail : un gNB sans détail reste toujours non
        // identifié, même avec `found:true`. Sans `matchedRadio`, seuls les modes
        // où le serveur a rapproché le nœud lui-même (DROM, Belgique, Suisse,
        // Canada, site déclaré) comptent ; tout autre mode (proximité, hypothèse,
        // site partagé…) propose un site sans identifier le nœud.
        guard let mode = resolution.resolutionMode?.lowercased(),
              nodeResolutionModes.contains(mode) else { return .unidentified }
        if site.kind == .gnb { return .unidentified }
        return .identified(siteId: siteId)
    }

    /// `resolutionMode` du serveur qui valent identification du nœud même quand la
    /// réponse n'énumère pas `matchedRadio`.
    private static let nodeResolutionModes: Set<String> = ["exact_operator", "canada_ised", "community_user_site"]

    // MARK: - TA-VISION (un nœud à la fois)

    func taCandidates(for site: RadioLogSite) async throws -> RadioLogTaCandidates {
        // Sans PLMN servant, aucune clé : le serveur ne saurait pas de quel réseau il s'agit.
        guard let key = RadioLogTaSiteKey.make(for: site) else { throw URLError(.badURL) }
        do {
            return try await api.request(
                // OP-DECL-1 lot 1b : les supports à déclarer viennent avec, à part des candidats.
                APIEndpoint(path: "/api/radio-logs/sites/\(key)/candidates",
                            query: [URLQueryItem(name: "includeDeclarable", value: "1")]),
                as: RadioLogTaCandidates.self
            )
        } catch let APIError.http(status, code, _, _, _) where status == 403 && code == "PREMIUM_REQUIRED" {
            // Refus de droit, pas « classement indisponible » : l'écran invite à Premium.
            throw RadioLogSyncError.premiumRequired(
                String(localized: "Le classement par les anneaux est réservé aux membres Premium.")
            )
        }
    }

    // MARK: - Hypothèse (charge complète, un site à la fois)

    func hypothesis(for site: RadioLogSite) async throws -> RadioLogSiteHypothesis? {
        guard let fields = Self.quickFields(for: site) else { return nil }
        let resolution: QuickIdentifyResolution = try await api.requestJSON(
            "/api/android/map/identify/quick",
            body: fields
        )
        return Self.proposal(from: resolution)
    }

    func declarableCandidates(for site: RadioLogSite) async throws -> [RadioLogDeclarableCandidate] {
        guard var fields = Self.quickFields(for: site) else { return [] }
        // Sur demande seulement : la réponse n'est alors jamais en cache partagé.
        fields["includeDeclarable"] = "1"
        let response: RadioLogDeclarableQuickResponse = try await api.requestJSON(
            "/api/android/map/identify/quick",
            body: fields
        )
        return response.declarableCandidates
    }

    /// Champs d'identify/quick pour un site du journal ; nil sans position, marché ou PLMN servant.
    static func quickFields(for site: RadioLogSite) -> [String: String]? {
        guard let latitude = site.latitude, let longitude = site.longitude else { return nil }
        guard let market = site.resolvedMarketCode else { return nil }
        guard let observedPlmn = site.observedPlmn else { return nil }
        let cell = site.quickIdentifyCell
        var query: [URLQueryItem] = [
            URLQueryItem(name: "operator", value: site.resolvedOperatorKey ?? "ALL"),
            URLQueryItem(name: "market", value: market),
            URLQueryItem(name: "observedPlmn", value: observedPlmn),
            URLQueryItem(name: "lat", value: String(latitude)),
            URLQueryItem(name: "lng", value: String(longitude)),
            URLQueryItem(name: "tech", value: site.techLabel)
        ]
        if let mcc = site.mcc { query.append(URLQueryItem(name: "mcc", value: mcc)) }
        if let mnc = site.mnc { query.append(URLQueryItem(name: "mnc", value: mnc)) }
        switch site.kind {
        case .enb: query.append(URLQueryItem(name: "enb", value: site.node))
        case .gnb: query.append(URLQueryItem(name: "gnb", value: site.node))
        }
        if let band = site.band { query.append(URLQueryItem(name: "band", value: String(band))) }
        if let earfcn = site.earfcn { query.append(URLQueryItem(name: "earfcn", value: String(earfcn))) }
        // Le PCI de la première cellule aide le serveur à dériver le secteur.
        if let pci = cell?.pci {
            query.append(URLQueryItem(name: "pci", value: String(pci)))
        }
        if let cellId = cell?.eciCellId { query.append(URLQueryItem(name: "cellId", value: cellId)) }
        if let ci = cell?.ci { query.append(URLQueryItem(name: "ci", value: String(ci))) }

        // Les champs partent dans le corps d'un POST, pas dans l'URL : la position
        // ne finit plus dans les journaux des proxys (PRIV-06 serveur, 30/09).
        // Même réponse que le GET, gardé pour les versions déjà diffusées.
        return Dictionary(
            query.compactMap { item in item.value.map { (item.name, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// La piste que porte une réponse `identify/quick`, unitaire ou en lot (le lot rend
    /// le même contenu, item par item). Une réponse ambiguë, sans support désigné ou
    /// à une distance absurde ne propose rien.
    static func proposal(from resolution: QuickIdentifyResolution) -> RadioLogSiteHypothesis? {
        guard resolution.found == true,
              !resolution.isAmbiguousOrUnresolved,
              let payload = resolution.hypothesis,
              let siteId = payload.canonicalSiteId ?? payload.siteId ?? resolution.canonicalSiteId ?? resolution.siteId,
              !siteId.isEmpty,
              // Une position calculée n'a pas de support à proposer.
              !siteId.hasPrefix(QuickIdentifyResolution.estimatedSiteIdPrefix)
        else { return nil }

        let effectiveDistance = payload.distanceMeters ?? resolution.distanceMeters
        guard effectiveDistance.map({ $0 <= Self.maxPlausibleSiteDistanceMeters }) != false else { return nil }

        return RadioLogSiteHypothesis(
            siteId: siteId,
            latitude: payload.latitude,
            longitude: payload.longitude,
            confidenceScore: payload.confidenceScore,
            distanceMeters: effectiveDistance.map { Int($0.rounded()) },
            resolutionMode: resolution.resolutionMode ?? resolution.source,
            commune: payload.commune,
            address: payload.address,
            level: payload.level?.rawValue,
            taCapped: payload.taCapped
        )
    }
}

private extension QuickIdentifyResolution {
    func matchesNode(_ site: RadioLogSite) -> Bool {
        let expectedType = site.kind == .enb ? "enb" : "gnb"
        return matchedRadio.contains { match in
            guard match.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == expectedType else {
                return false
            }
            guard let value = match.value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                return true // Compat anciennes réponses `matchedRadioTypes`.
            }
            return value == site.node
        }
    }

    func matchesPhysicalCell(of site: RadioLogSite) -> Bool {
        let pciValues = Set(site.cells.compactMap(\.pci).map(String.init))
        let cellValues = Set(site.cells.flatMap { cell -> [String] in
            var values: [String] = []
            if let ci = cell.ci { values.append(String(ci)) }
            if let local = cell.eciCellId { values.append(local) }
            return values
        })
        var hasExactCellIdentity = false
        var hasMatchingPci = false
        for match in matchedRadio {
            guard let value = match.value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                continue
            }
            switch match.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "pci": hasMatchingPci = hasMatchingPci || pciValues.contains(value)
            case "cellid", "ci", "nci":
                hasExactCellIdentity = hasExactCellIdentity || cellValues.contains(value)
            default: break
            }
        }
        if hasExactCellIdentity { return true }
        // Un PCI est réutilisé sur tout le réseau. Il ne départage un gNB
        // multi-site qu'avec une distance locale nette, comme le résolveur Android.
        return hasMatchingPci && distanceMeters.map { $0 <= 3_000 } == true
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
