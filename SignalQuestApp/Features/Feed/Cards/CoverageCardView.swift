import SwiftUI
import MapKit
import Network
import os

/// Specialised feed card for `kind = coverage` (or `session`) : Distance /
/// Durée / Mesures / Signal moy. Une mesure isolée montre sa techno et son
/// signal ; Cell et PCI restent dans le détail (lot F).
struct CoverageCardView: View {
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
    @Environment(\.networkVocabulary) private var vocabulary

    private var signal: SocialSignalSummary? { item.signal }
    private var accent: Color { TechAccent.color(for: signal?.technology ?? bestDetectedTech) }
    private var hasSessionAggregate: Bool {
        signal?.distanceMeters != nil || signal?.pointsCount != nil
    }

    /// Série touchée par le membre ; nil : la première (trajet à plusieurs SIM, 21/12).
    @State private var chosenSeries: String?

    /// Séries qu'on peut choisir : vide tant que les points de l'aperçu ne portent pas leur série.
    private var seriesChoices: [String] {
        SessionSeriesSelection.choices(block: item.session, points: signal?.mapPoints ?? [])
    }

    private var shownSeries: String? { SessionSeriesSelection.shown(chosenSeries, among: seriesChoices) }

    /// Points de la série montrée ; tous sans choix possible.
    private var shownMapPoints: [SocialMapPoint] {
        SessionSeriesSelection.points(signal?.mapPoints ?? [], series: shownSeries)
    }

    /// Tracé d'une session ou d'un drive test (au moins 2 points), vide sans tracé, nil sinon :
    /// la même règle que le détail, jamais de repli sur une position isolée.
    private var trace: [CLLocationCoordinate2D]? {
        guard item.allowsFeedLocation else { return nil }
        return SignalDetailSheet.trace(kind: item.kind, points: shownMapPoints)
    }

    /// Cadre du plan : tous les points, pour que le fond (mis en cache par publication)
    /// et le cadrage ne bougent pas quand on change de série.
    private var traceFrame: [CLLocationCoordinate2D] {
        (signal?.mapPoints ?? []).map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }

    /// Points du tracé avec leur signal (#957) ; vide quand le serveur ne sert pas
    /// encore la techno par point : le tracé garde alors une seule couleur.
    private var tracePoints: [SessionSignalTrace.Point] {
        let points = shownMapPoints
        guard points.contains(where: { $0.technology != nil }) else { return [] }
        return points.map { SessionSignalTrace.Point(technology: $0.technology, signalStrength: $0.signalStrength) }
    }

    /// Tracé dont aucun point ne porte sa techno : gris « pas de mesure », comme un point
    /// sans techno, jamais la couleur de `signal.technology`, qui est la génération la plus
    /// haute rencontrée (Q4 du contrat des posts automatiques, Alexandre 14/11 : tracé seul).
    static let traceFallbackState: SQQualityScale.Signal = .unknown

    /// Meilleure génération détectée (5G > 4G > 3G > 2G) plutôt que le premier élément
    /// du tableau (ordre arbitraire) : une session 5G NSA détecte « 4G » ET « 5G » — il ne
    /// faut pas afficher « 4G ». Sert de repli quand le backend n'expose pas `technology`.
    private var bestDetectedTech: String? {
        signal?.detectedTechs.max { Self.generationRank($0) < Self.generationRank($1) }
    }

    private static func generationRank(_ tech: String) -> Int {
        let t = tech.uppercased()
        if t.contains("5G") || t.contains("NR") { return 5 }
        if t.contains("4G") || t.contains("LTE") { return 4 }
        if t.contains("3G") || t.contains("UMTS") || t.contains("HSPA") || t.contains("WCDMA") { return 3 }
        if t.contains("2G") || t.contains("GSM") || t.contains("EDGE") || t.contains("GPRS") { return 2 }
        return 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.md2) {
            // Le bilan de trajet ne révèle jamais le lieu de départ.
            CardHeader(
                author: item.author,
                place: item.session == nil ? item.visibleFeedPlace : nil,
                createdAt: item.createdAt,
                kindBadge: nil,
                kindColor: SQColor.ink2,
                onAuthorTap: onAuthorTap,
                isPinned: item.isPinned,
                isEdited: item.editedAt != nil,
                placeOnlyForMe: item.placeOnlyForMe
            )

            if let block = item.session {
                sessionPostContent(block)
            } else {
                legacyContent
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

    private func route(_ coordinates: [CLLocationCoordinate2D]) -> some View {
        let points = tracePoints
        return CoverageRouteThumbnail(
            postId: item.id, coordinates: coordinates, frameCoordinates: traceFrame, lineColor: Self.traceFallbackState.color,
            states: points.isEmpty ? nil : SessionSignalTrace.states(points),
            spokenSummary: points.isEmpty ? nil : SessionSignalTrace.spokenSummary(points)
        )
        .modifier(FeedPanelMap())
    }

    /// Le résumé du trajet conserve l’analyse multi-SIM et ses médianes.
    /// Trajet privé (D2) : sans tracé servi, le bilan commence aux mesures.
    @ViewBuilder
    private func sessionPostContent(_ block: SocialSessionPostBlock) -> some View {
        FeedKindLine(symbol: block.source == .driveTest ? "car" : "point.topleft.down.curvedto.point.bottomright.up",
                     title: SessionPostText.title(block.source), points: item.earnedPoints)
        let path = trace ?? []
        let link: FeedActivity.Link? = item.allowsFeedLocation && !block.id.isEmpty
            ? .session(id: block.id, title: nil) : nil
        if !path.isEmpty || !SessionPostText.metrics(block).isEmpty || !block.series.isEmpty
            || (block.speedtests?.shownCount ?? 0) > 0 || !block.annotations.isEmpty {
            FeedResultPanel(link: link, hasMap: !path.isEmpty, footer: testsLink(block), onTap: onTap) {
                if !path.isEmpty { route(path) }
                // Une ligne se touche seulement quand la carte peut montrer ses points.
                SessionPostSummary(block: block, shownSeries: path.isEmpty ? nil : shownSeries,
                                   onSelectSeries: { chosenSeries = $0 })
            }
        } else {
            // Le serveur peut livrer uniquement le type du trajet.
            FeedResultPanel(link: link, footer: testsLink(block), onTap: onTap) {
                Label("Détails de la publication", systemImage: "doc.text")
                    .font(SQType.callout(.semibold))
            }
        }
    }

    private func testsLink(_ block: SocialSessionPostBlock) -> AnyView? {
        guard let total = block.speedtests?.total, total > 0 else { return nil }
        return AnyView(DriveTestSpeedtestsLink(total: total) {
            DriveTestSpeedtestList.requestedPostId = item.id
            onTap()
        })
    }

    @ViewBuilder private var legacyContent: some View {
        let path = trace ?? []
        if !path.isEmpty {
            FeedKindLine(symbol: "point.topleft.down.curvedto.point.bottomright.up",
                         title: String(localized: "Session de couverture"), points: item.earnedPoints)
        } else if immersive {
            FeedKindLine(symbol: hasSessionAggregate ? "point.topleft.down.curvedto.point.bottomright.up" : "antenna.radiowaves.left.and.right",
                         title: hasSessionAggregate ? String(localized: "Session de couverture")
                                                    : String(localized: "Mesure de couverture"),
                         points: item.earnedPoints)
        } else {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.sm))
                : AnyLayout(HStackLayout(spacing: SQSpace.md))
            layout {
                coverageHeading
                if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                if !subtitleNamesTech && !hasSessionAggregate { techTag }
            }
        }

        let link: FeedActivity.Link? = path.isEmpty ? nil : item.metadataString("sessionId").map {
            .session(id: $0, title: nil)
        }
        FeedResultPanel(link: link, hasMap: !path.isEmpty, onTap: onTap) {
            if !path.isEmpty { route(path) }
            if immersive && !hasSessionAggregate {
                singleMeasure
            } else {
                FeedResultMetrics(metrics: metrics)
                if hasSessionAggregate {
                    FeedNetworkLine(operator: signal?.operator, technologies: sessionTechnologies, detail: measuresDetail)
                }
            }
            if let footer, !immersive || signal?.minSignalDbm != nil && signal?.maxSignalDbm != nil {
                Text(verbatim: footer)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if let text = item.cardText { FeedResultCaption(text: text, onTap: onTap) }
    }

    /// Un relevé n’est pas un trajet. La couleur du pictogramme vient de la
    /// mesure et de sa propre technologie, jamais de la liste des réseaux détectés.
    private var singleMeasure: some View {
        let dbm = (signal?.averageSignalDbm ?? signal?.rsrp).flatMap {
            $0.isFinite && Int(exactly: $0.rounded()) != nil && $0 != 0 ? $0 : nil
        }
        let quality = SQQualityScale.Signal(dbm: dbm, technology: signal?.technology)
        let layout = dynamicTypeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.md))
            : AnyLayout(HStackLayout(spacing: SQSpace.lg))
        return layout {
            Image(systemName: quality.glyph, variableValue: quality.glyph == "cellularbars" ? quality.barsFraction : nil)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(quality == .unknown ? SQColor.ink2 : quality.color)
                .frame(width: 56, height: 56)
                .background(quality.color.opacity(0.13), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                let name = signal?.operator.map { SQBrand.operatorDisplayLabel(SQBrand.operatorName($0) ?? $0) }
                let context = [name, tagTech == "—" ? nil : vocabulary.label(tagTech)].compactMap { $0 }
                if !context.isEmpty {
                    Text(verbatim: context.joined(separator: " · "))
                        .font(SQType.subhead(.semibold))
                        .foregroundStyle(SQColor.ink2)
                }
                Text(verbatim: SignalFormatters.dbm(dbm))
                    .font(SQType.metricMedium)
                    .monospacedDigit()
                    .foregroundStyle(SQColor.label)
                if quality != .unknown || dbm == nil {
                    Text(verbatim: quality.label)
                        .font(SQType.callout(.semibold))
                        .foregroundStyle(SQColor.labelSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var metrics: [FeedMetricGrid.Metric] {
        guard hasSessionAggregate else {
            return [
                .init(label: "Tech", value: signal?.technology ?? "—", highlight: true),
                .init(label: "Signal", value: SignalFormatters.dbm(signal?.averageSignalDbm ?? signal?.rsrp))
            ]
        }
        // Trois états de la distance, communs aux trois apps : mesurée → mise en avant ; à 0 m ou
        // sans tracé → un tiret, sans mise en avant ; non servie → pas de tuile (« mesuré à zéro »
        // et « pas de mesure » ne se confondent pas).
        let distance = Self.distanceMetric(meters: signal?.distanceMeters, hasTrace: !(trace ?? []).isEmpty)
        var metrics = Array([distance].compactMap { $0 }) + [
            .init(label: "Durée", value: SignalFormatters.duration(signal?.durationSeconds))
        ]
        // Le signal moyen, à côté du tracé coloré qui lui sert de repère (refonte du 04/11).
        // Le nombre de mesures passe sur la ligne réseau (« · 3 mesures »).
        if let average = signal?.averageSignalDbm {
            metrics.append(.init(label: "Moyenne du signal", value: SignalFormatters.dbm(average)))
        }
        return metrics
    }

    static func distanceMetric(meters: Double?, hasTrace: Bool) -> FeedMetricGrid.Metric? {
        guard let meters else { return nil }
        return hasTrace && meters > 0
            ? .init(label: "Distance", value: SignalFormatters.meters(meters), highlight: true)
            : .init(label: "Distance", value: "—")
    }

    /// Générations rencontrées pendant la session, de la plus récente à la plus ancienne.
    private var sessionTechnologies: [String] {
        let techs = signal?.detectedTechs ?? []
        return techs.isEmpty ? [signal?.technology].compactMap { $0 } : techs
    }

    /// « 3 mesures » : des points de mesure, pas des points de jeu (F-18).
    private var measuresDetail: String? {
        guard let count = signal?.pointsCount, count > 0 else { return nil }
        return String(localized: "\(count) mesures")
    }

    private var tagTech: String { signal?.technology ?? bestDetectedTech ?? "—" }

    /// Carte sans tracé : le sous-titre (« Bouygues Telecom · 4G ») nomme déjà la technologie,
    /// la pastille ferait doublon. Sur le tracé, elle reste : il n'y a pas de sous-titre.
    /// Règle commune : la technologie de la pastille figure parmi celles du sous-titre, comparée
    /// technologie par technologie (« 4G · 5G NSA » nomme 4G). Absente du sous-titre, elle reste :
    /// mieux vaut voir l'incohérence.
    private var subtitleNamesTech: Bool { Self.subtitle(shownSubtitle, names: tagTech) }

    static func subtitle(_ subtitle: String?, names tech: String) -> Bool {
        guard let subtitle else { return false }
        let parts = subtitle.components(separatedBy: CharacterSet(charactersIn: "·/"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return parts.contains(tech)
    }

    /// Déjà dite par le sous-titre (« 4G / 5G NSA »), la technologie de la
    /// pastille n'est pas relue par VoiceOver (lot F, F-49).
    private var techTag: some View {
        SQEditorialTag(text: tagTech, color: accent)
            .accessibilityHidden(subtitleNamesTech)
    }

    private var coverageHeading: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(hasSessionAggregate ? "Session de couverture" : "Mesure de couverture")
                .font(SQType.heading)
                .foregroundStyle(SQColor.label)
            if let shownSubtitle {
                Text(shownSubtitle)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Session avec tracé : pas de sous-titre (contrat social-session-preview), la carte
    /// et sa pastille disent déjà l'essentiel. Avant que le serveur serve l'opérateur,
    /// ce sous-titre ne valait que le repli « Parcours radio ».
    private var shownSubtitle: String? {
        // Session : opérateur et générations sont sur la ligne réseau, sous les tuiles.
        hasSessionAggregate ? nil : subtitle
    }

    /// Mesures et distance sont déjà dans les tuiles : le sous-titre dit les
    /// technologies rencontrées (F-18).
    private var subtitle: String {
        var parts: [String] = []
        if !hasSessionAggregate {
            if let op = signal?.operator { parts.append(op) }
            if let tech = signal?.technology { parts.append(tech) }
        }
        if hasSessionAggregate, let op = signal?.operator {
            parts.append(SQBrand.operatorName(op) ?? op)
        }
        let techs = signal?.detectedTechs.prefix(3).joined(separator: " / ") ?? ""
        if !techs.isEmpty && hasSessionAggregate { parts.append(techs) }
        return parts.joined(separator: " · ").nonEmpty ?? String(localized: "Parcours radio")
    }

    private var footer: String? {
        // Session : le signal reste dans le détail, la carte s'en tient à trois chiffres.
        guard !hasSessionAggregate else { return nil }
        var parts: [String] = []
        if let min = signal?.minSignalDbm, let low = Int(exactly: min.rounded()), let max = signal?.maxSignalDbm {
            // « de -118 à -81 dBm » : le plus faible puis le plus fort (F-18).
            parts.append(String(localized: "Signal de \(low) à \(SignalFormatters.dbm(max))"))
        } else if let avg = signal?.averageSignalDbm {
            parts.append(String(localized: "Signal \(SignalFormatters.dbm(avg))"))
        }
        // Le modèle d'appareil n'apprend rien aux autres : il reste dans le
        // détail de ses propres publications (lot F, F-05).
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Post de fin de trajet

/// Textes du post de fin de trajet (DT-POST-1 r2 §3) : les nombres sont servis, l'app formate.
enum SessionPostText {
    static func title(_ source: SocialSessionPostBlock.Source) -> String {
        switch source {
        case .driveTest: return String(localized: "Drive Test terminé")
        case .coverage: return String(localized: "Session de couverture terminée")
        }
    }

    /// Distance (km à une décimale), durée (minutes entières, comme la page Trajet), relevés. Un trajet
    /// iPhone n'a aucun relevé radio : pas de « Relevés 0 », comme sur le site (choix d'Alexandre du 26/12).
    static func metrics(_ block: SocialSessionPostBlock) -> [FeedMetricGrid.Metric] {
        var metrics: [FeedMetricGrid.Metric] = []
        if let meters = block.distanceMeters {
            metrics.append(.init(label: String(localized: "Distance"),
                                 value: meters > 0 ? distance(meters: meters) : "—", highlight: meters > 0))
        }
        if let seconds = block.durationSeconds {
            metrics.append(.init(label: String(localized: "Durée"), value: SignalFormatters.duration(Double(seconds))))
        }
        if let points = block.logicalPoints, points > 0 {
            metrics.append(.init(label: String(localized: "Relevés"), value: points.formatted()))
        }
        return metrics
    }

    /// Km à une décimale, la moitié vers le haut comme le serveur (12 250 m → « 12,3 km »),
    /// la règle de `SQUnits.distance`. Seule différence gardée : de 950 à 999 m, le post
    /// écrit « 1,0 km » (l'arrondi aux 100 m d'avant y menait), là où `SQUnits` écrit
    /// encore des mètres sous 1 000.
    static func distance(meters: Int) -> String {
        let shown = SQUnits.current == .metric && (950..<1000).contains(meters) ? 1000 : meters
        return SQUnits.distance(meters: Double(shown))
    }

    /// « Bon · 1 trou », ou « Peu fiable · Trop peu de mesures » (contrat §3.2).
    static func headline(_ series: SocialSessionPostBlock.Series) -> String? {
        if series.isUnreliable { return String(localized: "Peu fiable · Trop peu de mesures") }
        let parts = [SessionAnalysisText.levelLabel(series.level), series.holes.map(SessionAnalysisText.holesLabel)]
            .compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// « 5G 34 % · couvert 98 % · bon signal 71 % » ; une part absente est omise.
    static func shares(_ series: SocialSessionPostBlock.Series) -> String? {
        let parts = [
            series.pct5g.map { String(localized: "5G \(percent($0))") },
            series.coveragePct.map { String(localized: "couvert \(percent($0))") },
            series.goodSignalPct.map { String(localized: "bon signal \(percent($0))") },
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// « 2 speedtests · médiane ↓ 855 Mb/s · ↑ 92 Mb/s » ; rien sans speedtest.
    static func speedtests(_ speedtests: SocialSessionPostBlock.Speedtests?) -> String? {
        guard let speedtests, speedtests.shownCount > 0 else { return nil }
        var parts = [String(localized: "\(speedtests.shownCount) speedtests")]
        let rates = [
            speedtests.downloadMedianMbps.map { "↓ \(SignalFormatters.speed($0))" },
            speedtests.uploadMedianMbps.map { "↑ \(SignalFormatters.speed($0))" },
        ].compactMap { $0 }
        if !rates.isEmpty { parts.append(String(localized: "médiane \(rates.joined(separator: " · "))")) }
        return parts.joined(separator: " · ")
    }

    /// « Repères : tunnel ×2 · pont ×1 », le type tel que le membre l'a choisi.
    static func annotations(_ annotations: [SocialSessionPostBlock.Annotation]) -> String? {
        guard !annotations.isEmpty else { return nil }
        let list = annotations.map { "\(annotationLabel($0.type)) ×\($0.count)" }.joined(separator: " · ")
        return String(localized: "Repères : \(list)")
    }

    /// Un repère est le libellé que l'auteur a choisi, affiché tel quel, sauf les trois codes
    /// des repères automatiques d'Android (comparaison stricte, casse comprise ; Android 12/11).
    static func annotationLabel(_ type: String) -> String {
        switch type {
        case "AUTO_RSRP_DROP": return String(localized: "Chute RSRP")
        case "AUTO_HANDOVER_STORM": return String(localized: "Tempête de handovers")
        case "AUTO_NO_SERVICE": return String(localized: "Perte de service")
        default: return type
        }
    }

    private static func percent(_ value: Int) -> String {
        (Double(value) / 100).formatted(.percent.precision(.fractionLength(0)))
    }
}

/// Une ligne par série opérateur × SIM, dans l'ordre servi (celui de la page Trajet).
private struct SessionPostSeriesList: View {
    @Environment(\.feedImmersive) private var immersive
    @Environment(\.dynamicTypeSize) private var typeSize
    let series: [SocialSessionPostBlock.Series]
    /// Série montrée par la carte ; avec `onSelect`, chaque ligne se touche (choix du 21/12).
    var shownSeries: String? = nil
    var onSelect: ((String) -> Void)? = nil

    private var selectable: Bool { shownSeries != nil && onSelect != nil }

    var body: some View {
        // Touchables, les lignes portent leur propre marge (4 + 8 = les 12 pt d'avant) :
        // le texte ne bouge pas, seule la ligne montrée prend un fond.
        VStack(alignment: .leading, spacing: selectable ? SQSpace.xs : SQSpace.sm) {
            ForEach(Array(series.enumerated()), id: \.element.id) { position, line in
                if position > 0, !selectable { Divider() }
                if selectable, let key = SessionSeriesSelection.key(seriesKey: line.seriesKey, operatorKey: line.operatorKey),
                   let onSelect {
                    selectableRow(line, key: key, position: position, onSelect: onSelect)
                } else {
                    row(line).padding(selectable ? SQSpace.sm : 0)
                }
            }
        }
        .padding(immersive ? 0 : (selectable ? SQSpace.xs : SQSpace.md))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(immersive ? Color.clear : SQColor.fill, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }

    private func selectableRow(_ line: SocialSessionPostBlock.Series, key: String, position: Int,
                               onSelect: @escaping (String) -> Void) -> some View {
        let isShown = key == shownSeries
        let shape = RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
        return Button {
            guard !isShown else { return }
            Haptics.selection()
            onSelect(key)
        } label: {
            row(line)
                .padding(SQSpace.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isShown ? (immersive ? SQColor.fill : SQColor.surface) : Color.clear, in: shape)
                .contentShape(shape)
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityAddTraits(isShown ? .isSelected : [])
        .accessibilityHint(isShown ? Text("Ses points sont sur la carte") : Text("Afficher ses points sur la carte"))
        .accessibilityIdentifier("feed.session.series.\(position)")
    }

    private func row(_ line: SocialSessionPostBlock.Series) -> some View {
        HStack(alignment: .top, spacing: SQSpace.sm) {
            Circle()
                .fill(SQBrand.operatorColor(line.operatorKey))
                .frame(width: 10, height: 10)
                .padding(.top, 5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                let layout = typeSize >= .xxLarge
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: SQSpace.sm))
                layout {
                    Text(verbatim: line.operatorLabel)
                        .font(SQType.body(.semibold))
                    if typeSize < .xxLarge { Spacer(minLength: 0) }
                    if let score = line.score {
                        Text(verbatim: "\(score)/100")
                            .font(SQFont.body(15, .bold))
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(SQColor.label)
                if immersive, !line.isUnreliable, let score = line.score, (0...100).contains(score) {
                    GeometryReader { proxy in
                        Capsule().fill(SQColor.fill)
                            .overlay(alignment: .leading) {
                                Capsule().fill(SQBrand.operatorColor(line.operatorKey))
                                    .frame(width: proxy.size.width * CGFloat(score) / 100)
                            }
                    }
                    .frame(height: 5)
                    .padding(.vertical, SQSpace.xs)
                    .sqAnimation(SQMotion.standard, value: score)
                    .accessibilityHidden(true)
                }
                // TRAJET-SIM : la marque de la SIM sous la ligne, jamais dans son titre.
                ForEach(Array(SessionTripBrand.mentions(line.operatorDisplay).enumerated()), id: \.offset) { _, mention in
                    Text(verbatim: SessionTripBrand.text(mention))
                        .font(SQType.caption)
                        .monospacedDigit()
                        .foregroundStyle(SQColor.labelSecondary)
                }
                if let headline = SessionPostText.headline(line) {
                    Text(verbatim: headline)
                        .font(SQType.callout)
                        .foregroundStyle(line.isUnreliable ? OutageTint.degradedInk : SQColor.label)
                }
                if let shares = SessionPostText.shares(line) {
                    Text(verbatim: shares)
                        .font(SQType.caption)
                        .monospacedDigit()
                        .foregroundStyle(SQColor.labelSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Miniature du parcours

/// Parcours d'une session au format 16:9 : le tracé d'abord, le fond de plan ensuite
/// (contrat social-session-preview, « Rendu dans les apps »).
///
/// Le tracé est vectoriel et s'affiche tout de suite sur un fond neutre : projeter 64 points
/// ne coûte rien, et le parcours reste lisible même si le plan n'arrive jamais (réseau lent,
/// défilement rapide, appareil modeste). Le plan (`MKMapSnapshotter`, jamais de carte
/// vivante dans le fil) se pose dessous en fondu, rendu à l'apparition, un seul à la fois,
/// abandonné si la carte sort de l'écran avant la fin.
///
/// ⚠️ Volontairement SANS marqueur de départ ni d'arrivée : aucun point du tracé n'est
/// retiré (règle produit), mais un point « départ » désignerait le domicile du doigt.
/// Ne pas « compléter » la miniature avec des épingles.
private struct CoverageRouteThumbnail: View {
    let postId: String
    let coordinates: [CLLocationCoordinate2D]
    /// Cadre du plan quand le tracé n'est qu'une partie des points (une série d'un trajet
    /// à plusieurs SIM) ; nil ou vide : celui du tracé.
    var frameCoordinates: [CLLocationCoordinate2D]? = nil
    let lineColor: Color
    /// État de chaque point (contrat session-signal-trace) ; nil : une seule couleur.
    var states: [SQQualityScale.Signal]? = nil
    var spokenSummary: String? = nil

    // 2:1 plutôt que 16:9 : la carte du fil reste compacte (Alexandre, 12/11).
    private static let aspect: CGFloat = RouteSnapshotCache.routeAspect

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var background: UIImage?

    var body: some View {
        let framed = frameCoordinates.flatMap { $0.isEmpty ? nil : $0 } ?? coordinates
        let rect = RouteSnapshotCache.frame(for: framed, aspect: Self.aspect)
        // Hauteur réservée d'avance : rien ne saute pendant le défilement.
        Color.clear
            .aspectRatio(Self.aspect, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .background(SQColor.surfaceMuted)
            .overlay {
                if let background {
                    Image(uiImage: background).resizable().transition(.opacity)
                }
            }
            .overlay {
                let points = RouteSnapshotCache.project(coordinates, in: rect)
                if let states, states.count == points.count {
                    // Chaque segment prend l'état de son point d'arrivée ; « sans réseau
                    // constaté » en pointillé ardoise, jamais une teinte de l'échelle.
                    ZStack {
                        ForEach(1..<points.count, id: \.self) { index in
                            let state = states[index]
                            RouteShape(points: [points[index - 1], points[index]])
                                .stroke(state.color, style: state.isHatched
                                    ? StrokeStyle(lineWidth: 4, lineCap: .round, dash: [4, 6])
                                    : StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                        }
                    }
                } else {
                    RouteShape(points: points)
                        .stroke(lineColor, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }
            }
            .overlay {
                GeometryReader { proxy in
                    Color.clear.task(id: key(proxy.size)) {
                        let key = key(proxy.size)
                        background = RouteSnapshotCache.shared.cached(key)
                        guard background == nil, proxy.size.width > 1 else { return }
                        RouteSnapshotCache.shared.noteRouteLayout(size: proxy.size, scale: displayScale, dark: colorScheme == .dark)
                        let image = await RouteSnapshotCache.shared.background(
                            of: rect, size: proxy.size, scale: displayScale, dark: colorScheme == .dark, key: key
                        )
                        withAnimation(reduceMotion ? nil : SQMotion.standard) { background = image }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
            .accessibilityElement()
            .accessibilityLabel(Text("Carte du parcours"))
            .accessibilityValue(Text(verbatim: spokenSummary ?? ""))
            .accessibilityAddTraits(.isImage)
            .accessibilityIdentifier("feed.coverage.route")
    }

    private func key(_ size: CGSize) -> String {
        RouteSnapshotCache.routeKey(postId: postId, dark: colorScheme == .dark, width: size.width)
    }
}

/// `MKMapSnapshotter` n'est pas `Sendable` ; `start` et `cancel` sont sûrs depuis tout fil.
private final class SnapshotterBox: @unchecked Sendable {
    let value: MKMapSnapshotter
    init(_ value: MKMapSnapshotter) { self.value = value }
}

/// Termine une seule fois l'attente d'un plan, depuis n'importe quel fil.
final class SnapshotOutcome: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<(CheckedContinuation<UIImage?, Never>?, Bool)>(initialState: (nil, false))

    func attach(_ continuation: CheckedContinuation<UIImage?, Never>) {
        let finished = lock.withLock { state -> Bool in
            if state.1 { return true }
            state.0 = continuation
            return false
        }
        if finished { continuation.resume(returning: nil) }
    }

    func finish(_ image: UIImage?) {
        let continuation = lock.withLock { state -> CheckedContinuation<UIImage?, Never>? in
            if state.1 { return nil }
            state.1 = true
            defer { state.0 = nil }
            return state.0
        }
        continuation?.resume(returning: image)
    }
}

/// Polyligne en coordonnées normalisées (0…1) dans le cadre de la vue.
private struct RouteShape: Shape {
    let points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (index, point) in points.enumerated() {
            let p = CGPoint(x: rect.minX + point.x * rect.width, y: rect.minY + point.y * rect.height)
            if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        return path
    }
}

/// Fonds de plan des miniatures de parcours : deux rendus à la fois sur tout le fil, cache
/// mémoire borné en octets (une miniature pleine largeur en @3x pèse environ 3 Mo), et copie
/// JPEG sur disque dans le dossier du compte, effacé à la déconnexion (E6, audit du 21/11 :
/// les fonds arrivaient un par un et tout se redessinait après un relancement).
@MainActor
final class RouteSnapshotCache {
    static let shared = RouteSnapshotCache()

    private let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        // 1 % de la mémoire physique, au plus 40 Mo.
        cache.totalCostLimit = Int(min(40_000_000, ProcessInfo.processInfo.physicalMemory / 100))
        return cache
    }()
    /// Deux instantanés à la fois ; les suivants attendent leur tour, dans l'ordre d'arrivée.
    static let maxConcurrentRenders = 2
    private var rendering = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// IOS-053 (E6 de l'audit du 21/11) : les fonds des cartes de trajet suivantes se préparent
    /// pendant la lecture de la carte courante. Un seul à la fois, et seulement quand aucune carte
    /// visible ne se dessine : une carte qui apparaît garde toujours une place libre.
    static let routeAspect: CGFloat = 2
    static let prefetchQueueLimit = 6
    private var routeLayout: (size: CGSize, scale: CGFloat, dark: Bool)?
    private var prefetchQueue: [(key: String, rect: MKMapRect, size: CGSize, scale: CGFloat, dark: Bool)] = []
    private var prefetchWorker: Task<Void, Never>?
    private var prefetchWaiter: CheckedContinuation<Void, Never>?
    private let pathMonitor = NWPathMonitor()
    private var isConstrained = false

    private init() {
        pathMonitor.pathUpdateHandler = { path in
            let constrained = path.isConstrained
            Task { @MainActor in RouteSnapshotCache.shared.isConstrained = constrained }
        }
        pathMonitor.start(queue: .global(qos: .utility))
    }

    /// Appareil modeste, mode économie d'énergie ou données réduites : pas de fond du tout,
    /// le tracé sur fond neutre suffit.
    private var skipsBackground: Bool {
        isConstrained || ProcessInfo.processInfo.isLowPowerModeEnabled
            || ProcessInfo.processInfo.physicalMemory < 3_000_000_000
    }

    func cached(_ key: String) -> UIImage? { images.object(forKey: key as NSString) }

    /// Clé d'un fond de trajet : la même pour la miniature et pour le fond préparé d'avance.
    nonisolated static func routeKey(postId: String, dark: Bool, width: CGFloat) -> String {
        "\(postId)|\(dark ? "dark" : "light")|\(Int(width.rounded()))"
    }

    /// Taille, échelle et thème de la dernière miniature de trajet mesurée : les cartes du fil
    /// ont toutes la même largeur, les fonds préparés d'avance prennent donc leur clé.
    func noteRouteLayout(size: CGSize, scale: CGFloat, dark: Bool) {
        guard size.width > 1, size.height > 1 else { return }
        routeLayout = (size, scale, dark)
    }

    /// Fond d'une carte de trajet à venir, préparé pendant la lecture de la carte courante. Rien
    /// tant qu'aucune miniature n'a été mesurée ; file bornée aux demandes les plus récentes.
    func prefetchRoute(postId: String, coordinates: [CLLocationCoordinate2D]) {
        guard !coordinates.isEmpty, !skipsBackground, let layout = routeLayout else { return }
        let key = Self.routeKey(postId: postId, dark: layout.dark, width: layout.size.width)
        guard cached(key) == nil, !prefetchQueue.contains(where: { $0.key == key }) else { return }
        let rect = Self.frame(for: coordinates, aspect: Self.routeAspect)
        prefetchQueue.append((key, rect, layout.size, layout.scale, layout.dark))
        if prefetchQueue.count > Self.prefetchQueueLimit { prefetchQueue.removeFirst() }
        guard prefetchWorker == nil else { return }
        prefetchWorker = Task(priority: .utility) { await self.drainPrefetch() }
    }

    private func drainPrefetch() async {
        while !prefetchQueue.isEmpty {
            let next = prefetchQueue.removeFirst()
            guard cached(next.key) == nil else { continue }
            _ = await load(of: next.rect, size: next.size, scale: next.scale, dark: next.dark, key: next.key, prefetch: true)
        }
        prefetchWorker = nil
    }

    func background(of rect: MKMapRect, size: CGSize, scale: CGFloat, dark: Bool, key: String) async -> UIImage? {
        await load(of: rect, size: size, scale: scale, dark: dark, key: key, prefetch: false)
    }

    private func load(of rect: MKMapRect, size: CGSize, scale: CGFloat, dark: Bool, key: String, prefetch: Bool) async -> UIImage? {
        guard !skipsBackground else { return nil }
        let options = MKMapSnapshotter.Options()
        options.mapRect = rect
        options.size = size
        options.scale = scale
        options.mapType = .mutedStandard
        options.pointOfInterestFilter = .excludingAll
        options.traitCollection = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        // Copie disque du compte d'abord : lue et décodée hors du fil principal, sans attendre un tour.
        let account = LocalAccountScope.sessionSnapshot()
        let diskURL = Self.diskURL(key: key, scale: scale)
        if let account, let diskURL, let stored = await Self.storedImage(at: diskURL, scale: scale, account: account) {
            guard !Task.isCancelled else { return nil }
            remember(stored, key: key)
            return stored
        }
        let image = await inTurn(key: key, prefetch: prefetch) {
            let snapshotter = SnapshotterBox(MKMapSnapshotter(options: options))
            return await Self.render(timeout: 15,
                                     start: { done in snapshotter.value.start(with: .main) { snapshot, _ in done(snapshot?.image) } },
                                     cancel: { snapshotter.value.cancel() })
        }
        if let image, let account, let diskURL { Self.store(image, at: diskURL, account: account) }
        return image
    }

    /// Deux rendus à la fois sur tout le fil ; le tour est rendu quoi qu'il arrive au rendu.
    func inTurn(key: String, prefetch: Bool = false, _ work: () async -> UIImage?) async -> UIImage? {
        await takeTurn(prefetch: prefetch)
        defer { endTurn() }
        // Carte sortie de l'écran pendant l'attente : rien à rendre.
        guard !Task.isCancelled else { return nil }
        if let image = cached(key) { return image }
        guard let image = await work(), !Task.isCancelled else { return nil }
        remember(image, key: key)
        return image
    }

    private func remember(_ image: UIImage, key: String) {
        images.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.scale * image.size.height * image.scale * 4))
    }

    /// Adresse fictive d'un fond (post, thème, largeur, échelle), qui le range dans le cache
    /// disque privé du compte : effacé avec lui, borné avec ses photos.
    nonisolated static func diskURL(key: String, scale: CGFloat) -> URL? {
        var components = URLComponents()
        components.scheme = "sq-route-snapshot"
        components.host = "feed"
        components.path = "/" + key + "@\(Int(scale.rounded()))x"
        return components.url
    }

    nonisolated static func storedImage(at url: URL, scale: CGFloat, account: LocalAccountSession) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard account.isCurrent,
                  let data = PrivateImageDiskCache.data(for: url, ownerNamespace: account.ownerNamespace) else { return nil }
            return UIImage(data: data, scale: scale)?.preparingForDisplay()
        }.value
    }

    nonisolated static func store(_ image: UIImage, at url: URL, account: LocalAccountSession) {
        Task.detached(priority: .utility) {
            guard account.isCurrent, let data = image.jpegData(compressionQuality: 0.8) else { return }
            PrivateImageDiskCache.store(data, for: url, ownerNamespace: account.ownerNamespace)
        }
    }

    /// Reprise unique, quel que soit l'événement qui arrive le premier : plan rendu, délai
    /// dépassé (réseau muet : la file ne doit pas rester bloquée) ou carte sortie de l'écran.
    /// MapKit ne promet pas de rappeler après une annulation : on n'attend jamais son rappel.
    static func render(timeout: TimeInterval,
                       start: @MainActor (@escaping @Sendable (UIImage?) -> Void) -> Void,
                       cancel: @escaping @Sendable () -> Void) async -> UIImage? {
        let outcome = SnapshotOutcome()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                outcome.attach(continuation)
                MainActor.assumeIsolated { start { outcome.finish($0) } }
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                    cancel()
                    outcome.finish(nil)
                }
            }
        } onCancel: {
            cancel()
            outcome.finish(nil)
        }
    }

    private func takeTurn(prefetch: Bool) async {
        if prefetch {
            // Fond préparé d'avance : seulement quand rien d'autre ne se dessine.
            guard rendering > 0 || !waiting.isEmpty || prefetchWaiter != nil else { rendering += 1; return }
            await withCheckedContinuation { prefetchWaiter = $0 }
            return
        }
        guard rendering >= Self.maxConcurrentRenders else { rendering += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Le tour passe au premier en attente ; sinon une place se libère, et le fond préparé
    /// d'avance ne la prend que si plus rien ne se dessine.
    private func endTurn() {
        if !waiting.isEmpty { waiting.removeFirst().resume(); return }
        rendering -= 1
        if rendering == 0, let next = prefetchWaiter {
            prefetchWaiter = nil
            rendering = 1
            next.resume()
        }
    }

    /// Emprise du tracé avec une marge, au moins 250 m de demi-côté autour du centre (sinon une
    /// session courte tiendrait sur un pixel), au format de la miniature, sans jamais recadrer.
    nonisolated static func frame(for coordinates: [CLLocationCoordinate2D], aspect: CGFloat) -> MKMapRect {
        let bounds = MKPolyline(coordinates: coordinates, count: coordinates.count).boundingMapRect
        let minSide = MKMapPointsPerMeterAtLatitude(MKMapPoint(x: bounds.midX, y: bounds.midY).coordinate.latitude) * 500
        let width = max(bounds.width * 1.25, minSide)
        let height = max(bounds.height * 1.25, minSide)
        let fittedWidth = max(width, height * Double(aspect))
        let fittedHeight = max(height, width / Double(max(aspect, 0.01)))
        return MKMapRect(x: bounds.midX - fittedWidth / 2, y: bounds.midY - fittedHeight / 2,
                         width: fittedWidth, height: fittedHeight)
    }

    /// Projection plane (Mercator) des points dans l'emprise : la même que le plan rendu.
    nonisolated static func project(_ coordinates: [CLLocationCoordinate2D], in rect: MKMapRect) -> [CGPoint] {
        coordinates.map { coordinate in
            let point = MKMapPoint(coordinate)
            return CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
        }
    }
}

/// Tuiles, une ligne par SIM, speedtests et repères d'un post de trajet : le même
/// résumé dans le fil et dans le détail du post (DT-POST-1, 12/11).
/// Trajet à plusieurs SIM (choix d'Alexandre du 21/12) : la carte montre une série à la fois,
/// la première dans l'ordre servi par défaut, jamais toutes mélangées. On en change en
/// touchant sa ligne (publication) ou son nom (bandeau de l'onglet Carte).
enum SessionSeriesSelection {
    /// Série d'un point ou d'une ligne, découpée comme l'analyse du trajet (contrat
    /// social-session-preview, #2095) : sa clé, à défaut son réseau ; nil sans l'un ni l'autre.
    static func key(seriesKey: String?, operatorKey: String?) -> String? {
        if let seriesKey, !seriesKey.isEmpty { return seriesKey }
        if let operatorKey, !operatorKey.isEmpty { return "operator:" + operatorKey }
        return nil
    }

    /// Séries qu'on peut choisir, dans l'ordre servi : celles qui ont au moins deux points, de
    /// quoi tracer (une série d'un seul point ferait disparaître la carte, et avec elle le
    /// moyen d'en changer). Moins de deux séries : aucun choix, tous les points comme avant.
    static func choices(seriesKeys: [String?], pointKeys: [String?]) -> [String] {
        var counts: [String: Int] = [:]
        for key in pointKeys.compactMap({ $0 }) { counts[key, default: 0] += 1 }
        let present = Set(counts.filter { $0.value >= 2 }.keys)
        var seen = Set<String>()
        let keys = seriesKeys.compactMap { $0 }.filter { present.contains($0) && seen.insert($0).inserted }
        return keys.count >= 2 ? keys : []
    }

    /// Séries d'une publication de trajet, d'après les points de son aperçu.
    static func choices(block: SocialSessionPostBlock?, points: [SocialMapPoint]) -> [String] {
        guard let block else { return [] }
        return choices(seriesKeys: block.series.map { key(seriesKey: $0.seriesKey, operatorKey: $0.operatorKey) },
                       pointKeys: points.map { key(seriesKey: $0.seriesKey, operatorKey: $0.operatorKey) })
    }

    /// Le choix du membre s'il désigne encore une série, sinon la première ; nil sans choix.
    static func shown(_ chosen: String?, among choices: [String]) -> String? {
        guard let first = choices.first else { return nil }
        if let chosen, choices.contains(chosen) { return chosen }
        return first
    }

    /// Série suivante, pour une bascule qui fait le tour des séries.
    static func next(after current: String?, among choices: [String]) -> String? {
        guard !choices.isEmpty else { return nil }
        guard let current, let index = choices.firstIndex(of: current) else { return choices.first }
        return choices[(index + 1) % choices.count]
    }

    /// Les points de la série montrée ; tous sans choix.
    static func points(_ points: [SocialMapPoint], series: String?) -> [SocialMapPoint] {
        guard let series else { return points }
        return points.filter { key(seriesKey: $0.seriesKey, operatorKey: $0.operatorKey) == series }
    }
}

struct SessionPostSummary: View {
    let block: SocialSessionPostBlock
    /// Série montrée par la carte (trajet à plusieurs SIM) ; nil : lignes non touchables.
    var shownSeries: String? = nil
    var onSelectSeries: ((String) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.md2) {
            FeedResultMetrics(metrics: SessionPostText.metrics(block))
            if !block.series.isEmpty {
                SessionPostSeriesList(series: block.series, shownSeries: shownSeries, onSelect: onSelectSeries)
            }
            let extras = [SessionPostText.speedtests(block.speedtests), SessionPostText.annotations(block.annotations)]
            if extras.contains(where: { $0 != nil }) {
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    if let line = extras[0] {
                        Label(line, systemImage: "speedometer")
                    }
                    if let line = extras[1] {
                        Label(line, systemImage: "flag")
                    }
                }
                .font(SQType.caption)
                .monospacedDigit()
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// « Voir les 15 tests », au bas de la carte d'un Drive Test : la publication s'ouvre sur sa liste.
private struct DriveTestSpeedtestsLink: View {
    let total: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: SQSpace.sm) {
                Text("Voir les \(total) tests")
                    .font(SQType.callout(.semibold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(SQColor.accentInk)
            .padding(.vertical, SQSpace.sm)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityIdentifier("feed.driveTest.tests")
    }
}

/// Tous les tests d'un Drive Test que ce lecteur peut voir, en pages numérotées de 20
/// (DT-TESTS-1, maquette validée par Alexandre le 27/12).
struct DriveTestSpeedtestList: View {
    let sessionId: String
    /// Une page vient de s'afficher ; vrai pour la première. La fiche se place alors en tête de liste.
    var onPageShown: (_ isFirst: Bool) -> Void = { _ in }

    /// Publication ouverte par « Voir les N tests » : sa fiche se place sur la liste, une fois.
    @MainActor static var requestedPostId: String?

    @EnvironmentObject private var services: AppServices
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var page: DriveTestSpeedtestPage?
    @State private var isLoading = false
    @State private var failure: Failure?
    @State private var opened: OpenedTest?

    private struct OpenedTest: Identifiable { let id: String }

    private struct Failure {
        let page: Int
        let message: String
        /// Trajet retiré ou devenu privé : réessayer n'y change rien.
        let isFinal: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            header
            if let page, !page.items.isEmpty { rows(page) }
            if let failure {
                notice(failure)
            } else if let page, page.items.isEmpty {
                Text("Aucun test à afficher pour ce trajet.")
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
            } else if page == nil {
                SQSpinner().frame(maxWidth: .infinity, minHeight: 88)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("signal.detail.tests")
        .task(id: sessionId) {
            await load(1)
            onPageShown(true)
        }
        .sqPresent(item: $opened) { test in
            AccountSpeedtestDetailSheet(testId: test.id, load: { [speedtest = services.speedtest] in
                try await speedtest.details(id: $0)
            })
        }
    }

    private var header: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: SQSpace.sm))
        return layout {
            Text("Les tests")
                .font(SQType.heading)
                .foregroundStyle(SQColor.label)
                .sqHeader()
                .frame(maxWidth: .infinity, alignment: .leading)
            if let page, let range = page.range {
                Text("\(range.lowerBound) à \(range.upperBound) sur \(page.total)")
                    .font(SQType.caption)
                    .monospacedDigit()
                    .foregroundStyle(SQColor.labelSecondary)
                    .accessibilityIdentifier("signal.detail.tests.range")
            }
        }
    }

    private func rows(_ page: DriveTestSpeedtestPage) -> some View {
        VStack(spacing: 0) {
            ForEach(page.items) { item in
                if item.id != page.items.first?.id { Divider().overlay(SQColor.separator) }
                if item.canOpen {
                    Button { opened = OpenedTest(id: item.id) } label: { DriveTestSpeedtestRow(item: item) }
                        .buttonStyle(SQPressButtonStyle())
                } else {
                    DriveTestSpeedtestRow(item: item)
                }
            }
            if page.pageCount > 1 {
                Divider().overlay(SQColor.separator)
                pager(page)
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        .opacity(isLoading ? 0.5 : 1)
        .disabled(isLoading)
    }

    /// Les numéros quand ils tiennent, sinon « Page 2 sur 3 » entre les deux flèches.
    private func pager(_ page: DriveTestSpeedtestPage) -> some View {
        HStack(spacing: SQSpace.xs) {
            step("chevron.left", label: "Page précédente", to: page.page - 1, of: page)
            if typeSize.isAccessibilitySize {
                position(page)
            } else {
                ViewThatFits(in: .horizontal) {
                    numbers(page)
                    position(page)
                }
            }
            step("chevron.right", label: "Page suivante", to: page.page + 1, of: page)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, SQSpace.sm)
    }

    private func numbers(_ page: DriveTestSpeedtestPage) -> some View {
        HStack(spacing: SQSpace.xs) {
            ForEach(Array(DriveTestSpeedtestPage.slots(page: page.page, pageCount: page.pageCount).enumerated()), id: \.offset) { _, slot in
                if let slot {
                    let isCurrent = slot == page.page
                    Button { show(slot) } label: {
                        Text(verbatim: slot.formatted())
                            .font(SQType.callout(.semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .foregroundStyle(isCurrent ? SQColor.onInk : SQColor.label)
                            .padding(.horizontal, SQSpace.xs)
                            .frame(minWidth: 44, minHeight: 44)
                            .background { if isCurrent { Capsule(style: .continuous).fill(SQColor.label) } }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .disabled(isCurrent)
                    .accessibilityLabel(Text("Page \(slot)"))
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
                } else {
                    Text(verbatim: "…")
                        .font(SQType.callout)
                        .foregroundStyle(SQColor.labelSecondary)
                        .frame(minWidth: 20, minHeight: 44)
                        .accessibilityHidden(true)
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func position(_ page: DriveTestSpeedtestPage) -> some View {
        Text("Page \(page.page) sur \(page.pageCount)")
            .font(SQType.callout(.semibold))
            .monospacedDigit()
            .foregroundStyle(SQColor.label)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44)
    }

    private func step(_ symbol: String, label: LocalizedStringKey, to target: Int, of page: DriveTestSpeedtestPage) -> some View {
        let isEnabled = (1...page.pageCount).contains(target)
        return Button { show(target) } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(SQColor.accentInk)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityLabel(label)
    }

    private func notice(_ failure: Failure) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            SQInlineError(message: failure.message)
            if !failure.isFinal {
                Button("Réessayer") { Task { await load(failure.page) } }
                    .font(SQType.callout(.semibold))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44)
                    .disabled(isLoading)
            }
        }
    }

    private func show(_ number: Int) {
        Task {
            await load(number)
            if failure == nil { onPageShown(false) }
        }
    }

    /// La page montrée reste à l'écran tant que la suivante n'est pas arrivée.
    private func load(_ number: Int) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            var next = try await services.sessions.sessionSpeedtestPage(id: sessionId, page: number)
            // Des tests ont disparu entre-temps : la dernière page qui existe encore.
            if next.items.isEmpty, next.pageCount > 0, next.pageCount < number {
                next = try await services.sessions.sessionSpeedtestPage(id: sessionId, page: next.pageCount)
            }
            page = next
            failure = nil
        } catch APIError.http(404, _, _, _, _) {
            page = nil
            failure = Failure(page: number, message: String(localized: "Ce trajet n’est plus disponible."), isFinal: true)
        } catch {
            guard !error.isCancellation else { return }
            failure = Failure(page: number, message: error.userFacingMessage, isFinal: false)
        }
    }
}

/// Un test du trajet : heure, palier de débit, réception, puis envoi et latence s'ils ont été mesurés.
private struct DriveTestSpeedtestRow: View {
    let item: DriveTestSpeedtestPage.Item
    @Environment(\.dynamicTypeSize) private var typeSize

    private static var widestTime: String {
        let late = Calendar.current.date(bySettingHour: 22, minute: 0, second: 0, of: Date()) ?? Date()
        return late.formatted(date: .omitted, time: .shortened)
    }

    private var rest: String {
        [item.uploadMbps.map { "↑ \(SignalFormatters.speed($0))" }, item.pingMs.map(SQUnits.milliseconds)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
            : AnyLayout(HStackLayout(spacing: SQSpace.md))
        HStack(spacing: SQSpace.sm) {
            layout {
                HStack(spacing: SQSpace.md) {
                    // Même largeur pour « 9:59 PM » et « 10:00 PM » : les débits restent alignés.
                    ZStack(alignment: .leading) {
                        Text(verbatim: Self.widestTime).hidden()
                        Text(item.measuredAt.formatted(date: .omitted, time: .shortened))
                    }
                    .font(SQType.caption)
                    .monospacedDigit()
                    .foregroundStyle(SQColor.labelSecondary)
                    Circle()
                        .fill(item.downloadMbps.map { SQQualityScale.Throughput(mbps: $0).color } ?? SQColor.labelTertiary)
                        .frame(width: 10, height: 10)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: SignalFormatters.speed(item.downloadMbps))
                        .font(SQType.callout(.semibold))
                        .foregroundStyle(SQColor.label)
                    if !rest.isEmpty {
                        Text(verbatim: rest)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.canOpen {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SQColor.labelTertiary)
                    .accessibilityHidden(true)
            } else {
                Text("Détail privé")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
        }
        .monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, SQSpace.sm)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
