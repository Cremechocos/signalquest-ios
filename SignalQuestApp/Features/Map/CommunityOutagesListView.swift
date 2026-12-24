import SwiftUI
import CoreLocation

/// Les deux onglets de la page : ce que fait la communauté, et ce que j'y ai mis.
enum OutageFeedScope: String, CaseIterable, Identifiable {
    case all
    case mine

    var id: String { rawValue }
    /// `String(localized:)` et non un littéral : `SQSegmentedFilter` rend un `Text(String)`, qui
    /// ne traduit pas — l'onglet serait resté français dans une app anglaise.
    var label: String {
        self == .all ? String(localized: "Toutes") : String(localized: "Les miennes")
    }
}

/// L33 : où chercher, en plus de « Toutes / Les miennes ».
enum OutagePlaceFilter: Hashable {
    case everywhere
    case nearMe
    /// `places=mine` : mes lieux qui préviennent, tous ensemble.
    case allMyPlaces
    /// `place=<id>` : un seul de ces lieux.
    case place(OutagePlaceRef)

    /// Le libellé court de la pastille : le nom du lieu seul (« Travail »), comme sur le web.
    var label: String {
        switch self {
        case .everywhere: return String(localized: "Partout")
        case .nearMe: return String(localized: "Près de moi")
        case .allMyPlaces: return String(localized: "Tous mes lieux")
        case .place(let place): return place.name
        }
    }

    var systemImage: String {
        switch self {
        case .everywhere: return "globe"
        case .nearMe: return "location"
        case .allMyPlaces: return "mappin.and.ellipse"
        case .place: return "mappin"
        }
    }
}

/// « Surveiller cette zone » (L33) : un lieu de 500 m au point de la panne, nommé d'après sa
/// commune. Règle commune avec le web (15/12).
enum OutageWatchPlace {
    static let radiusMeters: Double = 500

    /// La commune d'une adresse française, DROM compris : cinq chiffres, une espace, puis le
    /// nom jusqu'à la virgule ou la fin. « 12 avenue Jean-Jaurès, 33600 Pessac » donne
    /// « Pessac ». La DERNIÈRE occurrence : le code postal suit la voie.
    static func city(in address: String?) -> String? {
        guard let address, !address.isEmpty else { return nil }
        let pattern = #"(?:^|[\s,])\d{5}\s+([^,]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(address.startIndex..., in: address)
        guard let match = regex.matches(in: address, range: range).last,
              let cityRange = Range(match.range(at: 1), in: address) else { return nil }
        let city = address[cityRange].trimmingCharacters(in: .whitespacesAndNewlines)
        return city.isEmpty ? nil : city
    }

    /// « Autour de Pessac », « Autour d’Angers » ; sans commune, « Autour de la panne » — jamais
    /// le nom du site, qui casserait l'élision (« Autour de Les Combes »).
    static func name(for outage: CommunityOutage) -> String {
        guard let city = city(in: outage.address) else { return String(localized: "Autour de la panne") }
        return SQElision.apply(String(localized: "Autour de \(city)"), name: city)
    }

    /// Un lieu de suivi, pas un lieu de confidentialité : il ne masque aucun speedtest.
    static func request(for outage: CommunityOutage) -> CreatePrivacyZoneRequest {
        CreatePrivacyZoneRequest(
            name: name(for: outage), type: PrivacyZoneType.custom.rawValue,
            latitude: outage.latitude, longitude: outage.longitude,
            radius: radiusMeters, hideSpeedtestsOnMap: false
        )
    }
}

/// Ce que « Surveiller cette zone » a donné, pour la phrase qui suit.
enum OutageWatchOutcome: Equatable {
    /// Lieu créé : « Annuler » le supprime.
    case created(OutagePlaceRef)
    /// Le serveur a confirmé une suggestion automatique proche : rien à annuler.
    case confirmed(OutagePlaceRef)
    /// Le serveur n'a pas dit ce qu'il a fait : rien à annuler non plus.
    case added(OutagePlaceRef)
    case alreadyThere
    case limitReached
    case failed(String)

    /// Le lieu qui couvre désormais la panne, quand il y en a un.
    var place: OutagePlaceRef? {
        switch self {
        case .created(let place), .confirmed(let place), .added(let place): return place
        case .alreadyThere, .limitReached, .failed: return nil
        }
    }

    /// Seul un lieu que le serveur dit avoir CRÉÉ s'annule : une suggestion confirmée existait
    /// avant, la supprimer retirerait un lieu du membre.
    var canUndo: Bool { if case .created = self { return true } else { return false } }

    var title: String? {
        if case .created(let place) = self { return String(localized: "« \(place.name) » ajouté à tes lieux") }
        return nil
    }

    var message: String {
        switch self {
        case .created: return String(localized: "Il apparaît dans Mes lieux.")
        case .confirmed(let place): return String(localized: "Ton lieu suggéré « \(place.name) » est confirmé.")
        case .added(let place): return String(localized: "« \(place.name) » ajouté à tes lieux")
        case .alreadyThere: return String(localized: "Déjà dans tes lieux.")
        case .limitReached:
            return String(localized: "Tu as atteint le nombre maximum de lieux. Retires-en un dans Mes lieux pour en ajouter.")
        case .failed(let message): return message
        }
    }

    /// La phrase d'un lieu créé ne promet l'alerte que si la lecture a répondu ET que tout est
    /// allumé (règle commune du 15/12) : sinon le lieu existe, mais rien ne préviendra.
    func sentence(alerts: OutageAlertReadiness) -> String {
        if case .created = self, alerts == .on {
            return String(localized: "On te préviendra des pannes signalées près de ce lieu.")
        }
        return message
    }

    var variant: SQInAppNotificationVariant {
        switch self {
        case .created, .confirmed, .added: return .success
        case .alreadyThere: return .info
        case .limitReached: return .warning
        case .failed: return .error
        }
    }
}

extension OutageWatchPlace {
    /// Crée le lieu de suivi et dit ce que le serveur en a fait ; `nil` si l'appel est annulé.
    /// Partagé par la liste et la feuille d'une panne : un seul geste, une seule lecture.
    static func create(for outage: CommunityOutage, in zones: PrivacyServicing) async -> OutageWatchOutcome? {
        do {
            let result = try await zones.createZoneReportingCreation(request(for: outage))
            let place = OutagePlaceRef(zoneId: result.zone.id, name: result.zone.name)
            switch result.created {
            case true?: return .created(place)
            case false?: return .confirmed(place)
            case nil: return .added(place)
            }
        } catch {
            guard !error.isCancellation else { return nil }
            if case .http(_, let code, _, _, _) = error as? APIError {
                switch code?.uppercased() {
                case "ZONE_ALREADY_EXISTS": return .alreadyThere
                case "ZONE_LIMIT_REACHED": return .limitReached
                default: break
                }
            }
            return .failed(error.userFacingMessage)
        }
    }

    /// Le lieu du membre déjà posé à la position de la panne (le serveur refuse un doublon) : sa
    /// ligne dit son nom au lieu de reproposer le bouton. `nil` si la lecture échoue.
    static func existingPlace(for outage: CommunityOutage, in zones: PrivacyServicing) async -> OutagePlaceRef? {
        guard let stored = try? await zones.zones() else { return nil }
        let match = stored.first { zone in
            guard let latitude = zone.latitude, let longitude = zone.longitude else { return false }
            return abs(latitude - outage.latitude) < 1e-6 && abs(longitude - outage.longitude) < 1e-6
        }
        return match.map { OutagePlaceRef(zoneId: $0.id, name: $0.name) }
    }

    /// « Annuler » : retire le lieu tout juste créé. Rend la phrase d'un échec, sinon `nil`.
    static func undo(_ place: OutagePlaceRef, in zones: PrivacyServicing) async -> String? {
        do {
            try await zones.deleteZone(id: place.zoneId)
            return nil
        } catch {
            return error.isCancellation ? nil : error.userFacingMessage
        }
    }
}

/// Après « Surveiller » : ce lieu préviendra-t-il vraiment ? Règle commune du 15/12 (décision
/// d'Alexandre, « Proposer de les allumer ») : un lieu ne prévient de rien tant que les alertes de
/// pannes sont coupées, et elles le sont par défaut.
enum OutageAlertReadiness: Equatable {
    case on
    /// Les alertes de pannes près des lieux sont coupées : on propose de les allumer.
    case zoneAlertsOff
    /// Ce sont les notifications de pannes du COMPTE qui sont coupées : allumer les alertes des
    /// lieux n'y changerait rien, on mène à ses réglages.
    case accountNotificationsOff
    /// Lecture ratée : rien n'est promis, et aucun avertissement n'est inventé.
    case unknown

    var isWarning: Bool { self == .zoneAlertsOff || self == .accountNotificationsOff }
}

/// Les lectures et l'écriture de la règle, injectables en test.
struct OutageAlertCheck: Sendable {
    var switches: @Sendable () async throws -> (antennaDown: Bool, degraded: Bool)
    var accountPush: @Sendable () async throws -> Bool?
    var turnOn: @Sendable () async throws -> Void

    static func live(api: APIClient, users: UserServicing) -> OutageAlertCheck {
        let zoneAlerts = ZoneAlertService(api: api)
        return OutageAlertCheck(
            switches: { try await zoneAlerts.outageSwitches() },
            accountPush: {
                if AppEnvironment.usesDemoData { return true }
                return try await users.notificationPreferences().notifyCommunityOutagesPush
            },
            turnOn: { try await zoneAlerts.turnOnOutageAlerts() }
        )
    }

    func readiness() async -> OutageAlertReadiness {
        do {
            async let readSwitches = switches()
            async let readPush = accountPush()
            let (current, push) = try await (readSwitches, readPush)
            if push == false { return .accountNotificationsOff }
            return current.antennaDown && current.degraded ? .on : .zoneAlertsOff
        } catch {
            return .unknown
        }
    }

    /// « Activer les alertes ». Rend la phrase d'un échec, sinon `nil`.
    func enable() async -> String? {
        do {
            try await turnOn()
            return nil
        } catch {
            return error.isCancellation ? nil : error.userFacingMessage
        }
    }
}

/// L'avertissement qui suit un lieu qui ne préviendra pas, avec le geste qui y remédie. Le même
/// dans la liste et dans la feuille d'une panne.
struct OutageAlertWarning: View {
    let readiness: OutageAlertReadiness
    var enabling = false
    let onEnable: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        switch readiness {
        case .zoneAlertsOff:
            content(
                Text("Tes alertes de pannes sont coupées. Ce lieu apparaît dans Mes lieux, mais rien ne te préviendra."),
                button: Text("Activer les alertes"), busy: enabling, action: onEnable
            )
        case .accountNotificationsOff:
            content(
                Text("Les notifications de pannes sont coupées dans les réglages de ton compte."),
                button: Text("Réglages des notifications"), busy: false, action: onOpenSettings
            )
        case .on, .unknown:
            EmptyView()
        }
    }

    private func content(_ sentence: Text, button: Text, busy: Bool, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Label {
                sentence
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "bell.slash.fill")
                    .foregroundStyle(SQColor.warning)
            }
            .font(SQType.caption)
            .foregroundStyle(SQColor.label)
            Button(action: action) {
                HStack(spacing: SQSpace.xs2) {
                    if busy { SQSpinner() }
                    button
                }
                .font(SQType.caption.weight(.bold))
                .foregroundStyle(SQColor.accentInk)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityIdentifier("outages.alertWarning.action")
        }
        .padding(SQSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SQColor.warningSoft, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("outages.alertWarning")
    }
}

/// « Dans ton lieu « Travail » » quand un lieu couvre déjà la panne, sinon « Surveiller cette
/// zone » : jamais les deux, pour ne pas créer un doublon. La même ligne dans la liste et dans la
/// feuille d'une panne.
struct OutageWatchLine: View {
    let place: OutagePlaceRef?
    let canWatch: Bool
    let isWatching: Bool
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        if let place {
            Label {
                Text("Dans ton lieu « \(place.name) »")
            } icon: {
                Image(systemName: "mappin.circle.fill")
            }
            .font(SQType.caption)
            .foregroundStyle(SQColor.labelSecondary)
            .accessibilityIdentifier("outages.inPlace")
        } else if canWatch {
            Button {
                Haptics.selection()
                action()
            } label: {
                HStack(spacing: SQSpace.xs2) {
                    if isWatching {
                        SQSpinner()
                    } else {
                        Image(systemName: "bell.badge")
                            .accessibilityHidden(true)
                    }
                    Text("Surveiller cette zone")
                }
                .font(SQType.caption.weight(.semibold))
                .foregroundStyle(SQColor.accentInk)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isWatching || isDisabled)
            .accessibilityHint(Text("Ajoute ce lieu à tes lieux : on te préviendra des pannes signalées autour."))
            .accessibilityIdentifier("outages.watch")
        }
    }
}

@MainActor
final class CommunityOutagesListViewModel: ObservableObject {
    @Published var scope: OutageFeedScope = .all {
        didSet { if scope != oldValue { filtersChanged() } }
    }
    @Published var placeFilter: OutagePlaceFilter = .everywhere {
        didSet { if placeFilter != oldValue { filtersChanged() } }
    }
    /// Clé d'un opérateur du marché de la carte, `nil` pour tous.
    @Published var operatorFilter: String? {
        didSet { if operatorFilter != oldValue { filtersChanged() } }
    }
    /// Un réglage qui n'a pas pu s'appliquer (position indisponible), dit une fois.
    @Published private(set) var filterNotice: String?
    /// Panne dont le lieu est en cours de création.
    @Published private(set) var watchingOutageId: String?
    /// Lieux créés depuis cette page : la ligne dit « Dans ton lieu » sans attendre le serveur.
    @Published private(set) var createdPlaces: [String: OutagePlaceRef] = [:]
    /// Mes lieux qui préviennent (`servesAlerts`), seuls proposés dans « Où » : un autre lieu
    /// rendrait une liste vide sans dire pourquoi (contrat outages/places-v1).
    @Published private(set) var alertPlaces: [OutagePlaceRef] = []
    private var alertPlacesLoaded = false
    /// Ce qu'a dit la dernière lecture des alertes après « Surveiller ».
    @Published private(set) var lastWatchAlerts: OutageAlertReadiness = .unknown
    /// L'avertissement à montrer sous les réglages, tant qu'un lieu créé ici ne préviendra pas.
    @Published private(set) var alertWarning: OutageAlertReadiness?
    @Published private(set) var enablingAlerts = false
    @Published private(set) var outages: [CommunityOutage] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    /// Vrai une fois une première lecture terminée (réussie ou non) : avant, une liste vide
    /// n'est pas « aucune panne », c'est « pas encore chargé » — l'état vide clignotait.
    @Published private(set) var hasLoaded = false
    /// Pannes dont le vote est en cours.
    @Published private(set) var votingOutageIds: Set<String> = []
    @Published private(set) var hasMore = false
    /// Panne dont la fermeture est en vol : son bouton s'y remplace par un indicateur.
    @Published private(set) var closingId: String?
    @Published var errorMessage: String?

    private let service: CommunityOutageServicing
    private let markets: MarketRegistryServicing
    private let zones: PrivacyServicing?
    private let alerts: OutageAlertCheck?
    private let locate: @MainActor () async -> CLLocation?
    private let hasAccount: @MainActor () -> Bool
    /// Le marché de la carte : c'est lui qui donne la liste des opérateurs.
    private let marketCode: String
    private let pageSize = 30
    /// Le cadre de « Près de moi », résolu une fois par chargement et gardé pour les pages suivantes.
    private var nearMeBounds: MapBounds?
    /// Registre des marchés, pour écrire « Orange » là où la panne ne porte que « ORANGE ».
    /// Chaque ligne a son propre `marketCode` : la page mélange les marchés, on ne peut donc pas
    /// se contenter du marché courant de la carte.
    @Published private var registry: MarketRegistryPayload = .empty
    private struct Context: Equatable {
        let scope: OutageFeedScope
        let place: OutagePlaceFilter
        let operatorKey: String?
        let owner: String
        let session: LocalAccountSession?
        let revision: UUID
    }
    private var contextRevision = UUID()
    private var loadRevision = UUID()
    private var closeRevision: UUID?
    private var displayedContext: Context?
    private var nextOffset = 0
    private var context: Context {
        Context(scope: scope, place: placeFilter, operatorKey: operatorFilter,
                owner: LocalAccountScope.currentOwnerScopeId,
                session: LocalAccountScope.sessionSnapshot(), revision: contextRevision)
    }

    private func clearContext() {
        loadRevision = UUID(); closeRevision = nil
        outages = []; nextOffset = 0; hasMore = false; hasLoaded = false; nearMeBounds = nil
        isLoading = false; isLoadingMore = false; closingId = nil; errorMessage = nil
    }

    private func filtersChanged() {
        contextRevision = UUID()
        clearContext()
        filterNotice = nil
        let requestedContext = context
        Task {
            guard requestedContext == context else { return }
            await reload()
        }
    }

    /// Leaving invalidates reads and mutation feedback without discarding a
    /// compatible list. Returning refreshes that list through a new request.
    func stop() {
        loadRevision = UUID(); contextRevision = UUID(); closeRevision = nil
        isLoading = false; isLoadingMore = false; closingId = nil
    }

    init(service: CommunityOutageServicing, markets: MarketRegistryServicing, zones: PrivacyServicing? = nil,
         alerts: OutageAlertCheck? = nil,
         marketCode: String = MapMarketStore.initialMarketCode(),
         locate: @escaping @MainActor () async -> CLLocation? = { nil },
         hasAccount: @escaping @MainActor () -> Bool = { AppEnvironment.usesDemoData || LocalAccountScope.sessionSnapshot() != nil }) {
        self.service = service
        self.markets = markets
        self.zones = zones
        self.alerts = alerts
        self.marketCode = marketCode
        self.locate = locate
        self.hasAccount = hasAccount
    }

    /// Les opérateurs du marché de la carte, dans l'ordre du registre.
    var operatorOptions: [MarketRegistryOperator] {
        (registry.market(forCode: marketCode)?.selectableOperators ?? []).filter { $0.key.uppercased() != "ALL" }
    }

    func operatorFilterLabel(_ key: String) -> String {
        MarketRegistryEntry.operatorLabel(key, in: registry.market(forCode: marketCode))
    }

    /// Le lieu qui couvre déjà la panne : servi par le serveur, ou créé à l'instant ici.
    func placeRef(for outage: CommunityOutage) -> OutagePlaceRef? {
        outage.inMyPlaces ?? createdPlaces[outage.id]
    }

    /// Un lieu appartient à un compte : en invité, le bouton n'existe pas.
    var canWatch: Bool { zones != nil && hasAccount() }

    /// Un réglage restreint la liste : une liste vide ne veut alors pas dire « aucune panne ».
    var hasActiveFilters: Bool { placeFilter != .everywhere || operatorFilter != nil }

    /// Le nom d'opérateur du registre, résolu par le SEUL helper de l'app.
    ///
    /// Retombe sur la clé brute tant que le registre n'a pas répondu — c'est ce que faisait la
    /// page en permanence, et la seule chose de moins faux qu'on ait à cet instant.
    func operatorLabel(_ outage: CommunityOutage) -> String {
        MarketRegistryEntry.operatorLabel(outage.operatorKey, in: registry.market(forCode: outage.marketCode))
    }

    func reload() async {
        let requestedContext = context
        if let displayedContext, displayedContext.owner != requestedContext.owner
            || displayedContext.session != requestedContext.session { clearContext() }
        let request = UUID()
        loadRevision = request
        isLoading = true
        isLoadingMore = false
        errorMessage = nil
        defer { if context == requestedContext && loadRevision == request { isLoading = false } }
        // Le registre AVANT la page : sinon la première liste s'affiche avec les clés brutes,
        // puis se réécrit sous les yeux. `registry()` ne lève jamais et sert son cache mémoire
        // dès le deuxième appel.
        if registry.markets.isEmpty {
            let loaded = await markets.registry()
            guard context == requestedContext, loadRevision == request, !Task.isCancelled else { return }
            registry = loaded
        }
        if !alertPlacesLoaded, canWatch, let zones {
            // Un échec ne bloque pas la liste : le menu garde simplement « Partout » et
            // « Près de moi ».
            if let loaded = try? await zones.zones() {
                guard context == requestedContext, loadRevision == request, !Task.isCancelled else { return }
                alertPlaces = loaded.filter { $0.servesAlerts == true && $0.isActive }
                    .map { OutagePlaceRef(zoneId: $0.id, name: $0.name) }
                alertPlacesLoaded = true
            }
        }
        if requestedContext.place == .nearMe {
            let location = await locate()
            guard context == requestedContext, loadRevision == request, !Task.isCancelled else { return }
            guard let location,
                  let bounds = OutageNearMeArea.bounds(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
            else {
                // Retour à « Partout », qui recharge ; la phrase vient APRÈS, sinon ce
                // changement l'effacerait aussitôt.
                placeFilter = .everywhere
                filterNotice = String(localized: "Active la localisation pour voir les pannes près de toi.")
                return
            }
            nearMeBounds = bounds
        }
        await fetch(offset: 0, replacing: true, context: requestedContext, request: request)
    }

    func loadMoreIfNeeded(after outage: CommunityOutage) async {
        guard hasMore, !isLoadingMore, !isLoading else { return }
        // On déclenche sur l'avant-dernière ligne : attendre la dernière ferait apparaître le
        // chargement APRÈS que le doigt a atteint le bas, ce qui se lit comme une saccade.
        guard outages.suffix(2).contains(where: { $0.id == outage.id }) else { return }
        let requestedContext = context, request = loadRevision
        guard displayedContext == requestedContext else { return }
        isLoadingMore = true
        defer { if context == requestedContext && loadRevision == request { isLoadingMore = false } }
        await fetch(offset: nextOffset, replacing: false, context: requestedContext, request: request)
    }

    /// Confirme ou dément depuis la liste.
    ///
    /// Relit la seule panne votée et remplace sa ligne : la liste garde sa place. Si la lecture
    /// échoue, retour à la liste entière, que seul le serveur sait ordonner.
    func vote(outageId: String, kind: String, location: CLLocation? = nil) async {
        // Un second appui pendant le vote envoyait une seconde voix, refusée
        // alors que la première avait réussi (AF-CARTE-05).
        guard !votingOutageIds.contains(outageId) else { return }
        votingOutageIds.insert(outageId)
        defer { votingOutageIds.remove(outageId) }
        let requestedContext = context
        do {
            // Le serveur juge l'éligibilité depuis la position : sans elle, la
            // personne au pied du site était refusée (motif `no_position`).
            _ = try await service.vote(
                outageId: outageId,
                kind: kind,
                latitude: location?.coordinate.latitude,
                longitude: location?.coordinate.longitude,
                accuracyMeters: location.flatMap { $0.horizontalAccuracy > 0 ? $0.horizontalAccuracy : nil }
            )
            guard requestedContext == context, !Task.isCancelled else { return }
            if let fresh = try? await service.detail(outageId: outageId) {
                guard requestedContext == context, !Task.isCancelled else { return }
                // Une panne que le vote a rétablie ou mise en veille peut quitter la liste : le serveur le dit.
                let unchanged = outages.first { $0.id == outageId }?.state == fresh.state
                if unchanged || fresh.state.isVisible, replaceRow(with: fresh) { return }
            }
            await reload()
        } catch {
            guard requestedContext == context, !Task.isCancelled, !error.isCancellation else { return }
            errorMessage = OutageWriteError.message(for: error)
        }
    }

    /// Remplace la ligne de même identifiant ; `false` si la liste ne la porte plus.
    @discardableResult
    func replaceRow(with outage: CommunityOutage) -> Bool {
        guard let index = outages.firstIndex(where: { $0.id == outage.id }) else { return false }
        outages[index] = outage
        return true
    }

    /// L'auteur referme sa panne.
    ///
    /// Recharge intégralement au lieu de remplacer la ligne par la panne renvoyée : la fermeture
    /// est IMMÉDIATE et vaut pour tout le monde, donc l'onglet « Toutes » derrière ne doit plus
    /// la porter non plus. Le refus est écrit par le client sur le CODE reçu — `NOT_AUTHOR` et
    /// `OUTAGE_CLOSED` ne se disent pas pareil, et la phrase du serveur n'existe qu'en français.
    func close(outageId: String) async {
        guard closingId == nil else { return }
        let requestedContext = context, request = UUID()
        closeRevision = request
        closingId = outageId
        errorMessage = nil
        defer { if closeRevision == request { closingId = nil; closeRevision = nil } }
        do {
            _ = try await service.close(outageId: outageId)
            guard requestedContext == context, !Task.isCancelled else { return }
            await reload()
        } catch {
            guard requestedContext == context, !Task.isCancelled, !error.isCancellation else { return }
            errorMessage = OutageWriteError.message(for: error)
        }
    }

    /// « Surveiller cette zone ». Rend `nil` quand la page a changé de contexte entre-temps.
    func watch(_ outage: CommunityOutage) async -> OutageWatchOutcome? {
        guard let zones, canWatch, watchingOutageId == nil, placeRef(for: outage) == nil else { return nil }
        let requestedContext = context
        watchingOutageId = outage.id
        defer { if watchingOutageId == outage.id { watchingOutageId = nil } }
        let outcome = await OutageWatchPlace.create(for: outage, in: zones)
        guard requestedContext == context, !Task.isCancelled, let outcome else { return nil }
        if case .alreadyThere = outcome, let place = await OutageWatchPlace.existingPlace(for: outage, in: zones) {
            guard requestedContext == context, !Task.isCancelled else { return nil }
            createdPlaces[outage.id] = place
        }
        if let place = outcome.place {
            createdPlaces[outage.id] = place
            // Le lieu peut désormais servir de filtre : relu au prochain chargement.
            alertPlacesLoaded = false
            // La phrase ne promet l'alerte que si la lecture le permet : lue AVANT de la dire.
            let readiness = await alerts?.readiness() ?? .unknown
            guard requestedContext == context, !Task.isCancelled else { return nil }
            lastWatchAlerts = readiness
            alertWarning = readiness.isWarning ? readiness : nil
        }
        return outcome
    }

    /// « Activer les alertes ». Rend la phrase d'un échec, sinon `nil` ; l'avertissement reste
    /// tant que le serveur n'a pas accepté.
    func enableAlerts() async -> String? {
        guard let alerts, !enablingAlerts else { return nil }
        enablingAlerts = true
        defer { enablingAlerts = false }
        if let failure = await alerts.enable() { return failure }
        alertWarning = nil
        lastWatchAlerts = .on
        return nil
    }

    /// « Annuler » : retire le lieu qu'on vient de créer. Rend la phrase d'un échec, sinon `nil`.
    func undoWatch(outageId: String, place: OutagePlaceRef) async -> String? {
        guard let zones else { return nil }
        if let failure = await OutageWatchPlace.undo(place, in: zones) { return failure }
        if createdPlaces[outageId] == place { createdPlaces[outageId] = nil }
        // Le lieu n'existe plus : l'avertissement qui parlait de lui non plus.
        alertWarning = nil
        alertPlacesLoaded = false
        alertPlaces.removeAll { $0.zoneId == place.zoneId }
        if placeFilter == .place(place) { placeFilter = .everywhere }
        return nil
    }

    private func fetch(offset: Int, replacing: Bool, context requestedContext: Context, request: UUID) async {
        guard context == requestedContext, loadRevision == request, !Task.isCancelled else { return }
        do {
            var filter = OutageFeedFilter(
                bounds: requestedContext.place == .nearMe ? nearMeBounds : nil,
                marketCode: requestedContext.operatorKey == nil ? nil : marketCode,
                operatorKey: requestedContext.operatorKey
            )
            switch requestedContext.place {
            case .allMyPlaces: filter.allMyPlaces = true
            case .place(let place): filter.placeId = place.zoneId
            case .everywhere, .nearMe: break
            }
            // « Près de moi » sans cadre chercherait partout en le disant proche.
            guard requestedContext.place != .nearMe || filter.bounds != nil else { return }
            let page = try await service.feed(scope: requestedContext.scope, filter: filter, offset: offset, limit: pageSize)
            guard context == requestedContext, loadRevision == request, !Task.isCancelled else { return }
            var seen = Set(replacing ? [] : outages.map(\.id))
            let unique = page.outages.filter { seen.insert($0.id).inserted }
            outages = replacing ? unique : outages + unique
            nextOffset = offset + page.outages.count
            hasMore = page.hasMore && !page.outages.isEmpty
            displayedContext = requestedContext
            hasLoaded = true
        } catch {
            guard context == requestedContext, loadRevision == request, !Task.isCancelled, !error.isCancellation else { return }
            errorMessage = error.userFacingMessage
            hasLoaded = true
        }
    }
}

/// « Pannes signalées » — la page d'arbitrage.
///
/// Sa raison d'être est de pouvoir CONFIRMER ou DÉMENTIR sans avoir à retrouver chaque antenne
/// sur la carte. C'est ce qui permet à une panne rurale d'atteindre son seuil, là où il faudrait
/// sinon que trois personnes ouvrent spontanément la même fiche.
struct CommunityOutagesListView: View {
    @StateObject private var model: CommunityOutagesListViewModel
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var inAppNotifications: SQInAppNotificationCenter
    @Environment(\.dismiss) private var dismiss
    /// Panne dont la fermeture attend confirmation. Le geste est irréversible et collectif : il
    /// ne part jamais du premier appui.
    @State private var pendingClose: CommunityOutage?
    @State private var showNotificationSettings = false

    init(service: CommunityOutageServicing, markets: MarketRegistryServicing, zones: PrivacyServicing? = nil,
         alerts: OutageAlertCheck? = nil,
         locate: @escaping @MainActor () async -> CLLocation? = { nil }) {
        _model = StateObject(wrappedValue: CommunityOutagesListViewModel(
            service: service, markets: markets, zones: zones, alerts: alerts, locate: locate
        ))
    }

    var body: some View {
        List {
            Section {
                listHeader
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: SQSpace.sm, leading: SQSpace.lg, bottom: 0, trailing: SQSpace.lg))
                SQSegmentedFilter(
                    selection: $model.scope,
                    options: OutageFeedScope.allCases.map { (value: $0, label: $0.label, icon: String?.none) }
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: SQSpace.sm, leading: 0, bottom: 0, trailing: 0))
                filterRow
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: SQSpace.xs, leading: SQSpace.lg, bottom: SQSpace.sm, trailing: SQSpace.lg))
                if let warning = model.alertWarning {
                    OutageAlertWarning(
                        readiness: warning,
                        enabling: model.enablingAlerts,
                        onEnable: { Task { await enableAlerts() } },
                        onOpenSettings: { showNotificationSettings = true }
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: SQSpace.lg, bottom: SQSpace.sm, trailing: SQSpace.lg))
                }
            }

            if let error = model.errorMessage, model.outages.isEmpty {
                Section {
                    ErrorStateView(title: "Pannes indisponibles", message: error) {
                        Task { await model.reload() }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: SQSpace.lg, bottom: SQSpace.sm, trailing: SQSpace.lg))
                    // Seule ligne de sa section : le séparateur ne séparait rien (UI-18).
                    .listRowSeparator(.hidden)
                }
            } else if model.hasLoaded, !model.isLoading, model.outages.isEmpty {
                Section {
                    EmptyStateView(
                        title: model.hasActiveFilters
                            ? "Aucune panne pour ces réglages"
                            : model.scope == .mine ? "Rien signalé pour l'instant" : "Aucune panne signalée",
                        message: model.hasActiveFilters
                            ? "Change « Où » ou « Opérateur » pour en voir d’autres."
                            : model.scope == .mine
                            ? "Ouvre la fiche d'une antenne sur la carte pour signaler une panne, ou confirme celle de quelqu'un d'autre."
                            : "Personne n'a signalé de panne en ce moment. Bonne nouvelle.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: SQSpace.lg, bottom: SQSpace.sm, trailing: SQSpace.lg))
                    .listRowSeparator(.hidden)
                }
            } else {
                Section {
                    // Une erreur survenue APRÈS le premier chargement — un vote ou une fermeture
                    // refusés. L'état d'erreur plein écran ne la montrerait pas : il ne s'affiche
                    // que sur une liste vide, et celle-ci ne l'est plus.
                    if let error = model.errorMessage {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.warningInk)
                            .padding(SQSpace.md)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(SQColor.warningSoft, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 5, leading: SQSpace.lg, bottom: 5, trailing: SQSpace.lg))
                    }
                    ForEach(model.outages) { outage in
                        row(outage)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 5, leading: SQSpace.lg, bottom: 5, trailing: SQSpace.lg))
                            .task { await model.loadMoreIfNeeded(after: outage) }
                    }
                    if model.isLoadingMore {
                        HStack {
                            Spacer()
                            SQSpinner()
                            Spacer()
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .sqReadableWidth()
        .signalQuestBackground()
        .navigationTitle("Pannes signalées")
        .toolbar(.hidden, for: .navigationBar)
        .sqKeepsSwipeBack()
        .task { await model.reload() }
        .onDisappear { model.stop() }
        .sqRefreshable { await model.reload() }
        .overlay {
            if model.isLoading && model.outages.isEmpty { SQSpinner() }
        }
        // `alert` et non `confirmationDialog`, contrairement au retrait d'une identification :
        // fermer une panne est irréversible ET collectif, donc les deux issues doivent être
        // NOMMÉES et la phrase qui explique la portée doit rester lisible. Or l'affichage d'un
        // `confirmationDialog` dépend du contexte — en popover, la documentation d'Apple ne
        // garantit pas que le titre soit rendu (`titleVisibility` est une préférence). Une
        // `alert` porte toujours son titre, son message et ses deux boutons.
        .sqPresent(isPresented: $showNotificationSettings) {
            NavigationStack {
                NotificationSettingsView(userService: services.users)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("OK") { showNotificationSettings = false }
                        }
                    }
            }
        }
        .alert(
            "Refermer cette panne ?",
            isPresented: Binding(get: { pendingClose != nil }, set: { if !$0 { pendingClose = nil } }),
            presenting: pendingClose
        ) { outage in
            Button("Refermer", role: .destructive) {
                pendingClose = nil
                Task { await model.close(outageId: outage.id) }
            }
            Button("Annuler", role: .cancel) { pendingClose = nil }
        } message: { _ in
            Text("Elle disparaîtra de la carte pour tout le monde, tout de suite. On ne peut pas revenir en arrière.")
        }
    }

    // MARK: - Réglages (L33)

    /// « Où » et « Opérateur » sur une ligne, sous « Toutes / Les miennes » : deux menus, pas une
    /// rangée de pastilles. Le choix s'affiche court (« Près de moi », « SFR »), l'icône dit lequel.
    private var filterRow: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            HStack(spacing: SQSpace.sm) {
                SQMenu("Où") {
                    SQActionSection {
                        ForEach([OutagePlaceFilter.everywhere, .nearMe], id: \.self) { place in
                            SQActionCheck(place.label, systemImage: place.systemImage, isOn: model.placeFilter == place) {
                                model.placeFilter = place
                            }
                        }
                    }
                    if !model.alertPlaces.isEmpty {
                        SQActionSection("Autour de mes lieux") {
                            SQActionCheck(OutagePlaceFilter.allMyPlaces.label, systemImage: OutagePlaceFilter.allMyPlaces.systemImage,
                                          isOn: model.placeFilter == .allMyPlaces) {
                                model.placeFilter = .allMyPlaces
                            }
                            ForEach(model.alertPlaces, id: \.self) { place in
                                SQActionCheck(place.name, systemImage: "mappin", isOn: model.placeFilter == .place(place)) {
                                    model.placeFilter = .place(place)
                                }
                            }
                        }
                    }
                } label: {
                    filterMenuLabel(model.placeFilter.label, systemImage: model.placeFilter.systemImage,
                                    isActive: model.placeFilter != .everywhere)
                }
                .accessibilityLabel(Text("Où"))
                .accessibilityValue(Text(verbatim: model.placeFilter.label))
                .accessibilityIdentifier("outages.filter.place")

                if !model.operatorOptions.isEmpty {
                    SQMenu("Opérateur") {
                        SQActionSection {
                            SQActionCheck("Tous les opérateurs", isOn: model.operatorFilter == nil) { model.operatorFilter = nil }
                            ForEach(model.operatorOptions) { item in
                                SQActionCheck(item.label, isOn: model.operatorFilter == item.key) { model.operatorFilter = item.key }
                            }
                        }
                    } label: {
                        filterMenuLabel(
                            model.operatorFilter.map(model.operatorFilterLabel) ?? String(localized: "Opérateur"),
                            systemImage: "antenna.radiowaves.left.and.right",
                            isActive: model.operatorFilter != nil
                        )
                    }
                    .accessibilityLabel(Text("Opérateur"))
                    .accessibilityValue(Text(verbatim: model.operatorFilter.map(model.operatorFilterLabel)
                        ?? String(localized: "Tous les opérateurs")))
                    .accessibilityIdentifier("outages.filter.operator")
                }
                Spacer(minLength: 0)
            }
            if let notice = model.filterNotice {
                Label(notice, systemImage: "location.slash")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("outages.filter.notice")
            }
        }
    }

    /// L'allure d'une `SQChip`, avec un chevron : c'est un menu, pas une bascule.
    private func filterMenuLabel(_ text: String, systemImage: String, isActive: Bool) -> some View {
        HStack(spacing: SQSpace.xs2) {
            Image(systemName: systemImage)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
        }
        .font(SQType.chip)
        .padding(.horizontal, SQSpace.md)
        .padding(.vertical, SQSpace.sm)
        .foregroundStyle(isActive ? SQColor.accentInk : SQColor.chipInk)
        .sqSurface(isActive ? SQColor.accentSoft : SQColor.chip, in: Capsule(style: .continuous))
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    // MARK: - En-tête

    private var listHeader: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            SQIconButton("chevron.left", label: "Retour", identifier: "outages.back") { dismiss() }
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text("Pannes signalées")
                    .font(SQFont.display(28, .bold, relativeTo: .largeTitle))
                    .foregroundStyle(SQColor.label)
                    .sqHeader()
                    .accessibilityIdentifier("outages.title")
                Text("Confirme ou dément les pannes sans chercher chaque antenne sur la carte.")
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let summary = listSummary {
                Text(verbatim: summary)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .accessibilityIdentifier("outages.summary")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// « 4 pannes · 2 en cours » — sur ce qui est chargé, sans prétendre au total quand il en
    /// reste d'autres à faire défiler.
    private var listSummary: String? {
        guard !model.outages.isEmpty else { return nil }
        let count = model.outages.count
        var parts = [model.hasMore
            ? String(localized: "\(count)+ pannes")
            : (count == 1 ? String(localized: "1 panne") : String(localized: "\(count) pannes"))]
        let open = model.outages.filter { $0.state.isVisible }.count
        if open > 0, open < count { parts.append(String(localized: "\(open) en cours")) }
        // Ce qui est affiché, dit en clair : sans ces mots, une liste filtrée se lit comme le tout.
        switch model.placeFilter {
        case .nearMe:
            // L'unité de la région : un anglophone américain lit des miles.
            let distance = SQUnits.distanceCompact(meters: OutageNearMeArea.radiusMeters)
            parts.append(String(localized: "à environ \(distance) de toi"))
        case .allMyPlaces:
            parts.append(String(localized: "dans tes lieux"))
        case .place(let place):
            parts.append(String(localized: "autour de « \(place.name) »"))
        case .everywhere:
            break
        }
        if let key = model.operatorFilter { parts.append(model.operatorFilterLabel(key)) }
        return parts.joined(separator: " · ")
    }

    // MARK: - Ligne

    /// Une panne dans la liste.
    ///
    /// Le lieu EN TÊTE — nom du site, puis ADRESSE — avant l'état : on parcourt cette page en
    /// cherchant « est-ce que je connais cet endroit ? », pas « combien de gens ont voté ». Cette
    /// tête de ligne est aussi la zone de tap qui renvoie à la carte ; l'arbitrage en dessous garde
    /// ses propres boutons, un appui n'y déclenche donc jamais deux choses à la fois.
    private func row(_ outage: CommunityOutage) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            Button {
                Haptics.selection()
                router.route(toCommunityOutage: outage)
            } label: {
                placeHeader(outage)
            }
            .buttonStyle(.plain)
            // Portée par un `Text` : la surcharge `StringProtocol` d'`accessibilityLabel` ne
            // traduit rien, et dix « voir sur la carte » identiques ne diraient pas à VoiceOver
            // lequel on survole — d'où le nom du lieu en tête.
            .accessibilityLabel(Text("\(siteLabel(outage)) — voir sur la carte"))
            .accessibilityAddTraits(.isButton)

            if outage.state.isVisible {
                // L'ARBITRAGE seul, jamais la carte de la fiche antenne : celle-ci porte son
                // propre en-tête d'état, qui réécrivait « Panne signalée » et « Touché : … »
                // immédiatement sous la tête de ligne qui venait de les dire. Le geste, lui,
                // reste rigoureusement le même qu'ailleurs.
                OutageArbitrationBlock(
                    outage: outage,
                    onVote: { id, kind in
                        Task { await model.vote(outageId: id, kind: kind, location: services.location.cachedLocation()) }
                    },
                    isVoting: model.votingOutageIds.contains(outage.id)
                )
            } else {
                // Panne close — « Les miennes » les garde en mémoire. Le bloc d'arbitrage ne
                // connaît que les pannes ouvertes et n'aurait rien affiché ici.
                Text(closedReason(outage))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }

            if outage.state.isVisible {
                watchLine(outage)
            }

            if canClose(outage) {
                closeButton(outage)
            }
        }
        .padding(SQSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqCardBackground()
    }

    /// Pastille de gravité, lieu, adresse, méta — et le chevron qui annonce la carte.
    private func placeHeader(_ outage: CommunityOutage) -> some View {
        HStack(alignment: .center, spacing: SQSpace.md) {
            Image(systemName: outage.state == .resolved ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(ink(outage))
                .frame(width: 40, height: 40)
                .background(
                    accent(outage).opacity(0.13),
                    in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(siteLabel(outage))
                    .font(SQType.heading)
                    .foregroundStyle(SQColor.label)
                    .sqSingleLine()
                if let address = secondaryAddress(outage) {
                    Text(address)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .lineLimit(2)
                }
                Text(subtitle(outage))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(SQColor.labelTertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private func watchLine(_ outage: CommunityOutage) -> some View {
        OutageWatchLine(
            place: model.placeRef(for: outage),
            canWatch: model.canWatch,
            isWatching: model.watchingOutageId == outage.id,
            isDisabled: model.watchingOutageId != nil
        ) {
            Task { await watch(outage) }
        }
    }

    /// La phrase qui suit « Surveiller cette zone ». « Annuler » ne vit que 6 s, et seulement
    /// pour un lieu que le serveur dit avoir CRÉÉ.
    private func watch(_ outage: CommunityOutage) async {
        guard let outcome = await model.watch(outage) else { return }
        guard outcome.canUndo, let place = outcome.place else {
            inAppNotifications.show(SQInAppNotificationItem(
                body: outcome.sentence(alerts: model.lastWatchAlerts), variant: outcome.variant,
                duration: outcome.variant == .info ? .seconds(3) : .seconds(5)
            ))
            return
        }
        inAppNotifications.show(SQInAppNotificationItem(
            title: outcome.title,
            body: outcome.sentence(alerts: model.lastWatchAlerts),
            variant: outcome.variant,
            duration: .seconds(6),
            actionLabel: String(localized: "Annuler"),
            action: { [model, inAppNotifications] in
                Task {
                    if let failure = await model.undoWatch(outageId: outage.id, place: place) {
                        inAppNotifications.showError(failure)
                    }
                }
            },
            priority: .high,
            canBePreempted: false
        ))
    }

    private func enableAlerts() async {
        if let failure = await model.enableAlerts() {
            inAppNotifications.showError(failure)
        } else {
            inAppNotifications.show(SQInAppNotificationItem(
                body: String(localized: "Alertes de pannes activées pour tous tes lieux"), variant: .success
            ))
        }
    }

    /// « La panne est terminée » — le composant partagé, pour que le geste soit rigoureusement le
    /// même ici, dans la feuille de panne et dans la fiche antenne.
    private func closeButton(_ outage: CommunityOutage) -> some View {
        OutageCloseButton(closing: model.closingId == outage.id) { pendingClose = outage }
    }

    // MARK: - Présentation

    /// Le bouton de fermeture n'apparaît que sous « Les miennes ».
    ///
    /// `canClose` suffirait techniquement — le serveur ne le met à vrai que pour l'auteur d'une
    /// panne ouverte. Mais « Toutes » est l'onglet de l'arbitrage : y glisser une action réservée
    /// à l'auteur brouillerait la seule chose que cet onglet demande, se prononcer.
    private func canClose(_ outage: CommunityOutage) -> Bool {
        model.scope == .mine && outage.canClose
    }

    /// Le nom du lieu, ou à défaut l'identifiant de cible — jamais une ligne vide.
    private func siteLabel(_ outage: CommunityOutage) -> String {
        if let name = outage.siteName, !name.isEmpty { return name }
        return outage.targetId.isEmpty ? String(localized: "Panne signalée") : String(localized: "Site \(outage.targetId)")
    }

    /// L'adresse, sauf quand elle RÉPÈTE mot pour mot le titre.
    ///
    /// Les deux champs viennent du même référentiel : sur les sites sans nom propre, `siteName`
    /// vaut déjà la voie — « route des Serrières », constaté sur l'API de production. La ligne
    /// afficherait alors deux fois le même texte, l'un sous l'autre. Une adresse seulement PLUS
    /// complète (numéro, code postal, commune) reste affichée : elle ajoute quelque chose.
    private func secondaryAddress(_ outage: CommunityOutage) -> String? {
        guard let address = outage.address?.trimmingCharacters(in: .whitespacesAndNewlines),
              !address.isEmpty,
              address.localizedCaseInsensitiveCompare(siteLabel(outage)) != .orderedSame
        else { return nil }
        return address
    }

    /// La pastille suit ce qu'est DEVENUE la panne, pas ce qu'elle a été : garder le rouge de
    /// sévérité sur une panne rétablie ferait lire un incident en cours dans « Les miennes ».
    private func accent(_ outage: CommunityOutage) -> Color {
        switch outage.state {
        case .resolved: return OutageTint.resolved
        case .rejected, .dormant: return SQColor.labelTertiary
        default: return OutageTint.of(outage.severity)
        }
    }

    /// La même lecture, en version encre : le pictogramme est posé SUR le conteneur de sa propre
    /// teinte, où la teinte de base ne tient pas les 3:1 de WCAG 1.4.11 en apparence sombre.
    private func ink(_ outage: CommunityOutage) -> Color {
        switch outage.state {
        case .resolved: return OutageTint.resolvedInk
        case .rejected, .dormant: return SQColor.labelSecondary
        default: return OutageTint.inkOf(outage.severity)
        }
    }

    /// « Orange · Panne signalée · il y a 4 heures » — situer sans lire le bloc entier.
    ///
    /// PAS de « encore 2 » ici : la jauge juste en dessous écrit la phrase complète (« Encore 2
    /// personnes et la panne est confirmée »), et la répéter en abrégé au-dessus était l'autre
    /// moitié du grief « tout est dit deux fois ».
    ///
    /// Chaque morceau passe par `String(localized:)` : la ligne est assemblée en Swift puis rendue
    /// par `Text(String)`, qui ne traduit RIEN. Un littéral laissé nu ici resterait français dans
    /// une app anglaise, au milieu d'une phrase par ailleurs traduite.
    private func subtitle(_ outage: CommunityOutage) -> String {
        // Le libellé du registre, jamais la clé : la feuille de panne écrit « Orange » là où
        // cette liste écrivait « ORANGE » pour la même panne.
        var parts = [model.operatorLabel(outage), stateLabel(outage)]
        if let since = SignalFormatters.date(outage.startedAt, includingTime: true, relative: true) {
            parts.append(since)
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Distinct du libellé de la fiche antenne : celui-ci ne voit que des pannes ouvertes et
    /// retombe sur « Panne signalée » pour tout le reste, ce qui ferait passer une panne rétablie
    /// pour une panne en cours.
    private func stateLabel(_ outage: CommunityOutage) -> String {
        switch outage.state {
        case .resolved: return String(localized: "Rétablie")
        case .rejected: return String(localized: "Écartée")
        case .dormant: return String(localized: "En veille")
        case .confirmed:
            return outage.operatorConfirmed
                ? String(localized: "Confirmée par l'opérateur")
                : String(localized: "Panne confirmée")
        case .reported: return String(localized: "Panne signalée")
        }
    }

    private func closedReason(_ outage: CommunityOutage) -> String {
        switch outage.state {
        case .rejected: return String(localized: "La communauté n'a pas retrouvé cette panne.")
        case .dormant: return String(localized: "Sans nouvelle depuis un moment. Elle se refermera seule.")
        default: return String(localized: "Le réseau est revenu. Merci de l'avoir signalée.")
        }
    }
}
