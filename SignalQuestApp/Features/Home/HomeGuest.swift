import CoreLocation
import SwiftUI

/// Accueil sans compte, « A · Aperçu utile » (choix d'Alexandre du 23/12) : le réseau réel et
/// « Tester », la carte des antennes autour de soi, puis ce que le compte apporte. Aucune donnée
/// réservée aux membres, aucune requête refusée à un invité.

// MARK: Valeurs pures

enum HomeGuestNetwork {
    /// Ce que l'app sait vraiment de la connexion : Wi-Fi, Ethernet, ou la génération et
    /// l'opérateur du cellulaire quand ils sont connus. Rien sinon (jamais une valeur devinée).
    static func detail(connection: NetworkConnectionKind, generation: String?, operatorLabel: String?) -> String? {
        switch connection {
        case .wifi: return "Wi-Fi"
        case .wired: return "Ethernet"
        case .cellular:
            let parts = [generation, operatorLabel].compactMap { $0 }
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        case .other: return nil
        }
    }

    /// « Ton réseau · 5G Orange » ; hors connexion, l'état, sans autre détail.
    static func header(isOnline: Bool, connection: NetworkConnectionKind, generation: String?,
                       operatorLabel: String?) -> String {
        guard isOnline else { return String(localized: "Hors connexion") }
        guard let detail = detail(connection: connection, generation: generation, operatorLabel: operatorLabel) else {
            return String(localized: "Ton réseau")
        }
        return String(localized: "Ton réseau · \(detail)")
    }
}

enum HomeGuestAntennas {
    /// Cadre carré autour de la position, pour une ou quatre tuiles au plus du plan de l'Accueil.
    static let halfSpanMeters: Double = 1_800
    static let zoom: Double = 13
    /// Au-delà, le petit plan ne serait plus lisible.
    static let limit = 60

    static func bounds(around coordinate: CLLocationCoordinate2D) -> MapBounds {
        let dLat = halfSpanMeters / 111_320
        let dLng = halfSpanMeters / (111_320 * max(0.1, cos(coordinate.latitude * .pi / 180)))
        return MapBounds(north: min(85, coordinate.latitude + dLat), south: max(-85, coordinate.latitude - dLat),
                         east: min(180, coordinate.longitude + dLng), west: max(-180, coordinate.longitude - dLng))
    }

    /// Les groupes et les antennes des tuiles de la Carte, sans doublon d'une tuile à l'autre ni
    /// point sans position ; les plus gros groupes d'abord, pour que la limite garde l'essentiel.
    static func merge(_ raw: [(id: String, latitude: Double, longitude: Double, count: Int)]) -> [HomeMapAntenna] {
        var seen = Set<String>()
        let valid = raw.filter {
            $0.latitude.isFinite && $0.longitude.isFinite && ($0.latitude != 0 || $0.longitude != 0)
                && CLLocationCoordinate2DIsValid(.init(latitude: $0.latitude, longitude: $0.longitude))
                && seen.insert($0.id).inserted
        }
        return valid
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.id < $1.id }
            .prefix(limit)
            .map { HomeMapAntenna(id: $0.id, coordinate: .init(latitude: $0.latitude, longitude: $0.longitude),
                                  count: max(1, $0.count)) }
    }

    static func antennas(from tiles: [AndroidAntennaTileResponse]) -> [HomeMapAntenna] {
        merge(tiles.flatMap { tile in
            tile.clusters.map { (id: "c-" + $0.id, latitude: $0.lat, longitude: $0.lng, count: $0.count) }
                + tile.markers.map { (id: "m-" + $0.id, latitude: $0.lat, longitude: $0.lng, count: 1) }
        })
    }
}

// MARK: Carte encre

/// Le réseau de l'invité et « Tester » sur la carte encre de l'Accueil (même dessin que « Dernier test »).
struct HomeGuestInkCard: View {
    let header: String
    let isOnline: Bool
    let onTest: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                Label {
                    Text(verbatim: header)
                } icon: {
                    Image(systemName: isOnline ? "speedometer" : "wifi.slash")
                        .foregroundStyle(isOnline ? HomeInk.success : HomeInk.secondary)
                }
                .font(SQType.body(.semibold))
                .foregroundStyle(HomeInk.secondary)
                .accessibilityIdentifier("home.network.title")
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    Text("Mesure ton débit")
                        .font(SQType.metricMedium)
                        .foregroundStyle(HomeInk.paper)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Gratuit, et sans compte.")
                        .font(SQType.callout)
                        .foregroundStyle(HomeInk.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            HomeInkTestButton(isOnline: isOnline, onTest: onTest)
        }
        .padding(.horizontal, SQSpace.xl)
        .padding(.vertical, SQSpace.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqCardBackground(HomeInk.card, cornerRadius: SQRadius.xxl)
    }
}

// MARK: Carte locale

/// Le petit plan des antennes autour de l'invité : les mêmes tuiles que la Carte, une seule
/// lecture par position (pas de rechargement en boucle). Sans position, hors connexion ou hors
/// des pays couverts, un simple accès à la Carte : jamais un plan vide présenté comme une réponse.
struct HomeGuestMap: View {
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var router: AppRouter
    @ObservedObject var location: LocationService
    let isOnline: Bool

    struct Place: Equatable {
        let latitude: Double
        let longitude: Double
        let antennas: [HomeMapAntenna]
        var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    }

    private enum Phase: Equatable {
        case access
        case loading
        case ready(Place)
        /// Position connue, antennes illisibles : le plan reste, sans points ni fausse réponse.
        case unavailable(Place)
    }

    private struct LoadKey: Equatable {
        let authorized: Bool
        let online: Bool
        let onHome: Bool
        let attempt: Int
    }

    @State private var phase: Phase = .access
    @State private var loadedAt: Date = .distantPast
    @State private var attempt = 0

    private var key: LoadKey {
        LoadKey(authorized: LocationFixPolicy.isAuthorized(location.authorizationStatus), online: isOnline,
                onHome: router.selectedTab == .home, attempt: attempt)
    }

    var body: some View {
        Group {
            switch phase {
            case .access: accessRow
            case .loading:
                HomeLocalMapPlaceholder(size: .medium)
                    .clipShape(RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
                    .sqCardBackground()
            case let .ready(place): map(place, failed: false)
            case let .unavailable(place): map(place, failed: true)
            }
        }
        .task(id: key) { await load(key) }
    }

    private var accessRow: some View {
        Button { open(nil) } label: {
            HStack(spacing: SQSpace.md) {
                Image(systemName: "map")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(SQColor.label)
                    .frame(width: 36, height: 36)
                    .background(SQColor.chip, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Les antennes autour de toi")
                        .font(SQType.callout(.bold)).foregroundStyle(SQColor.label)
                    Text("Voir la carte")
                        .font(SQType.caption).foregroundStyle(SQColor.ink2)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: SQSpace.sm)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .accessibilityHidden(true)
            }
            .padding(SQSpace.lg)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .sqCardBackground()
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home.guest.map")
    }

    private func map(_ place: Place, failed: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            HomeLocalMap(center: place.coordinate, isManual: false, size: .medium, layers: [], outages: [],
                         news: [], measures: [], antennas: place.antennas)
            // En haut : la mention « Plans » d'Apple reste visible en bas du plan.
            caption(failed: failed)
                .padding(SQSpace.sm)
        }
        .clipShape(RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
        .sqCardBackground()
        .contentShape(Rectangle())
        .onTapGesture { open(place) }
    }

    @ViewBuilder
    private func caption(failed: Bool) -> some View {
        if failed {
            HStack(spacing: SQSpace.sm) {
                Text("Antennes indisponibles pour l’instant")
                    .font(SQType.subhead(.semibold)).foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Réessayer") {
                    loadedAt = .distantPast
                    attempt += 1
                }
                .font(SQType.subhead(.bold)).foregroundStyle(SQColor.accentInk)
                .frame(minHeight: 44)
            }
            .padding(.leading, SQSpace.md).padding(.trailing, SQSpace.sm)
            .sqSurface(SQColor.surface, in: Capsule(style: .continuous))
        } else {
            Text("Les antennes autour de toi")
                .font(SQType.subhead(.bold)).foregroundStyle(SQColor.label)
                .padding(.horizontal, SQSpace.md).padding(.vertical, SQSpace.xs2)
                .sqSurface(SQColor.surface, in: Capsule(style: .continuous))
                .accessibilityHidden(true)
        }
    }

    private func open(_ place: Place?) {
        Haptics.selection()
        if let place { router.pendingMapFocus = Coordinates(latitude: place.latitude, longitude: place.longitude) }
        router.selectedTab = .map
    }

    private func load(_ key: LoadKey) async {
        guard key.onHome else { return }
        guard key.authorized, key.online else {
            // Une lecture déjà faite reste affichée hors connexion ; sinon, l'accès à la Carte.
            if case .ready = phase { return }
            if case .unavailable = phase { return }
            phase = .access
            return
        }
        if case .ready = phase, Date().timeIntervalSince(loadedAt) < 120 { return }
        // Jamais de demande de permission ici : seule une position déjà autorisée est lue.
        guard let fix = await location.currentLocation(timeoutSeconds: 6, maxAge: 600), !Task.isCancelled else {
            if case .loading = phase { phase = .access }
            return
        }
        let market = await services.markets.marketForLocation(latitude: fix.coordinate.latitude,
                                                              longitude: fix.coordinate.longitude)
        guard !Task.isCancelled else { return }
        guard let code = market?.code else { phase = .access; return }
        if case .ready = phase {} else { phase = .loading }
        let (lat, lng) = (fix.coordinate.latitude, fix.coordinate.longitude)
        do {
            let tiles = try await services.map.antennaTiles(
                bounds: HomeGuestAntennas.bounds(around: fix.coordinate), zoom: HomeGuestAntennas.zoom,
                market: code, operatorName: "ALL", withAzimuth: false, bands: [])
            guard !Task.isCancelled else { return }
            phase = .ready(Place(latitude: lat, longitude: lng, antennas: HomeGuestAntennas.antennas(from: tiles)))
            loadedAt = Date()
        } catch {
            guard !error.isCancellation, !Task.isCancelled else { return }
            phase = .unavailable(Place(latitude: lat, longitude: lng, antennas: []))
        }
    }
}

// MARK: Carte « Avec un compte »

struct HomeGuestAccountCard: View {
    let onSignup: () -> Void
    let onLogin: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text("Avec un compte")
                .font(SQType.stateTitle).foregroundStyle(SQColor.label)
                .accessibilityAddTraits(.isHeader)
            row("exclamationmark.triangle", "Les pannes près de toi", "Signalées et confirmées par les membres")
            Divider().overlay(SQColor.separator)
            row("person.2", "La communauté", "Le fil, les photos et tes amis")
            Divider().overlay(SQColor.separator)
            row("trophy", "Tes points", "Classements, quêtes et badges")
            // Aux tailles d'accessibilité, les boutons s'empilent : côte à côte, « compte » se couperait.
            let buttons = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: SQSpace.sm)) : AnyLayout(HStackLayout(spacing: SQSpace.sm))
            buttons {
                GradientButton("Créer un compte", action: onSignup)
                    .accessibilityIdentifier("home.guest.signup")
                GradientButton("Se connecter", style: .secondary, action: onLogin)
                    .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
                    .accessibilityIdentifier("home.guest.login")
            }
            .padding(.top, SQSpace.xs)
        }
        .padding(SQSpace.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqCardBackground()
    }

    private func row(_ symbol: String, _ title: LocalizedStringKey, _ subtitle: LocalizedStringKey) -> some View {
        HStack(spacing: SQSpace.md) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(SQColor.label)
                .frame(width: 36, height: 36)
                .background(SQColor.chip, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(SQType.callout(.bold)).foregroundStyle(SQColor.label)
                Text(subtitle).font(SQType.caption).foregroundStyle(SQColor.ink2)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, SQSpace.xs)
        .accessibilityElement(children: .combine)
    }
}
