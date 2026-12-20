import SwiftUI

// Citations et repartages visibles dans le fil (contrat social-quotes r3, planche validée par
// Alexandre le 30/11) : le bandeau d'un repartage et l'encart d'un post cité.

private struct FeedCardRepostKey: EnvironmentKey {
    static var defaultValue: SocialRepostAttribution? { nil }
}

private struct FeedOpenProfileKey: EnvironmentKey {
    static var defaultValue: ((SocialFeedAuthor) -> Void)? { nil }
}

private struct FeedOpenPostKey: EnvironmentKey {
    static var defaultValue: ((String) -> Void)? { nil }
}

extension EnvironmentValues {
    /// Repartage qui a fait remonter la carte (§B-2) : son en-tête porte le bandeau.
    var feedCardRepost: SocialRepostAttribution? {
        get { self[FeedCardRepostKey.self] }
        set { self[FeedCardRepostKey.self] = newValue }
    }

    /// Ouvre le profil d'un membre nommé dans une carte (bandeau de repartage). Posée par l'écran.
    var feedOpenProfile: ((SocialFeedAuthor) -> Void)? {
        get { self[FeedOpenProfileKey.self] }
        set { self[FeedOpenProfileKey.self] = newValue }
    }

    /// Ouvre une publication par son id brut (encart d'un post cité). Posée par l'écran.
    var feedOpenPost: ((String) -> Void)? {
        get { self[FeedOpenPostKey.self] }
        set { self[FeedOpenPostKey.self] = newValue }
    }
}

/// Textes des citations et des repartages, vérifiables sans écran.
enum FeedQuoteText {
    /// « Léa a repartagé », « Tu as repartagé » quand c'est le lecteur (§B-2).
    nonisolated static func repostLine(_ repost: SocialRepostAttribution, currentUserId: String?) -> String {
        if let currentUserId, !currentUserId.isEmpty, repost.author.id == currentUserId {
            return String(localized: "Tu as repartagé")
        }
        return String(localized: "\(repost.author.displayName) a repartagé")
    }

    /// Ce que VoiceOver lit pour l'encart : qui, puis le texte.
    nonisolated static func insetLabel(_ post: UnifiedSocialFeedItem) -> String {
        let text = post.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = post.author.displayName
        // Une phrase entière par cas : la ponctuation suit la langue (« : » en français, « : » sans
        // espace avant en anglais).
        let label = text.isEmpty
            ? String(localized: "Publication citée de \(author)")
            : String(localized: "Publication citée de \(author) : \(text)")
        return SQElision.apply(label, name: author)
    }
}

/// Bandeau d'un repartage, en tête de la carte d'origine : toucher le nom ouvre son profil.
struct FeedRepostLine: View {
    let repost: SocialRepostAttribution
    @Environment(\.feedOpenProfile) private var openProfile

    var body: some View {
        let text = FeedQuoteText.repostLine(repost, currentUserId: LocalAccountScope.currentUserId)
        let label = Label {
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "arrow.2.squarepath")
                .accessibilityHidden(true)
        }
        .font(SQType.caption(.semibold))
        .foregroundStyle(SQColor.labelSecondary)

        if let openProfile {
            Button { openProfile(repost.author) } label: {
                label
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Ouvre le profil"))
            .accessibilityIdentifier("feed.repostedBy")
        } else {
            label
                .accessibilityIdentifier("feed.repostedBy")
        }
    }
}

/// Encart du post cité dans une citation (§A-3) : un aperçu ; toucher ouvre le post cité, les
/// boutons de la carte visent la citation. Un seul niveau : un post cité qui cite à son tour
/// montre « Cite une publication ».
struct FeedQuoteInset: View {
    let quote: SocialQuotedPost
    @Environment(\.feedOpenPost) private var openPost

    var body: some View {
        switch quote {
        case .available(let post):
            available(post)
        case .unavailable:
            unavailable
        case .omitted:
            // Hors encart, le serveur ne sert jamais « omitted » : rien d'inventé.
            EmptyView()
        }
    }

    @ViewBuilder
    private func available(_ post: UnifiedSocialFeedItem) -> some View {
        let content = VStack(alignment: .leading, spacing: SQSpace.sm) {
            header(post)
            HStack(alignment: .top, spacing: SQSpace.sm2) {
                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    let text = post.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        Text(verbatim: text)
                            .font(SQType.callout)
                            .foregroundStyle(SQColor.label)
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let measures = Self.speedtestMeasures(post) { measuresRow(measures) }
                    if post.quote != nil { citesAPublication }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let thumbnail = Self.thumbnailURL(post), let scope = post.feedImageScope {
                    RemoteImage(url: thumbnail, maxDimension: 128, contentMode: .fill, cacheScope: scope, showsFailureUI: false) {
                        Rectangle().fill(SQColor.surfaceMuted)
                    }
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: SQRadius.sm, style: .continuous))
                    .accessibilityHidden(true)
                }
            }
        }
        .padding(SQSpace.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        .overlay(alignment: .leading) {
            Capsule().fill(SQColor.brandRed).frame(width: 3).padding(.vertical, SQSpace.md)
        }
        .contentShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))

        if let openPost, let postId = quote.openablePostId {
            Button { openPost(postId) } label: { content }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: FeedQuoteText.insetLabel(post)))
                .accessibilityHint(Text("Ouvre la publication citée"))
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("feed.quote")
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: FeedQuoteText.insetLabel(post)))
                .accessibilityIdentifier("feed.quote")
        }
    }

    private func header(_ post: UnifiedSocialFeedItem) -> some View {
        HStack(spacing: SQSpace.sm) {
            SQAvatar(url: post.author.avatarUrl, name: post.author.displayName, size: 22)
                .accessibilityHidden(true)
            Text(verbatim: post.author.displayName)
                .font(SQType.caption(.bold))
                .foregroundStyle(SQColor.label)
                .lineLimit(1)
            if let meta = Self.metaLine(post) {
                Text(verbatim: "· " + meta)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .lineLimit(1)
            }
        }
    }

    private var citesAPublication: some View {
        HStack(spacing: SQSpace.xs) {
            Image(systemName: "quote.opening")
                .accessibilityHidden(true)
            Text("Cite une publication")
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .accessibilityHidden(true)
        }
        .font(SQType.caption(.semibold))
        .foregroundStyle(SQColor.labelSecondary)
        .accessibilityIdentifier("feed.quote.cites")
    }

    private var unavailable: some View {
        HStack(spacing: SQSpace.sm) {
            Image(systemName: "eye.slash")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(SQColor.labelSecondary)
                .accessibilityHidden(true)
            Text("Publication indisponible")
                .font(SQType.caption(.bold))
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(SQSpace.sm2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SQColor.chip.opacity(0.5), in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
                .strokeBorder(SQColor.label.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feed.quote.unavailable")
    }

    private func measuresRow(_ measures: [(label: LocalizedStringKey, value: String, unit: String)]) -> some View {
        HStack(alignment: .top, spacing: SQSpace.sm) {
            ForEach(Array(measures.enumerated()), id: \.offset) { _, measure in
                VStack(alignment: .leading, spacing: 2) {
                    Text(measure.label)
                        .font(SQType.micro(.bold))
                        .foregroundStyle(SQColor.labelSecondary)
                        .textCase(.uppercase)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(verbatim: measure.value)
                            .font(SQType.callout(.bold))
                            .monospacedDigit()
                        Text(verbatim: measure.unit)
                            .font(SQType.micro(.semibold))
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(SQSpace.sm)
        .background(SQColor.chip.opacity(0.6), in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
    }

    /// « Lyon 3e · il y a 2 h » : le lieu servi pour ce lecteur, puis l'heure.
    static func metaLine(_ post: UnifiedSocialFeedItem) -> String? {
        let parts = [post.visibleFeedPlace, post.createdAt.map { $0.formatted(.sqRelative) }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Chiffres d'un speedtest cité (descendant, montant, ping), quand le post en porte.
    static func speedtestMeasures(_ post: UnifiedSocialFeedItem) -> [(label: LocalizedStringKey, value: String, unit: String)]? {
        guard post.cardKind == "speedtest", let signal = post.signal else { return nil }
        var measures: [(label: LocalizedStringKey, value: String, unit: String)] = []
        if let down = signal.downloadMbps { measures.append(("Descendant", Self.rate(down), "Mb/s")) }
        if let up = signal.uploadMbps { measures.append(("Montant", Self.rate(up), "Mb/s")) }
        if let ping = signal.pingMs { measures.append(("Ping", ping.formatted(.number.precision(.fractionLength(0))), "ms")) }
        return measures.isEmpty ? nil : measures
    }

    private static func rate(_ mbps: Double) -> String {
        mbps.formatted(.number.precision(.fractionLength(mbps < 10 ? 1 : 0)))
    }

    /// Vignette d'une photo citée (photo ou publication illustrée).
    static func thumbnailURL(_ post: UnifiedSocialFeedItem) -> URL? {
        switch post.cardKind {
        case "photo", "antenna_photo": return PhotoCardView.heroURL(for: post)
        case "speedtest", "experience", "validation", "coverage", "session", "drive_test", "outage", "rating": return nil
        default: return PostCardView.imageURL(for: post)
        }
    }
}
