import SwiftUI

/// Specialised feed card for `kind = validation` : l'identifiant trouvé, la
/// méthode et le nombre de confirmations. PCI, Cell, bande et secteurs restent dans le
/// détail (lot F : résumé radio au fil, détail ailleurs).
struct ValidationCardView: View {
    let item: UnifiedSocialFeedItem
    var onTap: () -> Void
    var onLike: () -> Void
    var onRepost: () -> Void
    var onComment: () -> Void
    var onFavorite: () -> Void
    var onShare: () -> Void
    var onAuthorTap: (() -> Void)? = nil
    /// Réaction emoji (appui long sur ❤️). Repli sur onLike si absent.
    var onReact: ((String) -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.feedImmersive) private var immersive

    private var signal: SocialSignalSummary? { item.signal }

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.md2) {
            CardHeader(
                author: item.author,
                place: nil, // La commune est sous le titre, avec le secteur.
                createdAt: item.createdAt,
                kindBadge: nil,
                kindColor: SQColor.success,
                onAuthorTap: onAuthorTap,
                isPinned: item.isPinned,
                isEdited: item.editedAt != nil,
                placeOnlyForMe: item.placeOnlyForMe
            )

            FeedResultPanel(tint: SQColor.success, onTap: onTap) {
                if immersive {
                    identity
                } else {
                    FeedKindLine(symbol: "checkmark", title: String(localized: "Antenne identifiée"), tint: .success,
                                 points: item.earnedPoints)
                    siteTitle
                    confirmations
                }
                FeedNetworkLine(operator: signal?.operator, technology: signal?.technology, detail: frequency)
            }
            if let text = item.cardText { FeedResultCaption(text: text, onTap: onTap) }
            if item.allowsFeedLocation, let key = item.antennaLink {
                FeedOpenCapsule(title: String(localized: "Voir sur la carte"), symbol: "map",
                                destination: .link(.site(id: key.siteId, market: key.market, operatorKey: key.operatorKey)),
                                onOpenPost: onTap)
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

    /// L’antenne et sa validation sont figurées sans épingle géographique :
    /// le lieu d’une observation ne positionne pas le support.
    private var identity: some View {
        let axis = dynamicTypeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.sm))
            : AnyLayout(HStackLayout(spacing: SQSpace.md))
        return axis {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(OutageTint.resolvedInk)
                    .frame(width: 62, height: 62)
                    .background(SQColor.successSoft, in: Circle())
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(OutageTint.resolvedInk)
                    .background(SQColor.surface, in: Circle())
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                if siteName != nil {
                    Text("Antenne identifiée")
                        .font(SQType.caption(.semibold))
                        .foregroundStyle(OutageTint.resolvedInk)
                }
                siteTitle
                FlowRow(spacing: SQSpace.sm) {
                    confirmations
                    if let points = item.earnedPoints {
                        SQEditorialTag(text: String(localized: "+\(points) pts"), color: SQColor.success)
                            .accessibilityLabel(String(localized: "\(points) points gagnés"))
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feed.kind")
    }

    private var siteTitle: some View {
        VStack(alignment: .leading, spacing: SQSpace.xxs) {
            Text(verbatim: title)
                .font(SQType.metricSmall)
                .foregroundStyle(SQColor.label)
            if let placeLine {
                Text(verbatim: item.placeOnlyForMe ? String(localized: "\(placeLine), visible de toi seul") : placeLine)
                    .font(SQType.subhead)
                    .foregroundStyle(SQColor.labelSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var confirmations: some View {
        if let count = signal?.validationCount, count > 0 {
            Text("\(count) confirmations")
                .font(SQType.caption(.semibold))
                .monospacedDigit()
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.numericText())
                .sqAnimation(SQMotion.standard, value: count)
        }
    }

    /// Le nom du support, sinon « Antenne Orange identifiée ».
    private var title: String {
        if let siteName { return siteName }
        if let op = signal?.operator.map({ SQBrand.operatorName($0) ?? $0 }) {
            return String(localized: "Antenne \(op) identifiée")
        }
        return String(localized: "Antenne identifiée")
    }

    /// Commune et secteur identifié : ce que l'identification a apporté.
    private var placeLine: String? {
        guard item.allowsFeedLocation else { return nil }
        let sector = item.metadataString("sector") ?? signal?.sectors?.first.map(String.init)
        let parts = [item.visibleFeedPlace,
                     sector.map { String(localized: "secteur \($0) identifié") }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var frequency: String? {
        guard let raw = signal?.frequency?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        return Double(raw) != nil ? "\(raw) MHz" : raw
    }

    /// Nom du site identifié, s'il dit autre chose que la commune.
    private var siteName: String? {
        guard item.allowsFeedLocation else { return nil }
        let city = signal?.city?.trimmingCharacters(in: .whitespacesAndNewlines)
        return [signal?.siteName, signal?.siteLabel]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && $0 != city }
    }
}
