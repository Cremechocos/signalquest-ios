import SwiftUI

extension UnifiedSocialFeedItem {
    /// Le préchargement partagé ne doit jamais conserver le média d'un cercle privé.
    var hasPublicFeedMedia: Bool {
        visibility == "public" && (status ?? "active") == "active" && isShareable
    }

    var feedImageScope: ImageCacheScope? {
        if hasPublicFeedMedia { return .publicContent }
        return LocalAccountScope.sessionSnapshot().map(ImageCacheScope.privateAccount)
    }
}

/// Une photo seule ou un album court. Les cartes composites conservent leurs
/// interactions propres. Ne jamais présenter seulement la partie image d’un post mixte.
struct FeedPhotoAlbum: Equatable {
    struct Page: Equatable {
        let url: URL
        let label: String
    }

    static let maxDimension: CGFloat = 600
    let pages: [Page]
    let caption: String
    let isSite: Bool

    init?(item: UnifiedSocialFeedItem) {
        guard ["post", "photo", "antenna_photo"].contains(item.cardKind), !item.isRepostEntry,
              item.quote == nil, item.poll == nil, item.session == nil,
              !item.attachments.isEmpty else { return nil }
        let site = item.cardKind != "post"
        let text = (site ? item.cardText ?? "" : item.displayText).trimmingCharacters(in: .whitespacesAndNewlines)
        // Les légendes longues gardent toute la largeur de lecture sur le papier.
        guard text.count < 112, text.split(whereSeparator: \.isNewline).count <= 3 else { return nil }
        var images: [Page] = []
        for attachment in item.attachments {
            let kind = attachment.kind.lowercased()
            guard attachment.isDisplayableImage,
                  kind == "image" || kind == "photo" || kind.hasPrefix("image/") else { return nil }
            guard let url = [attachment.url, attachment.thumbnailUrl].compactMap({ $0 }).first(where: Self.supported)
            else { return nil }
            let label = attachment.trimmedAltText ?? (text.isEmpty
                ? String(localized: "Photo partagée") : String(localized: "Photo. \(text)"))
            images.append(Page(url: url, label: label))
        }
        pages = images
        caption = text
        isSite = site
    }

    private static func supported(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }
}

/// Plein cadre de l’onglet Communauté. Le haut et le bas grandissent avec le
/// texte. Le média suit la taille du contenu et garde une zone de geste dégagée.
struct FeedFullBleedPhoto: View {
    let card: FeedItemCard
    let album: FeedPhotoAlbum

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var page = 0
    @State private var viewer: Gallery?
    @State private var likePulse: UUID?

    private struct Gallery: Identifiable {
        let id = UUID()
        let photos: [MessageImageTarget]
        let index: Int
    }

    private var item: UnifiedSocialFeedItem { card.item }

    var body: some View {
        PhotoFrame {
            VStack(alignment: .leading, spacing: 0) {
                header
                if album.pages.count > 1 { nextButton }
                Spacer(minLength: 90)
                footer
            }
            .environment(\.colorScheme, .dark)
        }
        .frame(maxWidth: .infinity)
        .background { media }
        .accessibilityElement(children: .contain)
        .onChangeCompat(of: album.pages) { _, _ in page = 0 }
        .sqCover(item: $viewer) { session in
            MessageImageViewer(targets: session.photos, initialIndex: session.index)
        }
    }

    /// Dans la pile verticale du fil la hauteur proposée est libre. L’auteur reste
    /// au bord haut et les actions au bord bas, même sur une grande largeur iPad.
    private struct PhotoFrame: Layout {
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let width = proposal.width ?? FeedPhotoAlbum.maxDimension
            let content = subviews.first?.sizeThatFits(.init(width: width, height: nil)) ?? .zero
            return CGSize(width: width, height: max(content.height, min(width / 1.13, 550)))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .init(bounds.size))
        }
    }

    private var header: some View {
        CardHeader(
            author: item.author,
            place: item.effectiveLocationPrecision == "none" && !item.placeOnlyForMe ? nil : item.cardPlace,
            createdAt: item.createdAt,
            kindBadge: nil,
            kindColor: SQColor.onGlass,
            onAuthorTap: card.onAuthorTap,
            isPinned: item.isPinned,
            isEdited: item.editedAt != nil,
            placeOnlyForMe: item.placeOnlyForMe
        )
        .padding(.horizontal, SQSpace.lg)
        .padding(.top, SQSpace.lg)
        .padding(.bottom, SQSpace.xs)
        .background { scrim(top: true) }
        .accessibilitySortPriority(3)
    }

    private var nextButton: some View {
        Button {
            Haptics.selection()
            withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) {
                page = (page + 1) % album.pages.count
            }
        } label: {
            HStack(spacing: SQSpace.xs) {
                Image(systemName: "photo.on.rectangle")
                Text(verbatim: "\(page + 1)/\(album.pages.count)").monospacedDigit()
            }
            .font(SQType.caption(.bold))
            .foregroundStyle(SQColor.onGlass)
            .padding(.horizontal, SQSpace.sm2)
            .padding(.vertical, SQSpace.xs2)
            .background(Color.black.opacity(reduceTransparency ? 1 : 0.72), in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel("Photo suivante")
        .accessibilityValue(Text("Photo \(page + 1) sur \(album.pages.count)"))
        .accessibilityIdentifier("feed.hero.next.\(item.id)")
        .accessibilitySortPriority(2)
        .padding(.horizontal, SQSpace.lg)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            if album.isSite {
                FeedKindLine(symbol: "camera", title: String(localized: "Photo d’un support"), points: item.earnedPoints)
            }
            Button(action: card.onTap) {
                VStack(alignment: .leading, spacing: SQSpace.xs2) {
                    if let place = contextualPlace {
                        Label(place, systemImage: "mappin")
                            .font(SQType.subhead(.semibold))
                    }
                    Text(verbatim: album.caption.isEmpty ? String(localized: "Voir la publication") : album.caption)
                        .font(album.caption.isEmpty ? SQType.heading : SQFont.display(20, .bold, relativeTo: .title2))
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        .accessibilityIdentifier("feed.post.text")
                }
                .foregroundStyle(SQColor.onGlass)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Voir la publication")
            .accessibilityIdentifier("feed.hero.caption.\(item.id)")
            if album.isSite {
                FeedNetworkLine(operator: item.signal?.operator ?? item.metadataString("operator"),
                                technology: nil, detail: shotLabel)
                if let key = item.antennaLink {
                    FeedOpenCapsule(title: String(localized: "Voir le site"),
                                    destination: .link(.site(id: key.siteId, market: key.market, operatorKey: key.operatorKey)),
                                    prominent: false, onOpenPost: card.onTap)
                }
            } else if let signal = item.signal, signal.rsrp != nil || signal.technology != nil {
                SignalBarsView(summary: signal)
            }
            if !item.hashtags.isEmpty {
                CardHashtags(tags: item.hashtags).padding(.vertical, SQSpace.sm2)
            }
            CardActionsBar(
                item: item, onLike: card.onLike, onRepost: card.onRepost,
                onComment: card.onComment, onFavorite: card.onFavorite,
                onShare: card.onShare, onReact: card.onReact
            )
            .padding(.vertical, SQSpace.xs)

        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.bottom, SQSpace.sm)
        .background { scrim(top: false) }
    }

    // L’en-tête annonce déjà la ville et la visibilité. Ne pas répéter le lieu
    // et ne pas afficher une seconde indication si la localisation est masquée.
    private var contextualPlace: String? {
        guard item.effectiveLocationPrecision != "none" else { return nil }
        let place = album.isSite ? item.metadataString("siteCommune") : item.readablePlaceLabel
        return place == item.cardPlace ? nil : place
    }

    private var shotLabel: String? {
        guard item.effectiveLocationPrecision != "none" else { return nil }
        return PhotoCardView.shotLabel(meters: item.metadataNumber("photoDistanceMeters"),
                                       degrees: item.metadataNumber("photoDirectionDegrees"))
    }

    /// Le voile se dissipe dans la partie libre de la photo, sans ligne
    /// de séparation. En contraste renforcé le texte repose sur du noir.
    private func scrim(top: Bool) -> some View {
        let solid = reduceTransparency || contrast == .increased
        let outer = Color.black.opacity(solid ? 1 : (top ? 0.72 : 0.88))
        let inner = Color.black.opacity(solid ? 1 : 0.59)
        let fade: CGFloat = top ? 74 : 85
        return LinearGradient(colors: [outer, inner], startPoint: top ? .top : .bottom,
                              endPoint: top ? .bottom : .top)
            .overlay(alignment: top ? .bottom : .top) {
                LinearGradient(colors: [inner, .clear],
                               startPoint: top ? .top : .bottom, endPoint: top ? .bottom : .top)
                    .frame(height: fade)
                    .offset(y: top ? fade : -fade)
            }
            .allowsHitTesting(false)
    }

    private var media: some View {
        GeometryReader { proxy in
            ZStack {
                if album.pages.count == 1 {
                    photo(album.pages[0], index: 0, size: proxy.size)
                } else {
                    TabView(selection: $page) {
                        ForEach(album.pages.indices, id: \.self) { index in
                            photo(album.pages[index], index: index, size: proxy.size)
                                .tag(index)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }
                if let likePulse {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 82, weight: .bold))
                        .foregroundStyle(SQColor.like)
                        .shadow(color: .black.opacity(0.35), radius: 8)
                        .transition(.scale.combined(with: .opacity))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .task(id: likePulse) {
                            do { try await Task.sleep(for: .milliseconds(520)) } catch { return }
                            withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { self.likePulse = nil }
                        }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .background(Color.black)
        .accessibilitySortPriority(1)
    }

    private func photo(_ image: FeedPhotoAlbum.Page, index: Int, size: CGSize) -> some View {
        Group {
            if let scope = item.feedImageScope {
                RemoteImage(url: image.url, maxDimension: FeedPhotoAlbum.maxDimension, contentMode: .fill,
                            cacheScope: scope, showsFailureUI: true) {
                    Color.black.overlay(SQSpinner().tint(SQColor.onGlass))
                }
            } else {
                Color.black.overlay(Image(systemName: "photo").foregroundStyle(SQColor.onGlass))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(Rectangle())
        .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { tap in
            switch tap {
            case .first: like()
            case .second: zoom(index)
            }
        })
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: image.label))
        .accessibilityAddTraits([.isImage, .isButton])
        .accessibilityHint(item.hasPublicFeedMedia && item.allowsShare
                           ? Text("Ouvre la photo en plein écran") : Text("Voir la publication"))
        .accessibilityAction { zoom(index) }
        .accessibilityIdentifier("feed.hero.\(item.id)")
    }

    private func like() {
        Haptics.medium()
        if !item.hasReacted(with: FeedReaction.like.rawValue) { card.onLike() }
        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { likePulse = UUID() }
    }

    private func zoom(_ index: Int) {
        // Le visionneur fournit un partage système. Un post non partageable
        // conserve son parcours de détail et ses droits d’origine.
        guard item.hasPublicFeedMedia, item.allowsShare else { card.onTap(); return }
        Haptics.light()
        let targets = album.pages.enumerated().map { position, page in
            MessageImageTarget(id: "\(item.id)-\(position)", url: page.url, accountSession: nil)
        }
        viewer = Gallery(photos: targets, index: index)
    }
}
