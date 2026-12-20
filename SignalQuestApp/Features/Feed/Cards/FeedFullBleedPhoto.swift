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

/// Le type métier et la présence de photos sont indépendants. Par exemple,
/// le serveur peut joindre la photo du support à une validation de site.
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
        let site = ["photo", "antenna_photo"].contains(item.cardKind)
        let text = (site ? item.cardText ?? "" : item.displayText).trimmingCharacters(in: .whitespacesAndNewlines)
        let images = item.imageAttachments.compactMap { attachment -> Page? in
            guard let url = Self.imageURL(attachment, thumbnail: false) else { return nil }
            let label = attachment.trimmedAltText ?? (text.isEmpty
                ? String(localized: "Photo partagée") : String(localized: "Photo. \(text)"))
            return Page(url: url, label: label)
        }
        guard !images.isEmpty else { return nil }
        pages = images
        caption = text
        isSite = site
    }

    static func imageURL(_ attachment: SocialPostAttachment, thumbnail: Bool) -> URL? {
        guard attachment.isDisplayableImage else { return nil }
        let urls = thumbnail ? [attachment.thumbnailUrl, attachment.url] : [attachment.url, attachment.thumbnailUrl]
        for case let url? in urls {
            if let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
               url.host?.isEmpty == false { return url }
            // Certains anciens médias sont servis par chemin relatif à l’API.
            if url.scheme == nil, url.host == nil, url.relativeString.hasPrefix("/"),
               let absolute = URL(string: url.relativeString, relativeTo: AppConfig.current.apiBaseURL)?.absoluteURL,
               absolute.host == AppConfig.current.apiBaseURL.host { return absolute }
        }
        return nil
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
    var companionTitle: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var expanded = false

    private var item: UnifiedSocialFeedItem { card.item }

    var body: some View {
        VStack(spacing: 0) {
            PhotoFrame {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    if album.pages.count > 1 { nextButton }
                    Spacer(minLength: 94)
                    footer
                }
                .environment(\.colorScheme, .dark)
                .environment(\.feedOnImage, true)
            }
            .frame(maxWidth: .infinity)
            .background {
                FeedAlbumMedia(item: item, album: album, onOpen: card.onTap,
                               identifier: "feed.hero.\(item.id)", selection: $page, onLike: card.onLike)
            }
            .accessibilityElement(children: .contain)
            if companionTitle == nil { supplements }
        }
        .onChangeCompat(of: album.pages.map(\.url)) { _, _ in page = 0; expanded = false }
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
            place: item.visibleFeedPlace,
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

    private var longCaption: Bool {
        companionTitle == nil && (album.caption.count > 88 || album.caption.contains(where: \.isNewline))
    }

    private var caption: String {
        if expanded { return String(localized: "Voir la publication") }
        if let companionTitle { return companionTitle }
        if album.caption.isEmpty {
            return album.isSite ? String(localized: "Photo d’un support") : String(localized: "Voir la publication")
        }
        return album.caption
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Button(action: card.onTap) {
                VStack(alignment: .leading, spacing: SQSpace.xs2) {
                    if let place = contextualPlace {
                        Label(place, systemImage: "mappin")
                            .font(SQType.subhead(.semibold))
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    }
                    Text(verbatim: caption)
                        .font(expanded ? SQType.callout(.semibold) : SQFont.display(20, .bold, relativeTo: .title2))
                        .lineLimit(longCaption ? 3 : nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("feed.post.text")
                }
                .multilineTextAlignment(.leading)
                .foregroundStyle(SQColor.onGlass)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Voir la publication")
            .accessibilityIdentifier("feed.hero.caption.\(item.id)")
            if longCaption {
                Button {
                    withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { expanded.toggle() }
                } label: {
                    Label(expanded ? "Réduire" : "Lire la suite", systemImage: expanded ? "chevron.up" : "chevron.down")
                        .font(SQType.callout(.semibold)).foregroundStyle(SQColor.onGlass)
                        .frame(minHeight: 44)
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityIdentifier("feed.expand.\(item.id)")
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

    /// Ne jamais empiler les informations techniques sur le sujet de la photo.
    /// Les contenus interactifs restent utilisables au-dessous de l’album.
    @ViewBuilder private var supplements: some View {
        let note = FeedVoiceNote(item: item)
        let hasSignal = item.signal?.rsrp != nil || item.signal?.technology != nil
        if album.isSite || expanded || item.quote != nil || item.poll != nil || note != nil ||
            !item.hashtags.isEmpty || hasSignal {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                if expanded {
                    Text(verbatim: album.caption).font(SQType.body).foregroundStyle(SQColor.label)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("feed.caption.full.\(item.id)")
                }
                if let quote = item.quote { FeedQuoteInset(quote: quote) }
                if let poll = item.poll, let vote = card.onPollVote {
                    FeedPollView(poll: poll, onVote: vote)
                }
                if let note { FeedVoiceNoteView(note: note) }
                if album.isSite {
                    siteDetails
                } else if let signal = item.signal, hasSignal {
                    SignalBarsView(summary: signal)
                }
                if !item.hashtags.isEmpty { CardHashtags(tags: item.hashtags) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SQSpace.lg)
            .padding(.vertical, SQSpace.sm)
        }
    }

    private var siteDetails: some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.sm))
            : AnyLayout(HStackLayout(spacing: SQSpace.sm))
        return layout {
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                if let points = item.earnedPoints {
                    FeedKindLine(symbol: "camera", title: String(localized: "Photo d’un support"), points: points)
                }
                FeedNetworkLine(operator: item.signal?.operator ?? item.metadataString("operator"),
                                technology: nil, detail: shotLabel)
            }
            if item.allowsFeedLocation, let key = item.antennaLink {
                Spacer(minLength: 0)
                FeedOpenCapsule(title: String(localized: "Voir le site"),
                                destination: .link(.site(id: key.siteId, market: key.market, operatorKey: key.operatorKey)),
                                prominent: false, onOpenPost: card.onTap)
            }
        }
    }

    // L’en-tête annonce déjà la ville et la visibilité. Ne pas répéter le lieu
    // et ne pas afficher une seconde indication si la localisation est masquée.
    private var contextualPlace: String? {
        guard item.allowsFeedLocation, item.cardKind != "experience", item.effectiveLocationPrecision != "none" else { return nil }
        let place = album.isSite ? item.metadataString("siteCommune") : item.readablePlaceLabel
        return place == item.cardPlace ? nil : place
    }

    private var shotLabel: String? {
        guard item.allowsFeedLocation, item.cardKind != "experience", item.effectiveLocationPrecision != "none" else { return nil }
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

}

/// Le fil et le détail utilisent le même album et le même ordre de photos.
struct FeedAlbumMedia: View {
    let item: UnifiedSocialFeedItem
    let album: FeedPhotoAlbum
    let onOpen: () -> Void
    var identifier = "signal.detail.photo"
    var selection: Binding<Int>? = nil
    var onLike: (() -> Void)? = nil

    @State private var localPage = 0
    @State private var viewer: Gallery?
    @State private var likePulse: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Gallery: Identifiable {
        let id = UUID()
        let photos: [MessageImageTarget]
        let index: Int
    }

    private var page: Binding<Int> { selection ?? $localPage }

    var body: some View {
        Group {
            if selection != nil {
                media
            } else {
                Color.clear
                    .aspectRatio(1.13, contentMode: .fit)
                    .background { media }
                    .overlay(alignment: .topLeading) {
                        if album.pages.count > 1 {
                            Button {
                                withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) {
                                    localPage = (localPage + 1) % album.pages.count
                                }
                            } label: {
                                Label("\(localPage + 1) / \(album.pages.count)", systemImage: "photo.on.rectangle")
                                    .font(SQType.caption(.bold))
                                    .foregroundStyle(SQColor.onGlass)
                                    .padding(.horizontal, SQSpace.md)
                                    .padding(.vertical, SQSpace.sm)
                                    .background(Color.black.opacity(0.7), in: Capsule())
                                    .frame(minHeight: 44)
                            }
                            .buttonStyle(SQPressButtonStyle())
                            .padding(SQSpace.sm)
                            .accessibilityLabel("Photo suivante")
                            .accessibilityValue(Text("Photo \(localPage + 1) sur \(album.pages.count)"))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
            }
        }
        .onChangeCompat(of: album.pages) { _, _ in localPage = 0; viewer = nil }
        .sqCover(item: $viewer) { session in
            MessageImageViewer(targets: session.photos, initialIndex: session.index,
                               allowsSharing: item.hasPublicFeedMedia && item.offersFeedShare)
        }
    }

    private var media: some View {
        GeometryReader { proxy in
            ZStack {
                if album.pages.count == 1 {
                    photo(album.pages[0], index: 0, size: proxy.size)
                } else {
                    TabView(selection: page) {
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
            case .first: if onLike != nil { like() } else { zoom(index) }
            case .second: zoom(index)
            }
        })
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: image.label))
        .accessibilityAddTraits([.isImage, .isButton])
        .accessibilityHint("Ouvre la photo en plein écran")
        .accessibilityAction { zoom(index) }
        .accessibilityIdentifier(identifier)
    }

    private func like() {
        Haptics.medium()
        if !item.hasReacted(with: FeedReaction.like.rawValue) { onLike?() }
        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { likePulse = UUID() }
    }

    private func zoom(_ index: Int) {
        guard let scope = item.feedImageScope else { onOpen(); return }
        let session: LocalAccountSession?
        switch scope {
        case .privateAccount(let owner): session = owner
        case .publicContent: session = nil
        }
        Haptics.light()
        let targets = album.pages.enumerated().map { position, page in
            MessageImageTarget(id: "\(item.id)-\(position)", url: page.url, accountSession: session)
        }
        viewer = Gallery(photos: targets, index: index)
    }
}
