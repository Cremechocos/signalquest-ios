import SwiftUI
import CoreLocation

/// Fiche détaillée d'un ami vivant, ouverte au tap sur son marqueur. Présence,
/// snapshot radio (RSRP/RSRQ/SNR pour les amis Android ; techno/opérateur pour
/// iOS), distance, fraîcheur, et raccourcis Message / Profil. Style DA « Crème ».
struct FriendLiveSheet: View {
    let friend: SocialFriendLive
    /// Position de l'utilisateur, pour calculer la distance à l'ami (optionnelle).
    let userLocation: CLLocation?

    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var router: AppRouter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var openingConversation = false
    @State private var openError: String?
    /// Hauteur du contenu, pour ouvrir la fiche juste assez haut : « Message » et « Profil » entiers.
    @State private var contentHeight: CGFloat = 0
    /// L'en-tête fixe (titre et croix) en plus du contenu.
    private let headerAllowance: CGFloat = 76

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                header
                if let radio = friend.radio, radio.hasDisplayableContent {
                    radioCard(radio)
                }
                metaRow
                actions
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.top, SQSpace.lg)
            .padding(.bottom, SQSpace.xl)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: FriendLiveContentHeightKey.self, value: proxy.size.height)
                }
            }
        }
        .onPreferenceChange(FriendLiveContentHeightKey.self) { contentHeight = $0 }
        .background { SQPageSurface().ignoresSafeArea() }
        .sqSheetBar("Ami en direct", closeIdentifier: "friendLive.close")
        .sqSheet(background: SQColor.bg)
        // Pleine hauteur au besoin (petit iPhone, grand texte) : le contenu défile alors.
        .presentationDetents([.height(contentHeight > 0 ? contentHeight + headerAllowance : 560), .large])
    }

    // MARK: En-tête

    /// Identité de l'ami en tête du contenu (titre et croix dans l'en-tête fixe) : nom, ligne de statut.
    /// L'avatar garde sa pastille de présence, le texte du statut la dit.
    private var header: some View {
        // Très grand texte : l'avatar au-dessus du nom, qui prend alors toute la largeur.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.sm2))
            : AnyLayout(HStackLayout(alignment: .top, spacing: SQSpace.sm2))
        return layout {
            SQAvatar(url: friend.avatarUrl, name: friend.name ?? "Ami", size: 60)
                .overlay(alignment: .bottomTrailing) {
                    Circle()
                        .fill(presenceColor)
                        .frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(SQColor.bg, lineWidth: 2.5))
                }
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text(friend.name ?? String(localized: "Ami"))
                    .font(SQType.title)
                    .foregroundStyle(SQColor.label)
                    .lineLimit(3)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                    .sqHeader()
                HStack(spacing: SQSpace.xs2) {
                    if let technology = friend.radio?.technology, !technology.isEmpty {
                        MapTechTag(technology: technology, label: technology.uppercased())
                    }
                    Circle()
                        .fill(presenceColor)
                        .frame(width: 9, height: 9)
                        .accessibilityHidden(true)
                    Text(statusLine)
                        .font(SQType.body(.regular))
                        .foregroundStyle(SQColor.labelSecondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var statusLine: String {
        if let custom = friend.presence?.customStatus, !custom.isEmpty {
            return custom
        }
        return friend.presenceStatus.label
    }

    // MARK: Carte radio

    private func radioCard(_ radio: SocialRadioSnapshot) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            Text("Réseau")
                .font(SQFont.archivo(13, .semibold))
                .foregroundStyle(SQColor.labelSecondary)
            let tiles = radioTiles(radio)
            // Une seule colonne en très grand texte : « Opérateur » ne se coupe plus en pleine lettre.
            let columns = dynamicTypeSize.isAccessibilitySize
                ? [GridItem(.flexible())]
                : [GridItem(.flexible()), GridItem(.flexible())]
            LazyVGrid(columns: columns, spacing: SQSpace.sm) {
                ForEach(tiles, id: \.label) { tile in
                    VStack(alignment: .leading, spacing: SQSpace.xxs) {
                        Text(LocalizedStringKey(tile.label))
                            .font(SQFont.archivo(12, .semibold))
                            .foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(tile.value)
                            .font(SQFont.display(17, .bold))
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(SQSpace.md)
                    .sqSurface(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
                            .strokeBorder(SQColor.separator, lineWidth: 1)
                    }
                }
            }
        }
        .padding(SQSpace.lg)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
        .shadow(color: SQColor.shadowCard, radius: 10, x: 0, y: 4)
    }

    private struct RadioTile { let label: String; let value: String }

    private func radioTiles(_ radio: SocialRadioSnapshot) -> [RadioTile] {
        var tiles: [RadioTile] = []
        if let operatorName = radio.operator, !operatorName.isEmpty {
            tiles.append(RadioTile(label: "Opérateur", value: operatorName))
        }
        if let city = radio.city, !city.isEmpty {
            tiles.append(RadioTile(label: "Ville", value: city))
        }
        if let rsrp = radio.rsrp {
            tiles.append(RadioTile(label: "RSRP", value: "\(Int(rsrp)) dBm"))
        }
        if let rsrq = radio.rsrq {
            tiles.append(RadioTile(label: "RSRQ", value: "\(Int(rsrq)) dB"))
        }
        if let snr = radio.snr {
            tiles.append(RadioTile(label: "SNR", value: "\(Int(snr)) dB"))
        }
        if let band = radio.band {
            tiles.append(RadioTile(label: "Bande", value: SQUnits.band(band, technology: radio.technology)))
        }
        return tiles
    }

    // MARK: Distance + fraîcheur

    private var metaRow: some View {
        HStack(spacing: SQSpace.sm) {
            if let distance = distanceText {
                metaChip(icon: "location.fill", text: distance)
            }
            if let freshness = freshnessText {
                metaChip(icon: "clock", text: freshness)
            }
            Spacer(minLength: 0)
        }
    }

    private func metaChip(icon: String, text: String) -> some View {
        HStack(spacing: SQSpace.xs + 1) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
            Text(text)
                .font(SQFont.archivo(13, .semibold))
        }
        .foregroundStyle(SQColor.labelSecondary)
        .padding(.horizontal, SQSpace.md)
        .padding(.vertical, SQSpace.sm)
        .sqSurface(SQColor.surface, in: Capsule())
        .shadow(color: SQColor.shadowSoft, radius: 6, x: 0, y: 2)
    }

    private var distanceText: String? {
        guard let userLocation, let location = friend.location else { return nil }
        let target = CLLocation(latitude: location.lat, longitude: location.lng)
        let meters = userLocation.distance(from: target)
        // Une seule chaîne localisable, et non un préfixe concaténé : en français
        // la distance se PRÉFIXE (« à 1,5 km »), en anglais elle se SUFFIXE
        // (« 1.5 km away »). La distance elle-même vient de `SQUnits`, qui suit la
        // préférence métrique/impériale et la locale.
        return String(localized: "à \(SQUnits.distance(meters: meters))")
    }

    private var freshnessText: String? {
        guard let updatedAt = friend.location?.updatedAt else { return nil }
        // Position très fraîche (ou léger décalage d'horloge) : « à l'instant »
        // plutôt qu'un « dans 0 s » qui suggère à tort le futur.
        if Date().timeIntervalSince(updatedAt) < 15 { return String(localized: "à l'instant") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale.autoupdatingCurrent
        formatter.unitsStyle = .short
        return formatter.localizedString(for: updatedAt, relativeTo: Date())
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: SQSpace.md))
            : AnyLayout(HStackLayout(spacing: SQSpace.md))
        layout {
            Button {
                Task { await openConversation() }
            } label: {
                actionLabel(icon: "bubble.left.and.bubble.right.fill", title: "Message", filled: true)
            }
            .disabled(openingConversation)

            Button {
                dismiss()
                router.route(toUserProfile: friend.id)
            } label: {
                actionLabel(icon: "person.crop.circle", title: "Profil", filled: false)
            }
        }
        .padding(.top, SQSpace.xs)
        if let openError {
            SQInlineError(message: openError)
        }
    }

    private func actionLabel(icon: String, title: String, filled: Bool) -> some View {
        HStack(spacing: SQSpace.sm) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
            Text(LocalizedStringKey(title))
                .font(SQFont.archivo(16, .semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(filled ? SQColor.onAccent : SQColor.label)
        .frame(maxWidth: .infinity)
        .frame(minHeight: 52)
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? SQSpace.sm : 0)
        .background(
            filled ? AnyShapeStyle(SQColor.brandRed) : AnyShapeStyle(SQColor.surface),
            in: Capsule()
        )
        // « Profil » : fond blanc cerné d'un filet, pour se lire comme un bouton sur le fond crème.
        .overlay {
            if !filled { Capsule().strokeBorder(SQColor.label.opacity(0.45), lineWidth: 1.5) }
        }
        .shadow(color: filled ? SQColor.shadowAccent : .clear, radius: filled ? 10 : 0, x: 0, y: filled ? 6 : 0)
    }

    private func openConversation() async {
        guard !openingConversation else { return }
        openingConversation = true
        openError = nil
        defer { openingConversation = false }
        let conversationId: String
        do {
            conversationId = try await services.openDirectConversation(with: friend.id)
        } catch {
            if !error.isCancellation { openError = error.userFacingMessage }
            return
        }
        dismiss()
        router.route(toConversation: conversationId)
    }

    // MARK: Présence

    private var presenceColor: Color {
        switch friend.presenceStatus {
        case .online: return SQColor.success
        case .away: return SQColor.warning
        case .dnd: return SQColor.danger
        case .offline, .invisible: return SQColor.labelTertiary
        }
    }
}

private struct FriendLiveContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private extension SocialRadioSnapshot {
    /// Vrai si au moins un champ radio est affichable (évite une carte vide).
    var hasDisplayableContent: Bool {
        (`operator`?.isEmpty == false) || (city?.isEmpty == false)
            || rsrp != nil || rsrq != nil || snr != nil || band != nil
    }
}
