import SwiftUI

/// Feed card for `kind = rating` — une évaluation (note en étoiles) d'un signal.
/// Héro = étoiles + tendance, puis contexte antenne (identifiant, RSRP ; la
/// bande reste dans le détail, lot F). N'affiche JAMAIS les notes texte
/// (privées côté serveur).
struct RatingCardView: View {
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

    @Environment(\.feedImmersive) private var immersive
    @Environment(\.dynamicTypeSize) private var typeSize
    private var signal: SocialSignalSummary? { item.signal }
    private var stars: Int {
        guard let value = signal?.ratingStars, (1...5).contains(value) else { return 0 }
        return value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.md2) {
            CardHeader(
                author: item.author,
                place: item.visibleFeedPlace,
                createdAt: item.createdAt,
                kindBadge: nil,
                kindColor: SQColor.warning,
                onAuthorTap: onAuthorTap,
                isPinned: item.isPinned,
                isEdited: item.editedAt != nil,
                placeOnlyForMe: item.placeOnlyForMe
            )

            FeedKindLine(symbol: "star.fill", title: String(localized: "A noté son réseau"), tint: .warning,
                         points: item.earnedPoints)

            FeedResultPanel(onTap: onTap) {
                if let coordinate = item.cardCoordinate {
                    // La bulle est facultative. La note passe sous le plan lorsque
                    // le texte grandit, au lieu de sortir du cadre du plan.
                    FeedPlaceSnapshot(cacheKey: item.id, coordinate: coordinate) {
                        if !separateVerdict {
                            FeedMapBubble { verdict(starSize: 17) }
                        }
                    }
                    .modifier(FeedPanelMap())
                    .accessibilityElement()
                    .accessibilityLabel(Text(verbatim: separateVerdict ? (item.cardPlace ?? "") : spokenVerdict))
                    .accessibilityHidden(separateVerdict)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityIdentifier("feed.rating.map")
                }
                if separateVerdict {
                    verdict(starSize: 22)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: spokenVerdict))
                }
                if immersive {
                    assessment
                } else if !metrics.isEmpty {
                    FeedMetricGrid(metrics: metrics)
                }
                FeedNetworkLine(operator: signal?.operator, technology: signal?.technology, detail: frequency)
            }

            if let text = item.cardText { FeedResultCaption(text: text, onTap: onTap) }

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

    private var separateVerdict: Bool {
        item.cardCoordinate == nil || typeSize >= .xLarge || stars == 0
    }

    /// Les étoiles et leur traduction en mots, de 1 « Très mal » à 5 « Très bien ».
    @ViewBuilder private func verdict(starSize: CGFloat) -> some View {
        if let words = Self.starsWords(stars) {
            let axis = separateVerdict && immersive && typeSize < .xLarge
                ? AnyLayout(HStackLayout(spacing: SQSpace.md))
                : AnyLayout(VStackLayout(spacing: SQSpace.xxs))
            axis {
                HStack(spacing: 3) {
                    ForEach(1...5, id: \.self) { index in
                        Image(systemName: index <= stars ? "star.fill" : "star")
                            .font(.system(size: starSize, weight: .semibold))
                            .foregroundStyle(index <= stars ? SQColor.warning : SQColor.labelTertiary)
                    }
                }
                .sqAnimation(SQMotion.standard, value: stars)
                Text(verbatim: words)
                    .font(separateVerdict ? SQType.title : SQType.callout(.bold))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text("Note non renseignée")
                .font(SQType.callout(.semibold))
                .foregroundStyle(SQColor.labelSecondary)
        }
    }

    private var spokenVerdict: String {
        guard let words = Self.starsWords(stars) else { return String(localized: "Note non renseignée") }
        return [String(localized: "Note \(stars) sur 5"), words].joined(separator: ", ")
    }

    /// L’avis du membre et la qualité mesurée ne sont pas la même information.
    /// La tendance n’est ni calculée à partir des étoiles, ni déduite du RSRP.
    @ViewBuilder private var assessment: some View {
        if quality != nil || trendTag != nil {
            let axis = typeSize >= .xLarge
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.md))
                : AnyLayout(HStackLayout(alignment: .top, spacing: SQSpace.md))
            axis {
                if let quality, let rsrp = signal?.rsrp {
                    let level = SQQualityScale.Signal(rsrp: rsrp)
                    metric(label: String(localized: "Signal · \(SignalFormatters.dbm(rsrp))"),
                           value: quality, icon: level.glyph, ink: SQColor.ink2,
                           fraction: level.glyph == "cellularbars" ? level.barsFraction : nil)
                }
                if let trend = trendTag {
                    metric(label: String(localized: "Tendance"), value: trend.label,
                           icon: trend.symbol, ink: trend.color)
                }
            }
        }
    }

    private func metric(label: String, value: String, icon: String, ink: Color, fraction: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Text(verbatim: label).font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
            HStack(spacing: SQSpace.xs2) {
                Image(systemName: icon, variableValue: fraction)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ink)
                    .accessibilityHidden(true)
                Text(verbatim: value)
                    .font(SQType.heading)
                    .foregroundStyle(SQColor.label)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Les étoiles en mots, communs aux trois apps.
    static func starsWords(_ stars: Int) -> String? {
        switch stars {
        case 1: return String(localized: "Très mal")
        case 2: return String(localized: "Plutôt mal")
        case 3: return String(localized: "Correct")
        case 4: return String(localized: "Plutôt bien")
        case 5: return String(localized: "Très bien")
        default: return nil
        }
    }

    /// Le signal en mots et en dBm, puis la tendance ; rien sans valeur.
    private var metrics: [FeedMetricGrid.Metric] {
        var metrics: [FeedMetricGrid.Metric] = []
        if let quality, let rsrp = signal?.rsrp {
            // Le mot en valeur, le dBm dans le libellé : deux tuiles tiennent sur une rangée.
            metrics.append(.init(label: String(localized: "Signal · \(SignalFormatters.dbm(rsrp))"), value: quality, highlight: true))
        }
        if let trend = trendTag {
            metrics.append(.init(label: String(localized: "Tendance"), value: trend.label))
        }
        return metrics
    }

    /// « 1 800 MHz » quand le serveur la donne en MHz.
    private var frequency: String? {
        guard let raw = signal?.frequency?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        return Double(raw) != nil ? "\(raw) MHz" : raw
    }

    /// « Moyen » pour −95 dBm en 4G ; rien sans mesure.
    private var quality: String? {
        guard let rsrp = signal?.rsrp, Int(exactly: rsrp.rounded()) != nil else { return nil }
        // Un avis porte toujours un RSRP (4G ou 5G) : la techno, souvent « 4G LTE »,
        // n'a pas à passer par les alias de l'échelle.
        let level = SQQualityScale.Signal(rsrp: rsrp)
        return level == .unknown ? nil : level.label
    }

    private var trendTag: (label: String, color: Color, symbol: String)? {
        switch signal?.ratingTrend?.lowercased() {
        case "improved": return (String(localized: "En hausse"), OutageTint.resolvedInk, "arrow.up.right")
        case "degraded": return (String(localized: "En baisse"), SQColor.dangerInk, "arrow.down.right")
        case "same", "stable": return (String(localized: "Stable"), SQColor.labelSecondary, "arrow.right")
        default: return nil
        }
    }
}
