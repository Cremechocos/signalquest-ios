import SwiftUI

/// La mosaïque est un contenu du défilement du fil. Elle ne détient ni la
/// pagination, ni la sélection, ni l'état optimiste des réactions.
struct FeedPhotoMosaic: View {
    let items: [UnifiedSocialFeedItem]
    let onOpen: (UnifiedSocialFeedItem) -> Void
    let onLike: (UnifiedSocialFeedItem) -> Void
    let onEnd: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var widthClass

    nonisolated static func hasPhotos(_ items: [UnifiedSocialFeedItem]) -> Bool {
        items.contains { MosaicPhoto($0) != nil }
    }

    /// Une commune déjà visible publiquement, jamais un point, une légende,
    /// le texte alternatif ou les informations techniques d'une photo.
    nonisolated static func publicPlace(for item: UnifiedSocialFeedItem) -> String? {
        guard item.visibility == "public", (item.status ?? "active") == "active",
              item.isShareable, item.effectiveLocationPrecision == "city", item.allowsFeedLocation, item.cardKind != "experience" else { return nil }
        let commune = ["photo", "antenna_photo"].contains(item.cardKind) ? item.metadataString("siteCommune") : nil
        return safePlace(item.signal?.city) ?? safePlace(item.readablePlaceLabel) ?? safePlace(commune)
    }

    nonisolated static func safePlace(_ raw: String?) -> String? {
        guard let label = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !label.isEmpty, label.count <= 80,
              label.rangeOfCharacter(from: .letters) != nil,
              label.rangeOfCharacter(from: CharacterSet(charactersIn: "°/:@#=").union(.newlines)) == nil,
              label.filter(\.isNumber).count <= 2 else { return nil }
        return label
    }

    fileprivate static func columns(regular: Bool, type: DynamicTypeSize) -> [GridItem] {
        if type.isAccessibilitySize { return [GridItem(.flexible())] }
        if regular { return [GridItem(.adaptive(minimum: 184), spacing: SQSpace.sm)] }
        return Array(repeating: GridItem(.flexible(), spacing: SQSpace.sm), count: 2)
    }

    var body: some View {
        let tiles = items.compactMap(MosaicPhoto.init)
        // Si une page n'apporte que des vidéos, la dernière photo ne change pas.
        // La dernière publication brute change, elle, et relance le bas de grille.
        let tail = items.last?.id
        let last = tiles.last?.id
        LazyVGrid(columns: Self.columns(regular: widthClass == .regular, type: typeSize),
                  spacing: SQSpace.sm) {
            ForEach(tiles) { tile in
                MosaicPhotoView(tile: tile, onOpen: onOpen, onLike: onLike)
                    .sqFadeUp()
                    .task(id: tile.id == last ? tail : nil) {
                        if tile.id == last, !Task.isCancelled { onEnd() }
                    }
            }
        }
        .accessibilityIdentifier("feed.photoMosaic")
    }
}

struct FeedPhotoMosaicSkeleton: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var widthClass

    var body: some View {
        LazyVGrid(columns: FeedPhotoMosaic.columns(regular: widthClass == .regular, type: typeSize),
                  spacing: SQSpace.sm) {
            ForEach(0..<6, id: \.self) { _ in
                RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous)
                    .fill(SQColor.surfaceMuted)
                    .aspectRatio(MosaicPhoto.ratio, contentMode: .fit)
            }
        }
        .sqShimmer()
        .accessibilityHidden(true)
    }
}

private struct MosaicPhoto: Identifiable {
    static let ratio: CGFloat = 0.82
    let item: UnifiedSocialFeedItem
    let url: URL
    let count: Int
    var id: String { item.id }

    init?(_ item: UnifiedSocialFeedItem) {
        let photos = item.imageAttachments.compactMap { FeedPhotoAlbum.imageURL($0, thumbnail: true) }
        guard let url = photos.first else { return nil }
        self.item = item
        self.url = url
        self.count = photos.count
    }
}

/// En défilement vertical, la hauteur proposée peut être indéfinie. Le cadre
/// garde les deux voiles aux bords et peut grandir pour les textes accessibles.
private struct PortraitFrame: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 176
        let textHeight = subviews.first?.sizeThatFits(.init(width: width, height: nil)).height ?? 0
        return CGSize(width: width, height: max(textHeight, width / MosaicPhoto.ratio))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

private struct MosaicPhotoView: View {
    let tile: MosaicPhoto
    let onOpen: (UnifiedSocialFeedItem) -> Void
    let onLike: (UnifiedSocialFeedItem) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .footnote) private var footerHeight: CGFloat = 44
    private var author: String { tile.item.author.displayName }
    private var place: String? { FeedPhotoMosaic.publicPlace(for: tile.item) }
    private var district: String? {
        guard let place, let label = FeedPhotoMosaic.safePlace(tile.item.readablePlaceLabel),
              place.localizedCaseInsensitiveCompare(label) != .orderedSame,
              !label.contains(where: \.isNumber) else { return nil }
        return label
    }
    private var date: String? { tile.item.createdAt?.formatted(.sqRelative) }
    private var networkValue: String? {
        guard tile.item.cardKind == "speedtest", let down = tile.item.signal?.downloadMbps,
              down > 0, down.isFinite else { return nil }
        return SQUnits.throughput(mbps: down)
    }
    private var context: String {
        [district == nil && networkValue == nil ? nil : place, date].compactMap { $0 }.joined(separator: " · ")
    }
    private var liked: Bool { tile.item.hasReacted(with: FeedReaction.like.rawValue) }
    private var likes: Int {
        max(0, tile.item.reactions.first { FeedReaction(emoji: $0.emoji) == .like }?.count ?? 0)
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Button {
                onOpen(tile.item)
            } label: {
                PortraitFrame {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: SQSpace.xs2) {
                            SQAvatar(url: tile.item.author.avatarUrl, name: author, size: 26)
                            Text(verbatim: author)
                                .font(SQType.subhead(.bold))
                                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(SQSpace.md)
                        .padding(.bottom, SQSpace.md)
                        .background(LinearGradient(stops: [
                            .init(color: .black.opacity(0.75), location: 0),
                            .init(color: .black.opacity(0.61), location: 0.62),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom))
                        Spacer(minLength: SQSpace.xl)
                        VStack(alignment: .leading, spacing: SQSpace.xs) {
                            if let title = networkValue ?? district ?? place {
                                Text(verbatim: title)
                                    .font(SQType.heading)
                                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                            }
                            if !context.isEmpty { Text(verbatim: context).font(SQType.caption(.semibold)) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, SQSpace.md)
                        .padding(.top, SQSpace.xl)
                        .padding(.bottom, max(44, footerHeight) + SQSpace.xs)
                        .background(LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black.opacity(0.62), location: 0.28),
                            .init(color: .black.opacity(0.84), location: 1)
                        ], startPoint: .top, endPoint: .bottom))
                    }
                    .foregroundStyle(SQColor.onGlass)
                    .multilineTextAlignment(.leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityLabel(Text(verbatim: spokenTitle))
            .accessibilityHint("Ouvre la publication")
            .accessibilityIdentifier("feed.tile.\(tile.item.id)")

            HStack(spacing: 0) {
                likeButton
                Spacer(minLength: 0)
                if tile.count > 1 {
                    Label(tile.count.formatted(), systemImage: "square.on.square")
                        .labelStyle(.titleAndIcon)
                        .font(SQType.caption(.bold))
                        .padding(.trailing, SQSpace.md)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .foregroundStyle(SQColor.onGlass)
            .padding(.bottom, SQSpace.xxs)
        }
        .background { photo }
        .clipShape(RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var spokenTitle: String {
        let title = SQElision.apply(String(localized: "Photo de \(author)"), name: author)
        let count = tile.count > 1 ? String(localized: "\(tile.count) photos") : nil
        return [title, networkValue, district, place, date, count].compactMap { $0 }.joined(separator: ", ")
    }

    private var likeButton: some View {
        Button { onLike(tile.item) } label: {
            HStack(spacing: SQSpace.xs2) {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .font(SQType.body(.semibold))
                    .sqLikePop(trigger: liked)
                Text(verbatim: SignalFormatters.count(likes))
                    .font(SQType.subhead(.bold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, SQSpace.md)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(liked ? "Ne plus aimer" : "J’aime")
        .accessibilityValue(likes == 1 ? Text("1 mention J’aime") : Text("\(likes) j’aime"))
        .accessibilityAddTraits(liked ? .isSelected : [])
        .accessibilityIdentifier("feed.tile.like.\(tile.item.id)")
        .sqAnimation(SQMotion.standard, value: likes)
    }

    @ViewBuilder private var photo: some View {
        if let scope = tile.item.feedImageScope {
            GeometryReader { proxy in
                RemoteImage(url: tile.url, maxDimension: 320, contentMode: .fill, cacheScope: scope) {
                    Rectangle().fill(SQColor.surfaceMuted)
                        .overlay { Image(systemName: "photo").font(SQType.title).foregroundStyle(SQColor.labelSecondary) }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
                .accessibilityHidden(true)
            }
        } else {
            SQColor.surfaceMuted
        }
    }
}
