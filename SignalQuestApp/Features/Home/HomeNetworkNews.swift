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
    private let details: String
    private var distance: Double

    var subtitle: String { Self.joined(details, SQUnits.distance(meters: distance)) }

    var isMeasure: Bool { source == .measure }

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
                      registry: MarketRegistryEntry? = nil, now: Date = Date()) -> [Self] {
        guard let location, let market else { return [] }
        var sites: [Self] = []
        if market == "CA" {
            // Le cache des sites dure plus longtemps que celui de la position.
            sites = (canadian ?? []).compactMap { item in
                guard item.source == .ised else { return nil }
                var refreshed = item
                refreshed.distance = location.distance(from: CLLocation(latitude: item.latitude, longitude: item.longitude))
                return refreshed.distance <= 5_000 ? refreshed : nil
            }.sorted { $0.distance < $1.distance }
        } else if market == "FR" || market == "DROM" {
            sites = (planned ?? []).compactMap { site in
                guard site.activation?.status != .active, let lat = site.lat, let lon = site.lon,
                      CLLocationCoordinate2DIsValid(.init(latitude: lat, longitude: lon)) else { return nil }
                let distance = location.distance(from: CLLocation(latitude: lat, longitude: lon))
                guard distance <= 5_000 else { return nil }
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
                return Self(id: "planned-\(site.id)", source: .planned, latitude: lat, longitude: lon,
                            title: joined(name, status, generation),
                            details: joined(site.commune), distance: distance)
            }
        }

        // Les tuiles de repli portent une heure arrondie et couvrent 30 jours. Une
        // mesure sans date ou hors de cette période ne devient pas une nouveauté.
        let vocabulary = NetworkVocabulary(marketCode: market)
        let tests: [Self] = (measures ?? []).sorted { ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast) }
            .compactMap { test in
                guard let date = test.timestamp, date <= now, now.timeIntervalSince(date) <= 30 * 86_400,
                      test.downloadMbps.isFinite, test.downloadMbps >= 0,
                      CLLocationCoordinate2DIsValid(.init(latitude: test.lat, longitude: test.lng)) else { return nil }
                let distance = location.distance(from: CLLocation(latitude: test.lat, longitude: test.lng))
                guard distance <= 1_000 else { return nil }
                let tech = TechAccent.shortLabel(for: test.tech).map { vocabulary.label($0) }
                let speed = SQUnits.throughput(mbps: test.downloadMbps)
                let when = test.hourPrecision ? SignalFormatters.approximateDate(date) : SignalFormatters.date(date, relative: true)
                return Self(id: "measure-\(test.id)", source: .measure, latitude: test.lat, longitude: test.lng,
                            title: joined(test.operator, tech, speed),
                            details: joined(String(localized: "Communauté"), when), distance: distance)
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
    /// même route au rectangle arrondi, puis au cercle de 5 km sur l'appareil.
    @MainActor
    static func canada(around location: CLLocation, service: ANFRServicing, api: APIClientProtocol) async throws -> [Self] {
        guard SQFeatures.isedChangesMapEnabled else { return [] }
        let session = LocalAccountScope.sessionSnapshot()
        let dates = try await service.archiveDates(market: .ca)
        guard var endpoint = try canadianEndpoint(dates: dates, location: location) else { return [] }
        try Task.checkCancellation()
        // La deuxième requête contient une zone. Ne jamais la rejouer avec un autre compte.
        endpoint.validateBeforeSend = {
            guard LocalAccountScope.sessionSnapshot() == session else { throw APIError.cancelled }
        }
        let diff = try await api.request(endpoint, as: ANFRMapDiff.self)
        guard diff.from == endpoint.query.first(where: { $0.name == "from" })?.value,
              diff.to == dates.current else { throw APIError.decoding("map-diff") }
        return try canadianItems(diff, around: location)
    }

    @MainActor
    static func canadianEndpoint(dates: ANFRArchiveDates, location: CLLocation) throws -> APIEndpoint? {
        guard ANFRMapMarket.ca.accepts(served: dates.market),
              let current = dates.current, ANFRMapPolicy.isISODate(current),
              CLLocationCoordinate2DIsValid(location.coordinate) else { throw APIError.decoding("archives") }
        guard let prior = dates.dates.filter({ $0 < current && ANFRMapPolicy.isISODate($0) }).max() else { return nil }
        let box = SignalQuestHomeView.evolutionBounds(around: location.coordinate)
        let bbox = [box.west, box.south, box.east, box.north].map { String($0) }.joined(separator: ",")
        return APIEndpoint(path: "/api/anfr/map-diff", query: [
            URLQueryItem(name: "market", value: "CA"),
            URLQueryItem(name: "from", value: prior),
            URLQueryItem(name: "to", value: current),
            URLQueryItem(name: "bbox", value: bbox)
        ])
    }

    static func canadianItems(_ diff: ANFRMapDiff, around location: CLLocation) throws -> [Self] {
        guard ANFRMapMarket.ca.accepts(served: diff.market) else { throw APIError.decoding("map-diff") }
        let date = ANFRText.date(diff.to, month: .abbreviated)
        let local = diff.sites.map { site in
            (site, location.distance(from: CLLocation(latitude: site.latitude, longitude: site.longitude)))
        }.filter { $0.1 <= 5_000 }.sorted { $0.1 < $1.1 }
        return local.compactMap { site, distance in
            guard let change = site.summary?.ised?.items.first(where: { ANFRMapMarket.ca.modTypes.contains($0.type) }) else {
                return nil
            }
            let name = diff.operators.first { $0.key == change.operatorKey }?.label
                ?? ANFRStatsOperator.canada.first { $0.key == change.operatorKey }?.label
            let tech = NetworkVocabulary(marketCode: "CA").label(change.technology)
            return Self(id: "ised-\(site.supId)", source: .ised, latitude: site.latitude, longitude: site.longitude,
                        title: joined(name, change.type.label(in: .ca), tech),
                        details: joined(String(localized: "Registre ISED"), date), distance: distance)
        }
    }
}

struct HomeNetworkNewsView: View {
    let size: HomeModuleSize
    let items: [HomeNetworkNews]
    let loading: Bool
    let failed: Bool
    let unavailable: String?
    var retry: (() -> Void)?

    @EnvironmentObject private var router: AppRouter
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsList = false

    var body: some View {
        Group {
            if size == .small {
                compact
            } else {
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    heading
                    if unavailable == nil, let first = items.first {
                        if size == .large {
                            feature(first)
                        } else {
                            rows(Array(items.prefix(2)))
                        }
                    } else {
                        message
                            .padding(SQSpace.lg)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .sqCardBackground()
                    }
                }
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
                    if unavailable == nil, !items.isEmpty { rows(items) }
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
                    Text("Tout voir")
                        .font(SQType.callout(.bold))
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

    private var compact: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text("Nouveautés").font(SQType.caption(.semibold)).foregroundStyle(SQColor.ink2).sqHeader()
            if unavailable == nil, let first = items.first {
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

    private func rows(_ entries: [HomeNetworkNews]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(entries) { item in
                if item.id != entries.first?.id { Divider().overlay(SQColor.separator) }
                Button { open(item) } label: {
                    HStack(spacing: SQSpace.md) {
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: item.isMeasure ? "speedometer" : "antenna.radiowaves.left.and.right")
                                .font(SQType.title)
                                .foregroundStyle(item.isMeasure ? SQColor.success : SQColor.accentInk)
                                .frame(width: 40, height: 40)
                                .background(item.isMeasure ? SQColor.successSoft : SQColor.accentSoft,
                                            in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                                .accessibilityHidden(true)
                        }
                        text(item).frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .font(SQType.caption(.semibold))
                            .foregroundStyle(SQColor.labelTertiary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .padding(.vertical, SQSpace.md)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Ouvre la carte")
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .sqCardBackground()
    }

    private func text(_ item: HomeNetworkNews, featured: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Text(verbatim: item.title)
                .font(featured ? SQType.title : SQType.callout(.bold))
                .foregroundStyle(SQColor.label)
            Text(verbatim: item.subtitle)
                .font(SQType.caption)
                .foregroundStyle(SQColor.ink2)
                .accessibilityIdentifier("home.evolution.subtitle")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func feature(_ item: HomeNetworkNews) -> some View {
        Button { open(item) } label: {
            VStack(alignment: .leading, spacing: 0) {
                HomeNetworkSkyline()
                    .frame(height: 148)
                    .accessibilityHidden(true)
                HStack(spacing: SQSpace.sm) {
                    text(item, featured: true).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.up.right").foregroundStyle(SQColor.ink2).accessibilityHidden(true)
                }
                .padding(SQSpace.lg)
            }
            .clipShape(RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
            .sqCardBackground()
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ouvre la carte")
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
            let sun = CGRect(x: width * 0.39, y: height * 0.18, width: height * 0.59, height: height * 0.59)
            context.fill(Path(ellipseIn: sun), with: .color(SQColor.warning.opacity(0.4)))
            for layer in 0..<3 {
                let step = CGFloat(11 + layer * 7)
                let tint = SQColor.label.opacity(0.16 + 0.16 * Double(layer))
                for index in 0...Int(width / step) {
                    let rise = height * CGFloat(38 - layer * 10 + (index * 23 + layer * 5) % 17) / 100
                    let block = CGRect(x: CGFloat(index) * step, y: height - rise, width: step, height: rise)
                    context.fill(Path(block), with: .color(tint))
                    if layer == 2 {
                        for row in 0..<3 where CGFloat(row * 8 + 9) < rise {
                            let window = CGRect(x: block.minX + 5, y: block.minY + CGFloat(row * 8 + 5), width: 4, height: 4)
                            context.fill(Path(window), with: .color(SQColor.onInk.opacity(0.55)))
                            context.fill(Path(window.offsetBy(dx: 10, dy: 0)), with: .color(SQColor.onInk.opacity(0.35)))
                        }
                    }
                }
            }
            let antenna = CGRect(x: width * 0.65, y: 9, width: height * 0.62, height: height * 0.84)
            context.stroke(SQAntennaGlyph().path(in: antenna), with: .color(SQColor.ink2),
                           style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
    }
}
