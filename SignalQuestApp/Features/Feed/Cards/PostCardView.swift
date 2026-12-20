import SwiftUI

/// Default card for "free form" posts (kind=`post`). Renders text + optional
/// image attachment + a thin signal hint when the payload carries one.
struct PostCardView: View {
    let item: UnifiedSocialFeedItem
    var onTap: () -> Void = {}
    var onLike: () -> Void = {}
    var onRepost: () -> Void = {}
    var onComment: () -> Void = {}
    var onFavorite: () -> Void = {}
    var onShare: () -> Void = {}
    var onAuthorTap: (() -> Void)? = nil
    /// Réaction emoji (appui long sur ❤️). Repli sur onLike si absent.
    var onReact: ((String) -> Void)? = nil
    /// Vote sur le sondage attaché, s'il y en a un.
    var onPollVote: ((FeedPoll.Option) -> Void)? = nil

    /// Première photo et sa taille d'affichage : le fil la précharge avec les mêmes valeurs,
    /// donc dans la même entrée du cache (E5).
    static let imageMaxDimension: CGFloat = 440

    static func imageURL(for item: UnifiedSocialFeedItem) -> URL? {
        guard let attachment = item.imageAttachments.first else { return nil }
        return attachment.thumbnailUrl ?? attachment.url
    }

    var body: some View {
        let album = FeedPhotoAlbum(item: item)
        let missingPhoto = album == nil && ["photo", "antenna_photo"].contains(item.cardKind)
        VStack(alignment: .leading, spacing: SQSpace.sm2) {
            CardHeader(
                    author: item.author,
                    place: item.visibleFeedPlace,
                    createdAt: item.createdAt,
                    kindBadge: nil,
                    kindColor: SQColor.label,
                    onAuthorTap: onAuthorTap,
                    isPinned: item.isPinned,
                    isEdited: item.editedAt != nil,
                    placeOnlyForMe: item.placeOnlyForMe
                )

            if missingPhoto {
                FeedResultPanel(link: item.photoSiteLink, onTap: onTap) {
                    FeedKindLine(symbol: "photo.badge.exclamationmark",
                                 title: String(localized: "Photo indisponible"), points: item.earnedPoints)
                    if let caption = item.cardText {
                        Text(verbatim: caption)
                            .font(SQType.body)
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    FeedNetworkLine(operator: item.signal?.operator ?? item.metadataString("operator"), technology: nil)
                }
                .accessibilityIdentifier("feed.photo.unavailable")
            } else if !item.displayText.isEmpty {
                Button(action: onTap) {
                    Text(verbatim: item.displayText)
                        .font(SQType.body)
                        .lineSpacing(3)
                        .foregroundStyle(SQColor.label)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("feed.post.text")
            }
            if let quote = item.quote { FeedQuoteInset(quote: quote) }
            if let poll = item.poll, let onPollVote {
                FeedPollView(poll: poll, onVote: onPollVote)
            }
            if let voiceNote = FeedVoiceNote(item: item) { FeedVoiceNoteView(note: voiceNote) }
            if let album {
                FeedAlbumMedia(item: item, album: album, onOpen: onTap, identifier: "feed.photo.\(item.id)", onLike: onLike)
            }
            if !item.hashtags.isEmpty { CardHashtags(tags: item.hashtags) }
            if let signal = item.signal, signal.rsrp != nil || signal.technology != nil {
                SignalBarsView(summary: signal)
            }
            if !missingPhoto, item.displayText.isEmpty, album == nil {
                Button(action: onTap) {
                    HStack(spacing: SQSpace.sm) {
                        Text("Voir la publication")
                        Image(systemName: "chevron.right").font(SQType.caption(.bold))
                    }
                    .font(SQType.callout(.semibold))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityIdentifier("feed.open")
            }
            CardActionsBar(
                item: item,
                onLike: onLike,
                onRepost: onRepost,
                onComment: onComment,
                onFavorite: onFavorite,
                onShare: onShare,
                onReact: onReact
            )
        }
        .padding(SQSpace.lg)
        .feedPostSurface()
        .accessibilityElement(children: .contain)
    }
}

struct SignalBarsView: View {
    let summary: SocialSignalSummary?

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            if summary?.rsrp == nil && summary?.technology == nil {
                Image(systemName: "antenna.radiowaves.left.and.right.slash")
                Text("Radio indisponible sur iOS")
                    .font(SQType.caption)
            } else {
                // Des barres seulement pour un niveau mesuré : la technologie seule
                // n'en dit rien, trois barres sur quatre étaient un faux niveau (F-13).
                // Niveau et teinte de l'échelle commune, comme la carte et CarPlay :
                // les barres étaient toujours vertes, même sur un signal critique (21/11).
                if let quality {
                    Image(systemName: quality.glyph,
                          variableValue: quality.glyph == "cellularbars" ? quality.barsFraction : nil)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(quality.color)
                }
                if let technology = summary?.technology {
                    Text(verbatim: technology)
                        .font(SQType.micro)
                }
            }
        }
        .foregroundStyle(SQColor.labelSecondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    var accessibilityText: String {
        let technology = summary?.technology ?? ""
        guard let rsrp = summary?.rsrp else {
            return technology.isEmpty ? String(localized: "Radio indisponible sur iOS") : String(localized: "Réseau \(technology)")
        }
        var signal = String(localized: "Signal \(SignalFormatters.dbm(rsrp))")
        if let quality { signal += ", \(quality.label.lowercased())" }
        return technology.isEmpty ? signal : "\(signal), \(technology)"
    }

    /// Niveau de l'échelle commune, aux seuils de la technologie du post ; sans
    /// technologie lisible, aux seuils du RSRP. `nil` sans mesure valable.
    var quality: SQQualityScale.Signal? {
        guard let rsrp = summary?.rsrp else { return nil }
        let byTechnology = SQQualityScale.Signal(dbm: rsrp, technology: summary?.technology)
        let quality = byTechnology == .unknown ? SQQualityScale.Signal(rsrp: rsrp) : byTechnology
        return quality == .unknown ? nil : quality
    }
}
