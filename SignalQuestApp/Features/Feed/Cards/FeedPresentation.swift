import SwiftUI

private struct FeedImmersiveKey: EnvironmentKey {
    static let defaultValue = false
}

private struct FeedCoverKey: EnvironmentKey {
    static let defaultValue = false
}

private struct FeedOnImageKey: EnvironmentKey {
    static let defaultValue = false
}

private struct FeedQuoteActionKey: EnvironmentKey {
    static var defaultValue: (() -> Void)? { nil }
}

extension EnvironmentValues {
    var feedQuoteAction: (() -> Void)? {
        get { self[FeedQuoteActionKey.self] }
        set { self[FeedQuoteActionKey.self] = newValue }
    }

    /// Le fil, les profils et le détail partagent le même rythme de lecture.
    var feedImmersive: Bool {
        get { self[FeedImmersiveKey.self] }
        set { self[FeedImmersiveKey.self] = newValue }
    }

    /// L'auteur et les interactions sont déjà sur la photo qui précède le contenu métier.
    var feedHasCover: Bool {
        get { self[FeedCoverKey.self] }
        set { self[FeedCoverKey.self] = newValue }
    }

    var feedOnImage: Bool {
        get { self[FeedOnImageKey.self] }
        set { self[FeedOnImageKey.self] = newValue }
    }
}

private struct FeedPostSurface: ViewModifier {
    @Environment(\.feedImmersive) private var immersive

    @ViewBuilder func body(content: Content) -> some View {
        if immersive {
            // Les cartes historiques ont déjà une marge interne de 16 points.
            // Garder uniquement la marge de la colonne dans le fil.
            content
                .padding(.horizontal, -SQSpace.lg)
                .padding(.vertical, -SQSpace.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) {
                    Divider().overlay(SQColor.separator).accessibilityHidden(true)
                }
        } else {
            content.sqEditorialCard()
        }
    }
}

extension View {
    func feedPostSurface() -> some View { modifier(FeedPostSurface()) }
}

/// Le lieu reste celui que l'auteur a choisi de rendre visible. Les identifiants
/// internes ne sont pas un nom de lieu et la précision "none" n’est pas un quartier.
extension UnifiedSocialFeedItem {
    var allowsFeedLocation: Bool {
        guard signal?.detailsHidden != true else { return false }
        if canManage { return true }
        return isShareable && effectiveLocationPrecision == "city" && cardKind != "experience"
    }

    var visibleFeedPlace: String? {
        guard allowsFeedLocation, cardKind != "experience" else { return nil }
        return cardPlace
    }

    var offersFeedShare: Bool { isShareable && allowsShare && visibility != "private" }
}


/// Même densité que le fil chargé, sans faux compte, lieu ou compteur.
struct FeedReadingSkeleton: View {
    @Environment(\.sqIsWideAndShort) private var isShort

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.lg) {
            HStack(spacing: SQSpace.md) {
                ForEach(0..<6, id: \.self) { _ in
                    SQAvatarShape().fill(SQColor.chip).frame(width: 48, height: 48)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            Rectangle().fill(SQColor.surfaceMuted)
                .aspectRatio(FeedPhotoFrame.ratio(isShort: isShort), contentMode: .fit)
                .padding(.horizontal, -SQSpace.lg)
            HStack(spacing: SQSpace.sm) {
                SQAvatarShape().fill(SQColor.chip).frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    Capsule().fill(SQColor.chip).frame(width: 124, height: 12)
                    Capsule().fill(SQColor.chip).frame(width: 90, height: 8)
                }
            }
        }
        .sqShimmer()
        .accessibilityHidden(true)
    }
}

/// Conserver la publication visible pendant le choix de la conversation.
struct FeedSharePreview: View {
    let post: UnifiedSocialFeedItem

    var body: some View {
        HStack(alignment: .top, spacing: SQSpace.md) {
            if let image = post.imageAttachments.first, let url = FeedPhotoAlbum.imageURL(image, thumbnail: true),
               let scope = post.feedImageScope {
                RemoteImage(url: url, maxDimension: 76, contentMode: .fill, cacheScope: scope) {
                    SQColor.chip
                }
                .frame(width: 70, height: 74)
                .clipShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                .accessibilityHidden(true)
            } else {
                SQAvatar(url: post.author.avatarUrl, name: post.author.displayName, size: 40)
            }
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text(verbatim: post.author.displayName).font(SQType.callout(.bold))
                if !post.displayText.isEmpty {
                    Text(verbatim: post.displayText).font(SQType.subhead).lineLimit(3)
                        .foregroundStyle(SQColor.labelSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(SQSpace.cardPadding)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
