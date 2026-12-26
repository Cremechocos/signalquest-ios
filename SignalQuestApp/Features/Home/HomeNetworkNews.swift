import CoreLocation
import SwiftUI

/// Un fait local, avec sa provenance. Un projet, une ligne du registre et une mesure
/// ne permettent pas de dater la mise en service d'une antenne.
struct HomeNetworkNews: Identifiable, Equatable, Sendable {
    enum Source: String, Sendable { case planned, ised, measure }

    let id: String
    let source: Source
    let latitude: Double
    let longitude: Double
    let title: String
    let attribution: String
    private let details: String
    private let place: String?
    private var distance: Double

    var subtitle: String { Self.joined(details, SQUnits.distance(meters: distance)) }
    var listSubtitle: String { Self.joined(place, subtitle) }
    var isMeasure: Bool { source == .measure }

    /// Même les tuiles de repli, qui couvrent 30 jours, ne doivent remonter que
    /// les mesures des 72 dernières heures. Le registre ISED a sa propre cadence.
    static func isRecent(_ test: AndroidSpeedtestMarker, now: Date = Date()) -> Bool {
        guard let date = test.timestamp else { return false }
        let age = now.timeIntervalSince(date)
        return age >= 0 && age <= 72 * 3_600
    }

    /// Le format règle la place accordée aux faits. « Tout voir » conserve la liste
    /// filtrée complète et une mesure seule ne reçoit jamais une vignette de site.
    struct Preview {
        let facts: [HomeNetworkNews]
        let illustratedID: String?

        init(items: [HomeNetworkNews], size: HomeModuleSize) {
            facts = Array(items.prefix(size == .small ? 1 : 2))
            if size == .large, let first = facts.first, !first.isMeasure {
                illustratedID = first.id
            } else {
                illustratedID = nil
            }
        }
    }

    @MainActor
    func open(in router: AppRouter) {
        Haptics.selection()
        router.pendingMapFocus = Coordinates(latitude: latitude, longitude: longitude)
        switch source {
        case .planned: router.pendingMapLayer = .planned
        case .ised: router.pendingMapLayer = .antenna
        case .measure: router.pendingMapLayer = .speedtest
        }
        router.selectedTab = .map
    }

    /// Une mesure et une évolution en premier, même en zone dense. La liste complète
    /// utilise les mêmes données que les repères de la carte, sans nouvelle requête.
    @MainActor
    static func items(market: String?, location: CLLocation?, planned: [PlannedSiteLive]?,
                      canadian: [Self]?, measures: [AndroidSpeedtestMarker]?,
                      registry: MarketRegistryEntry? = nil, excludingMeasureIDs: Set<String> = [],
                      radiusMeters: Double, now: Date = Date()) -> [Self] {
        guard let location, let market else { return [] }
        var sites: [Self] = []
        if market == "CA" {
            // Le cache des sites dure plus longtemps que celui de la position.
            sites = (canadian ?? []).compactMap { item in
                guard item.source == .ised else { return nil }
                var refreshed = item
                refreshed.distance = location.distance(from: CLLocation(latitude: item.latitude, longitude: item.longitude))
                return refreshed.distance <= radiusMeters ? refreshed : nil
            }.sorted { $0.distance < $1.distance }
        } else if market == "FR" || market == "DROM" {
            let plannedByUpdate = (planned ?? []).sorted {
                ($0.sourceUpdatedAt ?? .distantPast) > ($1.sourceUpdatedAt ?? .distantPast)
            }
            sites = plannedByUpdate.compactMap { site in
                guard site.activation?.status != .active, let lat = site.lat, let lon = site.lon,
                      CLLocationCoordinate2DIsValid(.init(latitude: lat, longitude: lon)) else { return nil }
                let distance = location.distance(from: CLLocation(latitude: lat, longitude: lon))
                guard distance <= radiusMeters else { return nil }
                let name = site.operator.map {
                    registry?.operatorEntry(forKey: $0)?.label ?? ANFROperator.from(raw: $0)?.label ?? $0
                }
                let status: String
                switch site.activation?.status {
                case .declared: status = String(localized: "Site déclaré à l’ANFR")
                case .upgradePending: status = String(localized: "Évolution prévue")
                default: status = String(localized: "Site prévu")
                }
                let technologies = site.activation?.status == .upgradePending
                    ? site.activation?.pendingTechnologies ?? [] : site.technologies
                let generation = SignalQuestHomeView.highestGeneration(technologies)
                // sourceUpdatedAt date la publication par l’opérateur. Ni date5g
                // (prévision) ni lastInServiceDate ne datent cette déclaration.
                let update = site.sourceUpdatedAt.flatMap { date -> String? in
                    guard date <= now else { return nil }
                    let day = SignalFormatters.shortDay(date, now: now)
                    return String(localized: "Mis à jour le \(day)")
                }
                return Self(id: "planned-\(site.id)", source: .planned, latitude: lat, longitude: lon,
                            title: joined(status, generation),
                            attribution: name ?? (site.activation?.status == .declared ? ANFRMapMarket.fr.source : String(localized: "prévu par l’opérateur")),
                            details: joined(name, update ?? site.commune),
                            place: update == nil ? nil : site.commune, distance: distance)
            }
        }

        // Le même test ne doit pas être annoncé une deuxième fois sous Mesures.
        // On filtre avant de choisir les deux faits, pour laisser remonter le suivant.
        let vocabulary = NetworkVocabulary(marketCode: market)
        let tests: [Self] = (measures ?? []).sorted { ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast) }
            .compactMap { test in
                guard !excludingMeasureIDs.contains(test.id), isRecent(test, now: now), let date = test.timestamp,
                      test.downloadMbps.isFinite, test.downloadMbps >= 0,
                      CLLocationCoordinate2DIsValid(.init(latitude: test.lat, longitude: test.lng)) else { return nil }
                let distance = location.distance(from: CLLocation(latitude: test.lat, longitude: test.lng))
                guard distance <= radiusMeters else { return nil }
                let tech = TechAccent.shortLabel(for: test.tech).map { vocabulary.label($0) }
                let speed = SQUnits.throughput(mbps: test.downloadMbps)
                let when = test.hourPrecision ? SignalFormatters.approximateDate(date) : SignalFormatters.date(date, relative: true)
                return Self(id: "measure-\(test.id)", source: .measure, latitude: test.lat, longitude: test.lng,
                            title: joined(test.operator.map(SQBrand.operatorDisplayLabel), tech, speed),
                            attribution: String(localized: "Communauté"),
                            details: joined(String(localized: "Communauté"), when), place: nil, distance: distance)
            }

        var unique = Set<String>()
        sites.insert(contentsOf: tests.prefix(1), at: min(sites.count, 1))
        sites.append(contentsOf: tests.dropFirst())
        return sites.filter { unique.insert($0.id).inserted }
    }

    private static func joined(_ fields: String?...) -> String {
        fields.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// La carte nationale du Canada demande un mois entier. Sur l’accueil, borner la
    /// même route au rectangle arrondi, puis au cercle du rayon choisi sur l'appareil.
    @MainActor
    static func canada(around location: CLLocation, radiusMeters: Double, service: ANFRServicing, api: APIClientProtocol) async throws -> [Self] {
        guard SQFeatures.isedChangesMapEnabled else { return [] }
        let session = LocalAccountScope.sessionSnapshot()
        let dates = try await service.archiveDates(market: .ca)
        guard var endpoint = try canadianEndpoint(dates: dates, location: location, radiusMeters: radiusMeters) else { return [] }
        try Task.checkCancellation()
        // La deuxième requête contient une zone. Ne jamais la rejouer avec un autre compte.
        endpoint.validateBeforeSend = {
            guard LocalAccountScope.sessionSnapshot() == session else { throw APIError.cancelled }
        }
        let diff = try await api.request(endpoint, as: ANFRMapDiff.self)
        guard diff.from == endpoint.query.first(where: { $0.name == "from" })?.value,
              diff.to == dates.current else { throw APIError.decoding("map-diff") }
        return try canadianItems(diff, around: location, radiusMeters: radiusMeters)
    }

    @MainActor
    static func canadianEndpoint(dates: ANFRArchiveDates, location: CLLocation, radiusMeters: Double) throws -> APIEndpoint? {
        guard ANFRMapMarket.ca.accepts(served: dates.market),
              let current = dates.current, ANFRMapPolicy.isISODate(current),
              CLLocationCoordinate2DIsValid(location.coordinate) else { throw APIError.decoding("archives") }
        guard let prior = dates.dates.filter({ $0 < current && ANFRMapPolicy.isISODate($0) }).max() else { return nil }
        let box = SignalQuestHomeView.evolutionBounds(around: location.coordinate, radiusMeters: radiusMeters)
        let bbox = [box.west, box.south, box.east, box.north].map { String($0) }.joined(separator: ",")
        return APIEndpoint(path: "/api/anfr/map-diff", query: [
            URLQueryItem(name: "market", value: "CA"),
            URLQueryItem(name: "from", value: prior),
            URLQueryItem(name: "to", value: current),
            URLQueryItem(name: "bbox", value: bbox)
        ])
    }

    static func canadianItems(_ diff: ANFRMapDiff, around location: CLLocation, radiusMeters: Double) throws -> [Self] {
        guard ANFRMapMarket.ca.accepts(served: diff.market) else { throw APIError.decoding("map-diff") }
        let date = ANFRText.date(diff.to, month: .abbreviated)
        let local = diff.sites.map { site in
            (site, location.distance(from: CLLocation(latitude: site.latitude, longitude: site.longitude)))
        }.filter { $0.1 <= radiusMeters }.sorted { $0.1 < $1.1 }
        return local.compactMap { site, distance in
            guard let change = site.summary?.ised?.items.first(where: { ANFRMapMarket.ca.modTypes.contains($0.type) }) else {
                return nil
            }
            let label = diff.operators.first { $0.key == change.operatorKey }?.label
                ?? ANFRStatsOperator.canada.first { $0.key == change.operatorKey }?.label
            let name = label.map(SQBrand.operatorDisplayLabel)
            let tech = NetworkVocabulary(marketCode: "CA").label(change.technology)
            return Self(id: "ised-\(site.supId)", source: .ised, latitude: site.latitude, longitude: site.longitude,
                        title: joined(change.type.label(in: .ca), tech),
                        attribution: joined(ANFRMapMarket.ca.source, name),
                        details: joined(name, ANFRMapMarket.ca.source, date),
                        place: site.displayName, distance: distance)
        }
    }
}

struct HomeNetworkNewsView: View {
    let size: HomeModuleSize
    var showDetails: Bool = true
    let items: [HomeNetworkNews]
    let loading: Bool
    let failed: Bool
    let unavailable: String?
    var retry: (() -> Void)?

    @EnvironmentObject private var router: AppRouter
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsList = false

    var body: some View {
        let preview = HomeNetworkNews.Preview(items: items, size: size)
        Group {
            if size == .small {
                compact(preview.facts.first)
            } else {
                VStack(alignment: .leading, spacing: SQSpace.xxs) {
                    heading
                    if unavailable == nil, !preview.facts.isEmpty {
                        rows(showDetails ? preview.facts : Array(preview.facts.prefix(1)), illustratedID: preview.illustratedID)
                    } else {
                        message.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, SQSpace.xs)
            }
        }
        .accessibilityIdentifier("home.module.evolutions")
        .sqPresent(isPresented: $showsList) {
            ScrollView {
                VStack(alignment: .leading, spacing: SQSpace.md) {
                    if items.contains(where: { $0.source == .ised }) {
                        Text("Le registre ISED indique les autorisations, sans confirmer la mise en service.")
                            .font(SQType.callout)
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                    if unavailable == nil, !items.isEmpty { rows(items, fullList: true) }
                    if unavailable != nil || items.isEmpty || failed { message }
                }
                .padding(SQSpace.lg)
            }
            .sqSheetBar("Nouveautés", closeIdentifier: "home.news.close")
            .sqSheet(background: SQColor.bg)
        }
    }

    private var heading: some View {
        let stack = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
            : AnyLayout(HStackLayout(spacing: SQSpace.sm))
        return stack {
            Text("Nouveautés")
                .font(SQType.title)
                .foregroundStyle(SQColor.label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .sqHeader()
            if unavailable == nil, !items.isEmpty {
                Button { showsList = true } label: {
                    HStack(spacing: SQSpace.xxs) {
                        Text("Tout voir")
                        Image(systemName: "chevron.right").font(SQType.caption(.semibold))
                    }
                        .font(SQType.subhead(.bold))
                        .foregroundStyle(SQColor.accentInk)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Voir toutes les nouveautés")
                .accessibilityIdentifier("home.news.all")
            }
        }
    }

    private func compact(_ first: HomeNetworkNews?) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            HStack(spacing: SQSpace.xs) {
                Image(systemName: "sparkles").foregroundStyle(SQColor.ink2).accessibilityHidden(true)
                Text("Nouveautés").foregroundStyle(SQColor.ink2)
            }
            .font(SQType.caption(.semibold)).sqHeader()
            if unavailable == nil, let first {
                Button { showsList = true } label: {
                    text(first)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Voir toutes les nouveautés")
            } else {
                message
            }
        }
        .padding(SQSpace.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sqCardBackground()
    }

    @ViewBuilder
    private var message: some View {
        Group {
            if let unavailable {
                Text(verbatim: unavailable)
            } else if failed {
                Text("Indisponible pour l’instant")
                if let retry {
                    Button(action: retry) {
                        Text("Réessayer").font(SQType.callout(.bold)).foregroundStyle(SQColor.accentInk)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }
            } else if loading {
                SQSpinner()
            } else {
                Text("Aucune nouveauté à proximité.")
            }
        }
        .font(SQType.callout)
        .foregroundStyle(SQColor.labelSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func rows(_ entries: [HomeNetworkNews], illustratedID: String? = nil, fullList: Bool = false) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(entries) { item in
                if item.id != entries.first?.id { Divider().overlay(SQColor.separator) }
                Button { open(item) } label: {
                    HStack(spacing: SQSpace.sm2) {
                        if !typeSize.isAccessibilitySize {
                            if item.id == illustratedID {
                                HomeNetworkSkyline()
                                    .frame(width: 76, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: SQRadius.sm, style: .continuous))
                                    .accessibilityHidden(true)
                            } else {
                                Image(systemName: item.isMeasure ? "speedometer" : "antenna.radiowaves.left.and.right")
                                    .font(SQType.body(.semibold))
                                    .foregroundStyle(item.isMeasure ? SQColor.success : SQColor.ink2)
                                    .frame(width: 32, height: 32)
                                    .background(item.isMeasure ? SQColor.successSoft : SQColor.chip, in: Circle())
                                    .accessibilityHidden(true)
                            }
                        }
                        text(item, fullList: fullList)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .font(SQType.caption(.semibold))
                            .foregroundStyle(SQColor.labelTertiary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .padding(.vertical, size == .large || fullList ? SQSpace.md : SQSpace.sm2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Ouvre la carte")
            }
        }
    }

    private func text(_ item: HomeNetworkNews, fullList: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.xxs) {
            Text(verbatim: item.title)
                .font(size == .large && !fullList ? SQType.heading : SQType.callout(.semibold))
                .foregroundStyle(SQColor.label)
            Text(verbatim: fullList ? item.listSubtitle : showDetails ? item.subtitle : item.attribution)
                .font(SQType.caption)
                .foregroundStyle(SQColor.ink2)
                .accessibilityIdentifier("home.evolution.subtitle")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func open(_ item: HomeNetworkNews) {
        showsList = false
        item.open(in: router)
    }
}

/// Illustration éditoriale du grand format. La silhouette n'encode aucune donnée réseau.
private struct HomeNetworkSkyline: View {
    var body: some View {
        Canvas { context, size in
            let width = size.width, height = size.height
            let sky = Gradient(colors: [SQColor.info.opacity(0.35), SQColor.warningSoft, SQColor.accentSoft])
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(sky, startPoint: .zero,
                         endPoint: CGPoint(x: 0, y: height)))
            let sun = CGRect(x: width * 0.13, y: height * 0.19, width: height * 0.49, height: height * 0.49)
            context.fill(Path(ellipseIn: sun), with: .color(SQColor.warning.opacity(0.4)))
            for layer in 0..<3 {
                let step = CGFloat(4 + layer * 3)
                let tint = SQColor.label.opacity(0.16 + 0.16 * Double(layer))
                for index in 0...Int(width / step) {
                    let rise = height * CGFloat(38 - layer * 10 + (index * 23 + layer * 5) % 17) / 100
                    let block = CGRect(x: CGFloat(index) * step, y: height - rise, width: step, height: rise)
                    context.fill(Path(block), with: .color(tint))
                }
            }
            let antenna = CGRect(x: width * 0.48, y: 5, width: height * 0.62, height: height * 0.84)
            context.stroke(SQAntennaGlyph().path(in: antenna), with: .color(SQColor.ink2),
                           style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
        }
    }
}
