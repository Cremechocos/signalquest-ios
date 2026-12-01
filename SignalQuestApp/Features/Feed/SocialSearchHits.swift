import SwiftUI

// Recherche de publications par pertinence (choix d'Alexandre du 01/12) : GET /api/social/search,
// plein texte en français (« antenne » trouve « antennes »), classé par pertinence puis par date,
// comme Android et le Web. Explorer cherchait par sous-chaîne, du plus récent au plus ancien.

/// Une publication trouvée : un aperçu, le post entier s'ouvre au toucher.
struct SocialSearchHit: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let text: String
    let createdAt: Date?
    let authorId: String?
    let authorName: String?
    let authorHandle: String?
    let authorAvatarUrl: URL?

    var authorDisplayName: String { MemberIdentity.displayName(authorName, handle: authorHandle) }

    private enum CodingKeys: String, CodingKey { case id, text, createdAt, authorId, authorName, authorHandle, authorAvatarUrl }

    init(id: String, text: String, createdAt: Date? = nil, authorId: String? = nil, authorName: String? = nil,
         authorHandle: String? = nil, authorAvatarUrl: URL? = nil) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.authorId = authorId
        self.authorName = authorName
        self.authorHandle = authorHandle
        self.authorAvatarUrl = authorAvatarUrl
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.decodeFlexibleString(forKey: .id), !id.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "résultat sans id")
        }
        self.id = id
        text = c.decodeFlexibleString(forKey: .text) ?? ""
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? nil
        authorId = c.decodeFlexibleString(forKey: .authorId)
        authorName = c.decodeFlexibleString(forKey: .authorName)
        authorHandle = c.decodeFlexibleString(forKey: .authorHandle)
        authorAvatarUrl = c.decodeFlexibleString(forKey: .authorAvatarUrl).flatMap(URL.init(string:))
    }
}

struct SocialSearchResponse: Decodable {
    let results: [SocialSearchHit]
    private enum CodingKeys: String, CodingKey { case results }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = c.decodeLossyArray([SocialSearchHit].self, forKey: .results)
    }
}

enum SocialSearchQuery {
    /// Le serveur ne cherche qu'à partir de 2 caractères ; un @pseudo ou un #hashtag garde la
    /// recherche d'Explorer, qui sait les lire.
    nonisolated static func usesRankedSearch(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, let first = trimmed.first else { return false }
        return first != "@" && first != "#"
    }
}

/// Ligne d'une publication trouvée : auteur, date, extrait ; toucher ouvre la publication.
struct SocialSearchHitRow: View {
    let hit: SocialSearchHit
    let onOpen: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        Button(action: onOpen) {
            HStack(alignment: .top, spacing: SQSpace.md) {
                SQAvatar(url: hit.authorAvatarUrl, name: hit.authorDisplayName, size: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: SQSpace.xxs) {
                    // Très grand texte : la date passe sous le nom ; sur une ligne, l'un et l'autre
                    // se coupaient (« Ca… · il y a… », IOS-116).
                    (stacked
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: SQSpace.xs))) {
                        Text(verbatim: hit.authorDisplayName)
                            .font(SQType.callout(.bold))
                            .foregroundStyle(SQColor.label)
                            .lineLimit(stacked ? 2 : 1)
                        if let createdAt = hit.createdAt {
                            Text(verbatim: (stacked ? "" : "· ") + createdAt.formatted(.sqRelative))
                                .font(SQType.caption)
                                .foregroundStyle(SQColor.labelSecondary)
                                .lineLimit(stacked ? 2 : 1)
                        }
                    }
                    Text(verbatim: hit.text)
                        .font(SQType.callout)
                        .foregroundStyle(SQColor.label)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
            .padding(SQSpace.md)
            .contentShape(Rectangle())
            .sqEditorialCard()
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: SocialSearchHitRow.accessibilityLabel(hit)))
        .accessibilityHint(Text("Ouvre la publication"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("explore.search.post.\(hit.id)")
    }

    /// « Publication de Léa : texte ».
    nonisolated static func accessibilityLabel(_ hit: SocialSearchHit) -> String {
        let author = hit.authorDisplayName
        let text = hit.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = text.isEmpty
            ? String(localized: "Publication de \(author)")
            : String(localized: "Publication de \(author) : \(text)")
        return SQElision.apply(label, name: author)
    }
}
