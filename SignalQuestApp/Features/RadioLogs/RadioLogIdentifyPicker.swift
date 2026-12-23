import CoreLocation
import Foundation
import SwiftUI

/// Un candidat proposé à l'utilisateur pour un site non identifié.
///
/// L'app VÉRIFIE, elle n'attribue pas : ce que présente cet écran est une piste
/// (`identify/quick` par proximité) et une liste d'antennes voisines. Le choix
/// reste à l'utilisateur, et c'est son geste qui déclenche l'écriture.
struct RadioLogCandidate: Identifiable, Equatable {
    let id: String
    let siteId: String
    let latitude: Double?
    let longitude: Double?
    let operators: [String]
    let technologies: [String]
    let address: String?
    /// Distance à la position médiane des relevés du site.
    let distanceMeters: Int?
    /// Score de confiance du serveur, quand c'est lui qui a proposé la piste.
    let confidenceScore: Int?
    /// Vrai pour la piste que le serveur a classée en tête.
    let isServerHypothesis: Bool
    /// Vrai pour l'antenne que l'utilisateur a choisie lui-même sur la carte.
    var isManualChoice = false
    /// Candidat classé par les anneaux TA du serveur (TA-VISION), avec ses raisons.
    var vision: RadioLogTaCandidates.Candidate? = nil
    /// Le serveur a classé les candidats ; faux quand il s'abstient.
    var isRanked = false
    /// Marché de la réponse TA-VISION, pour nommer le registre officiel.
    var market: String? = nil
    /// Niveau de la piste du serveur (#2051) ; nil sur un ancien serveur.
    var hypothesisLevel: HypothesisDisplayLevel? = nil
    /// Score de la piste ramené au plafond sans TA.
    var taCapped = false

    /// Ni la piste du serveur, ni un choix à la main : l'antenne n'est là que parce
    /// qu'elle est proche des relevés. Ce n'est pas une identification. Un candidat
    /// TA-VISION n'en a pas besoin quand les anneaux le désignent.
    var needsVerification: Bool {
        if isManualChoice { return false }
        if let vision { return !(isRanked && vision.plausible) }
        return !isServerHypothesis
    }

    /// Un site estimé sans clé ne peut pas être confirmé : il reste affiché, jamais choisi.
    var isSelectable: Bool { vision?.confirmable ?? true }

    /// Ce que la confirmation rappelle avant l'envoi, quand le choix n'est pas désigné.
    var verificationCaution: String? {
        guard needsVerification else { return nil }
        if vision != nil {
            return String(localized: "Les anneaux ne désignent pas clairement ce site. Vérifie-le avant de confirmer.")
        }
        return String(localized: "Ce site est seulement le plus proche de tes relevés : le serveur ne l'a pas reconnu. Vérifie-le avant de confirmer.")
    }

    var distanceLabel: String? {
        guard let distanceMeters else { return nil }
        return SQUnits.distance(meters: Double(distanceMeters))
    }

    /// Le candidat le plus proche des relevés, seulement quand la comparaison a
    /// un sens : au moins deux distances connues, et pas d'égalité en tête.
    static func nearestId(in candidates: [RadioLogCandidate]) -> String? {
        let measured = candidates.compactMap { candidate in candidate.distanceMeters.map { (candidate.id, $0) } }
        guard measured.count >= 2 else { return nil }
        let sorted = measured.sorted { $0.1 < $1.1 }
        guard sorted[0].1 < sorted[1].1 else { return nil }
        return sorted[0].0
    }
}

/// « Le déclarer ? » (OP-DECL-1 lot 2) : identify/direct a refusé le relevé parce que son
/// opérateur manque à ce support, et le serveur juge la mesure capable de le prouver.
struct OperatorDeclarationPrompt: Identifiable, Equatable {
    let siteId: String
    let operatorKey: String
    /// Nom affiché (« SFR », « Bouygues Telecom »).
    let operatorName: String
    var id: String { siteId + "|" + operatorKey }
}

/// Charge et classe les candidats d'un site. Partagé par la feuille unitaire et
/// par la file en chaîne — les deux posent exactement la même question.
@MainActor
final class RadioLogIdentifyPicker: ObservableObject {
    @Published private(set) var candidates: [RadioLogCandidate] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    /// La recherche des antennes voisines a échoué (réseau, serveur) : ce n'est
    /// pas « aucune antenne connue », et un nouvel essai a un sens.
    @Published private(set) var searchFailed = false
    /// La piste du serveur n'a pas pu être demandée (réseau, serveur) : ce n'est
    /// pas « le serveur n'a aucune piste », et un nouvel essai a un sens.
    @Published private(set) var hypothesisFailed = false
    /// Échec du dernier envoi seulement (la carte ne doit pas répéter les
    /// messages de la recherche).
    @Published private(set) var submitError: String?
    @Published var selectedId: String?
    @Published private(set) var isSubmitting = false
    /// Supports où l'opérateur du relevé peut être déclaré (OP-DECL-1 lot 1b) : à part des
    /// candidats, jamais présélectionnés ni identifiables tels quels.
    @Published private(set) var declarables: [RadioLogDeclarableCandidate] = []
    /// Proposition à montrer ; l'alerte la remet à nil en se fermant.
    @Published var declarationPrompt: OperatorDeclarationPrompt?
    /// Ce qui a été déclaré au dernier envoi, à dire avec le résultat.
    @Published private(set) var declarationNotice: String?
    /// La proposition en cours et sa mesure, gardées jusqu'à la réponse ou à « Choisir une
    /// autre antenne » (l'alerte se ferme avant que la tâche du bouton ne parte).
    private var pendingDeclaration: (prompt: OperatorDeclarationPrompt, request: IdentifyDirectRequest)?
    /// Clé d'idempotence : une par geste, réutilisée seulement après une coupure réseau sur la
    /// même proposition (« rien n'est déclaré en double »).
    private var declarationKey: (promptId: String, key: String, reusable: Bool)?
    private var loadGeneration = UUID()
    /// Journal lu une seule fois pour toute la file : chaque site n'en filtre que son nœud.
    private var journalEntries: [RadioLogEntry]?
    /// Anneaux TA du nœud visé — « depuis ce point, le site est à peu près à cette
    /// distance ». Leur intersection le désigne, et c'est ce qui permet de trancher entre
    /// deux antennes voisines. Calculés sur le journal DÉJÀ SYNCHRONISÉ localement : aucun
    /// appel réseau, les relevés sont là.
    @Published private(set) var taRings: [TaRingSelection.Ring] = []
    /// Ce que la géométrie permet de dire : des anneaux qui ne se croisent nulle part
    /// apprennent quelque chose, mais ne doivent pas passer pour une localisation.
    @Published private(set) var taAssessment: TaRingSelection.Assessment = .unusable
    /// Relevés retirés du calcul parce qu'ils contredisaient franchement les autres. Compté
    /// pour être DIT : un élagage silencieux priverait l'utilisateur du moyen de nous corriger.
    @Published private(set) var taDiscardedCount: Int = 0
    /// Classement des anneaux par le serveur (TA-VISION r1.2).
    @Published private(set) var taVision: TaVisionState = .loading
    /// Relevés écartés par le serveur, tracés en pointillés gris : ils ne comptent pas.
    @Published private(set) var taDiscardedRings: [TaRingSelection.Ring] = []
    /// TA = 0 : antenne à moins de 400 m. Un disque, affiché sans compter.
    @Published private(set) var taNearDiscs: [TaRingSelection.Ring] = []
    /// Zone où les anneaux se croisent ; `nil` sans convergence ou d'un seul côté.
    @Published private(set) var taZone: RadioLogTaCandidates.Zone?

    enum TaVisionState: Equatable {
        case loading
        case served(RadioLogTaCandidates)
        /// Serveur injoignable : tracé et liste locaux, présentés comme « non classés ».
        case unavailable
        /// 403 `PREMIUM_REQUIRED` : ce n'est pas « non classé », c'est un droit.
        case premiumRequired(String)

        var response: RadioLogTaCandidates? {
            if case let .served(response) = self { return response }
            return nil
        }
    }

    private let service: RadioLogsServicing
    private let identify: IdentifyServicing
    private let antennas: AntennasServicing

    /// Demi-côté de la fenêtre de recherche d'antennes voisines, en degrés.
    /// 0,027° ≈ 3 km en latitude — au-delà, on ne propose plus une antenne
    /// « voisine » mais un site au hasard dans la commune d'à côté.
    private let searchHalfSpan = 0.027

    init(service: RadioLogsServicing, identify: IdentifyServicing, antennas: AntennasServicing) {
        self.service = service
        self.identify = identify
        self.antennas = antennas
    }

    /// Anneaux du nœud, depuis le cache local du journal.
    ///
    /// Le filtre porte sur le NŒUD, pas sur la cellule : ce sont les relevés du même eNB,
    /// pris d'endroits différents, qui se croisent. Les prendre cellule par cellule
    /// donnerait des cercles trop peu nombreux pour désigner quoi que ce soit.
    ///
    /// Le journal est lu et décodé hors du fil principal, une seule fois pour toute la
    /// file : une chaîne de 50 sites ne le relit pas 50 fois.
    private func loadTaRings(for site: RadioLogSite) async -> (rings: [TaRingSelection.Ring], discarded: Int, assessment: TaRingSelection.Assessment) {
        let cached = journalEntries
        let service = self.service
        let kind = site.kind
        let node = site.node
        let (entries, matching) = await Task.detached(priority: .userInitiated) { () -> ([RadioLogEntry], [RadioLogEntry]) in
            let all = cached ?? service.cachedSnapshot().entries
            let matching = all.filter { entry in
                // Même numéro de nœud chez un autre réseau : un autre site, ses relevés ne comptent pas ici.
                if !RadioLogSiteBuilder.isOnNetwork(entry, of: site) { return false }
                switch kind {
                case .enb: return entry.enb == node
                case .gnb: return entry.gnb == node
                }
            }
            return (all, matching)
        }.value
        journalEntries = entries
        let usable = matching.filter { $0.latitude != nil && $0.longitude != nil }
        let readings = usable.compactMap(Self.localReading(from:))
        // Élagage : un TA peut être juste et décrire pourtant une AUTRE cellule (les mesures
        // d'une voisine collées à cette identité). Sur un cas réel, un seul anneau de ce genre
        // déplaçait le site estimé de 2,8 km. Ce qui est écarté est compté, jamais caché.
        let pruned = TaRingSelection.pruneOutliers(TaRingSelection.rings(for: readings))
        let rejected = usable.count - readings.count
        return (pruned.kept, pruned.discarded.count + rejected, TaRingSelection.assess(pruned.kept))
    }

    /// Relevé du tracé LOCAL (repli hors ligne), aux mêmes seuils que le serveur (TA-VISION §2) :
    /// un fix de plus de 120 s ou une précision connue de plus de 200 m est écarté ; une
    /// précision absente vaut 250 m supposés et n'écarte rien ; un âge absent n'est pas jugé.
    /// `positionSeenAt` n'est jamais lu : c'est un rang de fusion, pas l'âge du fix.
    nonisolated static func localReading(from entry: RadioLogEntry) -> TaRingSelection.Reading? {
        guard let latitude = entry.latitude, let longitude = entry.longitude else { return nil }
        if let age = entry.locationAgeMs, age > 120_000 { return nil }
        if let accuracy = entry.locationAccuracyMeters, accuracy > 200 { return nil }
        return TaRingSelection.Reading(
            latitude: latitude,
            longitude: longitude,
            // Le TA d'une ligne gNB, NR, 2G ou 3G ne mesure pas une cellule 4G :
            // absent, jamais 0 (TA-READ-1).
            timingAdvance: entry.reliableTimingAdvance,
            accuracyMeters: entry.locationAccuracyMeters,
            observedAt: entry.observedAt
        )
    }

    /// Le classement du serveur, ou ce qui l'a empêché.
    private func fetchVision(for site: RadioLogSite) async -> TaVisionState {
        do {
            return .served(try await service.taCandidates(for: site))
        } catch let RadioLogSyncError.premiumRequired(message) {
            return .premiumRequired(message)
        } catch {
            return .unavailable
        }
    }

    /// Le tracé du serveur remplace le tracé local : ses relevés sont étiquetés (gardés,
    /// écartés avec leur raison, TA = 0), y compris ceux d'un autre appareil.
    private func applyVision(_ state: TaVisionState) {
        taVision = state
        guard let response = state.response else { return }
        func ring(_ reading: RadioLogTaCandidates.Reading) -> TaRingSelection.Ring? {
            guard reading.radiusMeters > 0, reading.latitude.isFinite, reading.longitude.isFinite else { return nil }
            return TaRingSelection.Ring(
                latitude: reading.latitude,
                longitude: reading.longitude,
                radiusMeters: reading.radiusMeters,
                timingAdvance: reading.timingAdvance ?? 0,
                toleranceMeters: reading.toleranceMeters,
                timestamp: 0
            )
        }
        taRings = response.readings.filter { $0.status == .kept }.compactMap(ring)
        taDiscardedRings = response.readings.filter { $0.status == .discarded }.compactMap(ring)
        taNearDiscs = response.readings.filter { $0.status == .near }.compactMap(ring)
        taDiscardedCount = response.readingCounts.discarded
        taZone = response.zone
        switch response.assessment {
        case .convergent: taAssessment = .convergent
        case .divergent: taAssessment = .divergent
        default: taAssessment = .unusable
        }
    }

    /// Les antennes du serveur, dans son ordre. Classées, la première confirmable est choisie ;
    /// sans classement, rien n'est présélectionné : choisir reste le geste du membre.
    private func applyVisionCandidates(_ response: RadioLogTaCandidates, site: RadioLogSite) -> Bool {
        guard !response.candidates.isEmpty else { return false }
        candidates = response.candidates.enumerated().map { index, vision in
            let distance = response.isRanked
                ? (vision.distanceToZoneCenterMeters ?? vision.nearestReadingMeters)
                : vision.nearestReadingMeters
            return RadioLogCandidate(
                id: vision.siteId ?? "vision-\(index)",
                siteId: vision.siteId ?? "",
                latitude: vision.latitude,
                longitude: vision.longitude,
                operators: [site.operatorName].compactMap { $0 },
                technologies: vision.generations,
                address: vision.label,
                distanceMeters: distance.map { Int($0.rounded()) },
                confidenceScore: nil,
                isServerHypothesis: false,
                vision: vision,
                isRanked: response.isRanked,
                market: response.market
            )
        }
        selectedId = response.isRanked ? candidates.first(where: \.isSelectable)?.id : nil
        errorMessage = nil
        return true
    }

    func load(for site: RadioLogSite) async {
        // Un nouveau site remplace le chargement en cours au lieu d'être ignoré :
        // « Passer » pendant la recherche laissait les candidats du site précédent,
        // déjà présélectionnés (AF-RAD-01).
        let generation = UUID()
        loadGeneration = generation
        isLoading = true
        errorMessage = nil
        searchFailed = false
        hypothesisFailed = false
        candidates = []
        declarables = []
        selectedId = nil
        taRings = []
        taDiscardedCount = 0
        taAssessment = .unusable
        taVision = .loading
        taDiscardedRings = []
        taNearDiscs = []
        taZone = nil
        defer { if loadGeneration == generation { isLoading = false } }

        // Le classement du serveur part tout de suite, en parallèle du tracé local.
        async let visionTask = fetchVision(for: site)
        let ta = await loadTaRings(for: site)
        guard loadGeneration == generation, !Task.isCancelled else { return }
        taRings = ta.rings
        taDiscardedCount = ta.discarded
        taAssessment = ta.assessment

        guard let latitude = site.latitude, let longitude = site.longitude else {
            // Sans position, le serveur propose encore des antennes par nœud et fréquence.
            let vision = await visionTask
            guard loadGeneration == generation, !Task.isCancelled else { return }
            applyVision(vision)
            declarables = vision.response?.declarableCandidates ?? []
            if let response = vision.response, applyVisionCandidates(response, site: site) { return }
            // Sans position, ni le serveur ni nous ne pouvons proposer quoi que
            // ce soit d'honnête. On le dit, plutôt que d'afficher une liste vide.
            errorMessage = String(localized: "Aucun de ces relevés ne porte de position : impossible de proposer une antenne.")
            candidates = []
            return
        }

        let origin = CLLocation(latitude: latitude, longitude: longitude)
        guard let market = site.resolvedMarketCode else {
            errorMessage = String(localized: "Pays du relevé inconnu : impossible de rechercher une antenne sans inventer un marché.")
            candidates = []
            return
        }
        // Clé canonique, pas le nom brut du log : « Orange » ne filtre rien
        // côté carte, « ORANGE » oui. `ALL` quand on ne sait pas — mieux vaut
        // proposer les antennes de tous les opérateurs que zéro.
        let operatorKey = site.resolvedOperatorKey ?? "ALL"

        async let hypothesisTask = fetchHypothesis(for: site)
        async let nearbyTask = try? antennas.list(
            bbox: BoundingBox(
                north: latitude + searchHalfSpan,
                south: latitude - searchHalfSpan,
                east: longitude + searchHalfSpan / cos(latitude * .pi / 180),
                west: longitude - searchHalfSpan / cos(latitude * .pi / 180)
            ),
            market: market,
            operatorName: operatorKey,
            technologies: []
        )

        let vision = await visionTask
        // Sans classement servi (compte sans Premium, serveur injoignable), les supports à
        // déclarer viennent d'identify/quick, en parallèle de la liste locale.
        let servesDeclarables = vision.response != nil
        async let declarableTask = servesDeclarables ? [] : fetchDeclarables(for: site)
        let (hypothesis, hypothesisDidFail) = await hypothesisTask
        // `nil` : la recherche a échoué ; `[]` : rien à moins de 3 km.
        let nearbyResult = await nearbyTask
        let quickDeclarables = await declarableTask
        guard loadGeneration == generation, !Task.isCancelled else { return }
        applyVision(vision)
        declarables = vision.response?.declarableCandidates ?? quickDeclarables
        if let response = vision.response, applyVisionCandidates(response, site: site) { return }
        hypothesisFailed = hypothesisDidFail
        let nearby = nearbyResult ?? []

        var result: [RadioLogCandidate] = []
        var seen = Set<String>()

        if let hypothesis {
            seen.insert(hypothesis.siteId)
            result.append(
                RadioLogCandidate(
                    id: hypothesis.siteId,
                    siteId: hypothesis.siteId,
                    latitude: hypothesis.latitude,
                    longitude: hypothesis.longitude,
                    operators: [site.operatorName].compactMap { $0 },
                    technologies: [site.techLabel],
                    address: nil,
                    distanceMeters: hypothesis.distanceMeters,
                    confidenceScore: hypothesis.confidenceScore,
                    isServerHypothesis: true,
                    hypothesisLevel: hypothesis.displayLevel,
                    taCapped: hypothesis.taCapped == true
                )
            )
        }

        for antenna in nearby where antenna.hasValidCoordinate {
            let siteId = antenna.writeSiteId
            guard !siteId.isEmpty, seen.insert(siteId).inserted else { continue }
            guard let antennaLat = antenna.latitude, let antennaLng = antenna.longitude else { continue }
            let distance = origin.distance(from: CLLocation(latitude: antennaLat, longitude: antennaLng))
            result.append(
                RadioLogCandidate(
                    id: siteId,
                    siteId: siteId,
                    latitude: antennaLat,
                    longitude: antennaLng,
                    operators: antenna.operators,
                    technologies: antenna.technologies,
                    address: antenna.address,
                    distanceMeters: Int(distance.rounded()),
                    confidenceScore: nil,
                    isServerHypothesis: false
                )
            )
        }

        // La piste du serveur en tête, le reste par distance croissante.
        candidates = result.sorted { lhs, rhs in
            if lhs.isServerHypothesis != rhs.isServerHypothesis { return lhs.isServerHypothesis }
            return (lhs.distanceMeters ?? .max) < (rhs.distanceMeters ?? .max)
        }
        selectedId = candidates.first?.id
        if candidates.isEmpty {
            searchFailed = nearbyResult == nil
            errorMessage = searchFailed
                ? String(localized: "Recherche des antennes impossible. Vérifie ta connexion et réessaie.")
                : String(localized: "Aucune antenne connue à moins de 3 km de ces relevés.")
        }
    }

    /// La piste du serveur, ou `nil`, avec l'échec dit à part : « pas de piste » et
    /// « piste indisponible » ne se traitent pas de la même façon.
    private func fetchHypothesis(for site: RadioLogSite) async -> (RadioLogSiteHypothesis?, Bool) {
        do {
            return (try await service.hypothesis(for: site), false)
        } catch {
            return (nil, !error.isCancellation)
        }
    }

    /// Ajoute une antenne choisie À LA MAIN sur la carte et la sélectionne.
    ///
    /// Elle rejoint la liste au lieu de la remplacer : on doit pouvoir revenir
    /// sur les propositions du serveur après avoir regardé la carte, sans
    /// relancer la recherche.
    func addManualChoice(_ antenna: AntennaSite, origin: RadioLogSite) {
        let siteId = antenna.writeSiteId
        guard !siteId.isEmpty else { return }
        if let existing = candidates.first(where: { $0.siteId == siteId }) {
            selectedId = existing.id
            return
        }
        var distance: Int?
        if let latitude = antenna.latitude, let longitude = antenna.longitude,
           let originLat = origin.latitude, let originLng = origin.longitude {
            distance = Int(
                CLLocation(latitude: originLat, longitude: originLng)
                    .distance(from: CLLocation(latitude: latitude, longitude: longitude))
                    .rounded()
            )
        }
        let candidate = RadioLogCandidate(
            id: siteId,
            siteId: siteId,
            latitude: antenna.latitude,
            longitude: antenna.longitude,
            operators: antenna.operators,
            technologies: antenna.technologies,
            address: antenna.address,
            distanceMeters: distance,
            confidenceScore: nil,
            isServerHypothesis: false,
            isManualChoice: true
        )
        candidates.insert(candidate, at: 0)
        selectedId = candidate.id
        errorMessage = nil
    }

    /// Le candidat choisi, s'il y en a un.
    var selectedCandidate: RadioLogCandidate? {
        guard let selectedId else { return nil }
        return candidates.first { $0.id == selectedId }
    }

    /// Le texte de la confirmation, le même depuis la feuille, la file et la carte :
    /// on publie dans une base commune, l'utilisateur doit lire sur quel site et
    /// savoir qu'il pourra revenir dessus.
    nonisolated static func confirmationMessage(
        nodeLabel: String,
        siteId: String,
        address: String?,
        caution: String? = nil
    ) -> String {
        let base = String(localized: "\(nodeLabel) sera identifié sur le site \(siteId)")
        let place = address.flatMap { $0.isEmpty ? nil : $0 }
        let located = place.map { String(localized: "\(base) — \($0)") } ?? base
        // Antenne que rien ne désigne : on le dit avant que le geste ne parte.
        let warning = caution.map { $0 + "\n\n" } ?? ""
        return located + ".\n\n" + warning + String(localized: "Cette identification est publique et attribuée à ton compte. Tu pourras la retirer depuis « Mes identifications ».")
    }

    /// Écrit l'identification. Retourne le `siteId` retenu, ou nil en cas d'échec
    /// (le message d'erreur est alors posé sur `errorMessage`).
    func submit(site: RadioLogSite) async -> String? {
        guard let selectedId, let candidate = candidates.first(where: { $0.id == selectedId }),
              candidate.isSelectable else {
            errorMessage = String(localized: "Choisis une antenne avant de valider.")
            submitError = errorMessage
            return nil
        }
        guard !isSubmitting else { return nil }
        isSubmitting = true
        errorMessage = nil
        submitError = nil
        defer { isSubmitting = false }

        declarationNotice = nil
        let request = Self.request(for: site, candidate: candidate)
        do {
            let result: IdentifyResult
            switch try await identify.identifyOfferingDeclaration(request) {
            case .identified(let identified):
                result = identified
            case .declarable(let offer):
                offerDeclaration(offer, request: request, site: site)
                return nil
            }
            guard result.success else {
                errorMessage = result.message ?? String(localized: "Identification non confirmée par le serveur.")
                submitError = errorMessage
                Haptics.error()
                return nil
            }
            Haptics.success()
            return result.siteId ?? candidate.siteId
        } catch {
            errorMessage = error.userFacingMessage
            submitError = errorMessage
            Haptics.error()
            return nil
        }
    }

    // MARK: Déclarer un opérateur (OP-DECL-1 lot 2)

    /// Un échec ne dit rien : la section n'apparaît simplement pas.
    private func fetchDeclarables(for site: RadioLogSite) async -> [RadioLogDeclarableCandidate] {
        (try? await service.declarableCandidates(for: site)) ?? []
    }

    /// Toucher un support « à déclarer » ouvre directement la proposition, sans identify/direct
    /// d'abord : un support devenu identifiable entre-temps le serait sans confirmation. La
    /// déclaration écrit aussi l'identification ; ALREADY_DECLARED retente identify/direct.
    func offerDeclaration(for candidate: RadioLogDeclarableCandidate, site: RadioLogSite) {
        guard !isSubmitting, RadioLogIdentifyPicker.blockingReason(for: site) == nil else { return }
        errorMessage = nil
        submitError = nil
        declarationNotice = nil
        let target = RadioLogCandidate(
            id: candidate.siteId, siteId: candidate.siteId, latitude: candidate.latitude, longitude: candidate.longitude,
            operators: candidate.identifiedOperators, technologies: [site.techLabel], address: candidate.label,
            distanceMeters: candidate.distanceMeters.map { Int($0.rounded()) }, confidenceScore: nil, isServerHypothesis: false
        )
        offerDeclaration(OperatorDeclarationOffer(operatorKey: candidate.declarableOperator),
                         request: Self.request(for: site, candidate: target), site: site)
    }

    /// Proposition venue d'un refus obtenu hors de ce sélecteur (« C'est lui » dans la liste).
    func presentDeclaration(_ offer: OperatorDeclarationOffer, request: IdentifyDirectRequest, site: RadioLogSite) {
        errorMessage = nil
        submitError = nil
        declarationNotice = nil
        offerDeclaration(offer, request: request, site: site)
    }

    private func offerDeclaration(_ offer: OperatorDeclarationOffer, request: IdentifyDirectRequest, site: RadioLogSite) {
        let name = Self.operatorName(forKey: offer.operatorKey, site: site)
        let prompt = OperatorDeclarationPrompt(siteId: request.siteId, operatorKey: offer.operatorKey, operatorName: name)
        if declarationKey?.promptId != prompt.id || declarationKey?.reusable != true {
            declarationKey = (prompt.id, UUID().uuidString, false)
        }
        pendingDeclaration = (prompt, request)
        declarationPrompt = prompt
    }

    /// « Choisir une autre antenne » : rien ne part.
    func dismissDeclaration() {
        declarationPrompt = nil
        pendingDeclaration = nil
    }

    /// Déclare l'opérateur proposé, avec la mesure refusée. Retourne le `siteId` identifié,
    /// ou nil (le message est alors sur `errorMessage`).
    func declare(_ prompt: OperatorDeclarationPrompt) async -> String? {
        guard let pending = pendingDeclaration, pending.prompt.id == prompt.id, !isSubmitting else { return nil }
        let request = pending.request
        let key = declarationKey?.promptId == prompt.id ? declarationKey!.key : UUID().uuidString
        isSubmitting = true
        errorMessage = nil
        submitError = nil
        declarationNotice = nil
        defer { isSubmitting = false }
        let name = prompt.operatorName
        do {
            let outcome = try await identify.declareOperator(prompt.operatorKey, request: request, idempotencyKey: key)
            dismissDeclaration()
            declarationKey = nil
            switch outcome {
            case .declared(let siteId):
                declarationNotice = String(localized: "\(name) est déclaré sur ce support. Il s’affiche tout de suite, avec « Déclaré par la communauté » ; la modération le relira.")
                Haptics.success()
                return siteId
            case .alreadyDeclared:
                return await retryAfterAlreadyDeclared(request, operatorName: name)
            case .refused(let refusal):
                failDeclaration(Self.refusalMessage(refusal, operatorName: name))
                return nil
            }
        } catch {
            dismissDeclaration()
            let transport = Self.isNetworkCut(error)
            declarationKey = transport ? (prompt.id, key, true) : nil
            failDeclaration(Self.declarationFailureMessage(error, operatorName: name))
            return nil
        }
    }

    /// 409 `ALREADY_DECLARED` : quelqu'un l'a déclaré entre-temps. Un seul nouvel essai
    /// d'identify/direct ; le serveur garde les déclarations 60 s par instance, donc un refus
    /// qui persiste passera dans une minute.
    private func retryAfterAlreadyDeclared(_ request: IdentifyDirectRequest, operatorName name: String) async -> String? {
        do {
            let result = try await identify.identify(request)
            guard result.success else {
                failDeclaration(result.message ?? String(localized: "Identification non confirmée par le serveur."))
                return nil
            }
            declarationNotice = String(localized: "\(name) est déjà déclaré sur ce support. Ton relevé est enregistré.")
            Haptics.success()
            return result.siteId ?? request.siteId
        } catch APIError.http(409, "IDENTIFY_OPERATOR_MISMATCH", _, _, _) {
            failDeclaration(String(localized: "\(name) est déjà déclaré sur ce support. Ton relevé pourra être identifié dans une minute : réessaie alors."))
            return nil
        } catch {
            failDeclaration(error.userFacingMessage)
            return nil
        }
    }

    private func failDeclaration(_ message: String) {
        errorMessage = message
        submitError = message
        Haptics.error()
    }

    /// Titre du refus, puis sa raison quand l'app la connaît (planche web du 25/11).
    nonisolated static func refusalMessage(_ refusal: OperatorDeclarationRefusal, operatorName name: String) -> String {
        let title = String(localized: "\(name) n’a pas pu être déclaré.")
        let reason: String?
        switch refusal {
        case .plmnMismatch: reason = String(localized: "Ce relevé ne prouve pas que le réseau est \(name).")
        case .roaming: reason = String(localized: "Ce relevé a été fait en itinérance : il ne prouve pas l’opérateur. Refais la mesure sur le réseau de ta SIM.")
        case .nodeNotOnSite: reason = String(localized: "Le nœud de ce relevé n’est pas encore identifié sur ce support.")
        case .tooFar: reason = String(localized: "Ce relevé a été pris trop loin de ce support.")
        case .positionMissing: reason = String(localized: "Ce relevé n’a pas de position.")
        case .siteUnavailable: reason = String(localized: "Ce support n’accepte pas de déclaration pour le moment. Choisis une autre antenne.")
        case .alreadyOnSite: reason = String(localized: "\(name) figure déjà sur ce support. Relance l’identification du relevé.")
        case .unknown: reason = nil
        }
        return reason.map { title + "\n" + $0 } ?? title
    }

    /// Échecs hors refus de preuve : corps invalide, trop d'essais, réseau.
    nonisolated static func declarationFailureMessage(_ error: Error, operatorName name: String) -> String {
        let title = String(localized: "\(name) n’a pas pu être déclaré.")
        if isNetworkCut(error) {
            return title + "\n" + String(localized: "La connexion a été coupée. Réessaie : rien n’est déclaré en double.")
        }
        if case APIError.http(let status, _, _, _, _) = error {
            if status == 400 { return title + "\n" + String(localized: "Ce relevé est incomplet : la déclaration n’a pas pu partir.") }
            if status == 429 { return title + "\n" + String(localized: "Trop d’essais pour le moment. Réessaie dans quelques minutes.") }
        }
        return title + "\n" + error.userFacingMessage
    }

    /// Coupure entre l'app et le serveur (hors ligne, délai, serveur injoignable) : la
    /// déclaration a pu partir ou non, d'où la même clé au nouvel essai.
    nonisolated static func isNetworkCut(_ error: Error) -> Bool {
        if case APIError.transport = error { return true }
        return false
    }

    /// Nom complet de l'opérateur pour une clé canonique (« Bouygues Telecom » pour BOUYGUES) :
    /// la déclaration ne vaut qu'en France (SFR, BOUYGUES, ORANGE, FREE), que la marque couvre.
    /// Sinon le nom du relevé s'il s'agit du même opérateur, sinon la clé.
    nonisolated static func operatorName(forKey key: String, site: RadioLogSite) -> String {
        let brand = SQBrand.operatorColors(key)
        if brand.name != SQBrand.defaultOperator.name { return brand.name }
        if site.resolvedOperatorKey?.uppercased() == key.uppercased(), let name = site.operatorName, !name.isEmpty {
            return name
        }
        return key
    }

    /// Construit la charge d'`identify/direct`.
    ///
    /// Tout ce que le serveur sait exploiter y est : le PLMN sous ses VRAIS noms
    /// (`mobileCountryCode`/`mobileNetworkCode` — sans eux c'est `MISSING_PLMN`),
    /// la techno, la bande, la porteuse, et l'identité de cellule complète en
    /// chaîne. `sectorIndex` est délibérément absent : la règle serveur (PSS
    /// Orange, cellId mod 3 SFR/Bouygues…) fait autorité sur tout calcul client.
    /// Pure : ni état, ni réseau. `nonisolated` pour que le test puisse la lire
    /// sans passer par le main actor — et parce qu'elle n'a rien d'un travail
    /// d'interface.
    nonisolated static func request(for site: RadioLogSite, candidate: RadioLogCandidate) -> IdentifyDirectRequest {
        // Cellule représentative : la plus relevée, donc la plus sûre.
        let cell = site.cells.max { $0.logCount < $1.logCount }
        let plmn = (mcc: site.mcc, mnc: site.mnc)

        return IdentifyDirectRequest(
            siteId: candidate.siteId,
            enb: site.kind == .enb ? site.node : nil,
            gnb: site.kind == .gnb ? site.node : nil,
            pci: cell?.pci,
            cellId: cell?.eciCellId,
            ci: cell?.ci.map(String.init),
            tech: site.techLabel,
            band: site.band ?? cell?.band,
            earfcn: site.earfcn ?? cell?.earfcn,
            // Clé canonique là aussi : le serveur ne lit `operator` que pour les
            // comptes privilégiés, mais quand il le lit, il le compare à des clés.
            operatorName: site.resolvedOperatorKey,
            operatorKey: site.resolvedOperatorKey,
            marketCode: site.resolvedMarketCode,
            rawOperatorName: site.rawOperatorName,
            observedPlmn: plmn.mcc.flatMap { mcc in plmn.mnc.map { mcc + $0 } },
            mcc: plmn.mcc,
            mnc: plmn.mnc,
            isRoaming: site.isRoaming,
            networkIdentitySource: cell?.networkIdentitySource,
            latitude: site.latitude,
            longitude: site.longitude
        )
    }

    /// Ce qui manque, en clair, pour que l'identification ne parte pas vers un
    /// échec prévisible. Nil = la charge est complète.
    nonisolated static func blockingReason(for site: RadioLogSite) -> String? {
        let hasPlmn = site.mcc != nil && site.mnc != nil
        // Aucun sélecteur de pays ou d'opérateur n'existe ici : promettre un
        // « choix manuel » laissait le parcours sans issue (AF-RAD-10).
        if !hasPlmn {
            return String(localized: "Réseau servant absent de ces relevés : ce site ne peut pas être identifié sans inventer son opérateur.")
        }
        if site.resolvedMarketCode == nil {
            return String(localized: "Pays des relevés inconnu : ce site ne peut pas être identifié sans inventer son marché.")
        }
        if !site.hasCoordinate {
            return String(localized: "Aucun de ces relevés ne porte de position.")
        }
        return nil
    }
}
