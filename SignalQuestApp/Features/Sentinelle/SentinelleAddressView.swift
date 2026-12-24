import SwiftUI

/// La page d'UNE adresse : ce que vaut cette famille, et elle seule.
///
/// Superposer IPv4 et IPv6 sur une même courbe reviendrait à tracer deux réseaux
/// distincts sous un seul trait — une IPv6 morte disparaîtrait derrière une IPv4
/// en pleine forme. Tout ce qui est lu ici est donc filtré par famille, côté
/// serveur, et la réponse porte la famille réellement servie : c'est le seul
/// moyen honnête de savoir si l'écran montre bien CETTE adresse.
struct SentinelleAddressView: View {
    @ObservedObject var model: SentinelleViewModel
    let targetId: String
    let family: SentinelleFamily

    @State private var window: SentinelleWindow = .h24
    @State private var seriesLoad = SentinelleSeriesLoadState()
    @State private var points: [SentinelleSeriesPoint]?
    @State private var servedFamily: SentinelleFamily?
    /// Durée d'un point quand la fenêtre est agrégée (5 min, 1 h) : sert à compter les
    /// secondes de coupure que le serveur envoie.
    @State private var bucketSeconds: TimeInterval?
    @State private var seriesRetry = 0
    /// Instant sous le doigt : c'est LUI qui fait la navigation dans le temps,
    /// l'en-tête de la carte lisant alors cette mesure-là plutôt que la dernière.
    @State private var selected: SentinelleLatencySample?

    @State private var tab: SentinelleDetailTab = .diagnostic
    @State private var diagnostic: SentinelleDiagnostic?
    @State private var diagnosticFailed = false
    @State private var trends: SentinelleTrends?
    @State private var trendsFailed = false
    @State private var proof: SentinelleProof?
    @State private var proofFailed = false
    /// Ce qui a échoué : une route absente (404) ou une vraie erreur, qu'on
    /// peut réessayer. L'annulation, elle, n'est pas un échec (AF-RAD-07).
    @State private var sectionFailure: String?

    @State private var editing = false
    @Environment(\.dismiss) private var dismiss

    private var target: SentinelleTarget? { model.target(targetId) }
    private var address: SentinelleAddress? {
        target?.addresses.first { $0.family == family }
    }

    var body: some View {
        ScrollView {
            if let target, let address {
                VStack(spacing: SQSpace.md2) {
                    header(target, address)
                    verdictCard(target, address)
                    seriesStatus
                    latencyCard(address)
                    metricsCard(address)
                    tabPicker
                    section(target, address)
                }
                .padding(.horizontal, SQSpace.lg)
                // Rien ne sépare visuellement la barre de navigation du contenu :
                // une marge pleine y creusait un vide que l'utilisateur a
                // signalé. Même valeur qu'Android.
                .padding(.top, SQSpace.sm)
                .padding(.bottom, SQSpace.huge)
                .sqReadableWidth()
            }
        }
        .navigationTitle(family.label)
        .toolbar(.hidden, for: .navigationBar)
        // Barre masquée : le balayage retour est rétabli, comme sur les autres écrans Halo.
        .sqKeepsSwipeBack()
        .signalQuestBackground()
        .sqPresent(isPresented: $editing) {
            if let target, let address {
                SentinelleAddressSheet(
                    target: target,
                    family: family,
                    existing: address.address,
                    currentIp: { await model.currentIp() }
                ) { value in
                    let failure = await model.setAddress(targetId: targetId, family: family, address: value)
                    if failure == nil { resetSections() }
                    return failure
                }
            }
        }
        // La série se relit à chaque changement de fenêtre ET à chaque cycle de
        // rafraîchissement : sans ce second déclencheur, la courbe se figerait
        // pendant que le reste de l'écran continue de vivre.
        .task(id: seriesKey) { await loadSeries() }
        .task(id: tab) { await loadSection() }
    }

    private var seriesKey: String {
        "\(seriesContext)-\(model.lastRefresh?.timeIntervalSince1970 ?? 0)-\(seriesRetry)"
    }

    private var seriesContext: String {
        "\(targetId)-\(family.rawValue)-\(address?.address ?? "none")-\(window.rawValue)"
    }

    // MARK: En-tête

    private func header(_ target: SentinelleTarget, _ address: SentinelleAddress) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            HStack(spacing: SQSpace.sm) {
                SQIconButton("chevron.left", label: "Retour", identifier: "sentinelle.address.back") { dismiss() }
                Spacer(minLength: 0)
                // La modification vit en tête de page : c'est une action sur
                // l'objet de la page entière, pas sur l'une de ses cartes.
                if !address.fromHostname {
                    SQIconButton("pencil", label: "Modifier l’adresse", identifier: "sentinelle.address.edit") {
                        editing = true
                    }
                }
            }
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text(verbatim: family.label)
                    .font(SQFont.display(28, .bold, relativeTo: .largeTitle))
                    .foregroundStyle(SQColor.label)
                    .sqHeader()
                    .accessibilityIdentifier("sentinelle.address.title")
                Text(verbatim: target.label)
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var seriesStatus: some View {
        if seriesLoad.failed {
            let message: LocalizedStringKey = points == nil
                ? "Impossible de charger les mesures. Réessaie."
                : "Actualisation impossible. Dernières mesures conservées."
            GlassCard {
                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    Text(message)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.dangerInk)
                        .fixedSize(horizontal: false, vertical: true)
                    GradientButton("Réessayer", systemImage: "arrow.clockwise", style: .secondary) { seriesRetry += 1 }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("sentinelle.series.error")
        } else if seriesLoad.isLoading && points != nil {
            Text("Actualisation des mesures…")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Verdict

    private func verdictCard(_ target: SentinelleTarget, _ address: SentinelleAddress) -> some View {
        let state = verdictState
        return GlassCard {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                HStack(alignment: .top, spacing: SQSpace.sm2) {
                    SentinelleStatusDot(color: SentinelleWording.stateColor(state ?? .unknown), size: 12)
                        .padding(.top, 8)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(SentinelleWording.addressVerdict(target, address, state))
                            .font(SQType.title)
                            .sqHeader()
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(address.address)
                            .font(.system(.caption, design: .monospaced, weight: .medium))
                            .foregroundStyle(SQColor.labelSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    Spacer(minLength: 0)
                }
                if address.fromHostname, let hostname = target.hostname {
                    Text("Adresse obtenue en résolvant \(hostname) : elle suit le DNS, il n’y a rien à saisir ici.")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                familyMismatchNote(servedFamily)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Le verdict se lit TOUJOURS sur les dernières mesures de la série de 24 h déjà en
    /// mémoire pour la page, jamais sur la fenêtre du graphe : sur 7 ou 30 jours, les
    /// points sont des seaux moyennés où un seul ping perdu suffit à écrire « répond
    /// mal ». Tant que ces points ne sont pas arrivés, on ne conclut RIEN : une page qui
    /// charge annoncerait « aucune mesure ».
    private var verdictState: SentinelleAddressState? {
        // La liste n'a pas pu lire cette série : celle de la page, si elle porte aussi sur 24 h.
        guard let target, let recent = model.points[targetId] ?? (window == .h24 ? points : nil) else { return nil }
        return recent.inFamily(family).currentState(staleAfter: target.staleAfter, probeIsStale: target.hasStaleProbe())
    }

    /// Dit à quelle famille se rapporte vraiment ce qu'on affiche.
    ///
    /// Le serveur renvoie la famille qu'il a retenue ; tant qu'il ne sait pas
    /// répondre par famille, il retombe sur son défaut. Le taire laisserait
    /// croire que ces mesures sont celles de l'adresse ouverte.
    @ViewBuilder
    private func familyMismatchNote(_ actual: SentinelleFamily?) -> some View {
        if let actual, actual != family {
            Text("Mesures relevées en \(actual.label) : ce serveur ne sait pas encore isoler l’\(family.label).")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Latence

    private func latencyCard(_ address: SentinelleAddress) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                HStack(spacing: SQSpace.sm) {
                    SentinelleSectionTitle(title: "Latence", systemImage: "waveform.path.ecg")
                    if let points, SentinelleLatencySeries(points: points).samples.count >= 3 {
                        SentinelleFullScreenButton(identifier: "sentinelle.latency.expand") {
                            ANFRLandscapeHost.present(SentinelleChartFullScreen(
                                kind: .latency(SentinelleLatencySeries(points: points)),
                                title: String(localized: "Latence \(family.label)"),
                                subtitle: [target?.label, address.address, window.periodLabel]
                                    .compactMap { $0 }.joined(separator: " · "),
                                window: window,
                                onClose: ANFRLandscapeHost.dismissCurrent
                            ))
                        }
                    }
                }
                // Le bouton fait 44 pt : le titre garde sa place dans la carte.
                .padding(.vertical, -SQSpace.sm)
                SentinelleWindowPicker(selection: $window) { selected = nil }

                if let points {
                    let series = SentinelleLatencySeries(points: points)
                    if series.samples.count >= 3 {
                        latencyHeader(series)
                        SentinelleLatencyChart(series: series, window: window, selected: $selected)
                            .frame(height: 148)
                        latencyFooter(series)
                        if !series.unmeasured.isEmpty { SentinelleUnmeasuredNote() }
                    } else {
                        // Deux points ne font pas une courbe : plutôt que tracer
                        // un segment trompeur, on dit ce qui manque. Et « rien à
                        // tracer parce que rien ne répond » n'est PAS « rien à
                        // tracer parce qu'on vient de commencer » : le premier
                        // cas est la panne qu'on cherche justement à voir.
                        Text(emptyMessage(series, address))
                            .font(SQType.body)
                            .foregroundStyle(series.allLost ? SQColor.dangerInk : SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if !seriesLoad.failed {
                    SQSpinner()
                        .tint(SQColor.brandRed)
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// En-tête du graphe : la mesure sous le doigt, ou la dernière connue.
    private func latencyHeader(_ series: SentinelleLatencySeries) -> some View {
        let shown = selected ?? series.last
        let values = series.values
        return HStack(alignment: .bottom, spacing: SQSpace.md) {
            VStack(alignment: .leading, spacing: 1) {
                Text(SentinelleWording.ms(shown?.rttMs))
                    .font(SQFont.display(28, .bold))
                    .monospacedDigit()
                    .foregroundStyle(SQColor.label)
                Text(selected == nil
                    ? String(localized: "dernière mesure")
                    : (shown.map { $0.at.sqFormatted(date: .medium) } ?? ""))
                    .font(SQType.micro)
                    .foregroundStyle(SQColor.labelSecondary)
            }
            Spacer(minLength: 0)
            Text("min \(SentinelleWording.ms(values.min())) · max \(SentinelleWording.ms(values.max()))")
                .font(SQType.micro)
                .monospacedDigit()
                .foregroundStyle(SQColor.labelSecondary)
        }
    }

    private func latencyFooter(_ series: SentinelleLatencySeries) -> some View {
        HStack(spacing: SQSpace.sm) {
            Text(window.startLabel)
                .font(SQType.micro)
                .foregroundStyle(SQColor.labelSecondary)
            Spacer(minLength: 0)
            Text(series.lostCount == 0
                ? String(localized: "aucune mesure perdue")
                : SentinelleWording.lostBursts(series.lostCount))
                .font(SQType.micro)
                .foregroundStyle(series.lostCount == 0 ? SQColor.labelSecondary : SQColor.dangerInk)
            Spacer(minLength: 0)
            Text("maintenant")
                .font(SQType.micro)
                .foregroundStyle(SQColor.labelSecondary)
        }
    }

    /// La cadence est celle de la connexion ; le resserrement pendant une coupure
    /// n'existe qu'avec Premium (contrat abonnements v1 §1, D14). Sans quotas servis,
    /// un serveur plus ancien : l'explication d'avant, chaque minute par défaut.
    private func probeExplanation(_ target: SentinelleTarget) -> String {
        let cadence = SentinelleWording.cadence(target.intervalSec ?? 60)
        if model.tierQuotas?.incidentFastMode == false {
            return String(localized: "Nos serveurs envoient cinq « pings » d’un coup, \(cadence). IPv4 et IPv6 sont mesurés séparément ; \(target.label) est joignable dès que l’un des deux répond.")
        }
        // 5 s : `incidentIntervalSec` par défaut du serveur et contrat v1 §1.
        return String(localized: "Nos serveurs envoient cinq « pings » d’un coup, \(cadence), et toutes les cinq secondes dès qu’un paquet manque, pour dater une coupure à cinq secondes près. IPv4 et IPv6 sont mesurés séparément ; \(target.label) est joignable dès que l’un des deux répond.")
    }

    private func emptyMessage(_ series: SentinelleLatencySeries, _ address: SentinelleAddress) -> String {
        if series.allLost {
            return String(localized: "Aucune réponse en \(address.familyLabel) sur \(window.periodLabel) : il n’y a pas de latence à tracer, seulement des pertes.")
        }
        if series.isEmpty {
            return String(localized: "Aucune mesure en \(address.familyLabel) sur cette période. La sonde en produit une \(SentinelleWording.cadence(target?.intervalSec ?? 60)).")
        }
        if !series.unmeasured.isEmpty { return SentinelleUnmeasuredNote.message }
        return String(localized: "Pas encore assez de mesures pour tracer une courbe.")
    }

    // MARK: Mesures de la famille

    @ViewBuilder
    private func metricsCard(_ address: SentinelleAddress) -> some View {
        if let metrics = points?.addressMetrics(bucketSeconds: bucketSeconds) {
            GlassCard {
                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    SentinelleSectionTitle(
                        title: String(localized: "En \(address.familyLabel), sur \(window.periodLabel)"),
                        systemImage: "gauge.with.needle"
                    )
                    SentinelleMetricRow(
                        label: "Disponibilité",
                        hint: "cette famille seule",
                        value: SentinelleWording.percent(metrics.uptimePct, decimals: 2)
                    )
                    SentinelleMetricRow(
                        label: "Latence",
                        hint: "moyenne des réponses",
                        value: SentinelleWording.ms(metrics.rttMs)
                    )
                    SentinelleMetricRow(
                        label: "Gigue",
                        hint: "d’un ping au suivant",
                        value: SentinelleWording.ms(metrics.jitterMs)
                    )
                    SentinelleMetricRow(
                        label: "Perte",
                        hint: "moyenne des mesures",
                        value: SentinelleWording.percent(metrics.lossPct)
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Onglets

    private var tabPicker: some View {
        SQSegmentedFilter(
            selection: $tab,
            options: SentinelleDetailTab.allCases.map { (value: $0, label: $0.label, icon: String?.none) }
        )
        // Le segment ajoute sa propre marge latérale : on la compense.
        .padding(.horizontal, -SQSpace.lg)
        .accessibilityIdentifier("sentinelle.address.tabs")
    }

    @ViewBuilder
    private func section(_ target: SentinelleTarget, _ address: SentinelleAddress) -> some View {
        switch tab {
        case .diagnostic: diagnosticCard(address)
        case .trends: trendsCard
        case .proof: proofCard(target, address)
        }
    }

    // MARK: Diagnostic — le chemin

    /// Une latence globale dit QUE la ligne s'est dégradée ; le relevé par saut
    /// dit OÙ. Toutes les barres partagent la MÊME échelle : normaliser chaque
    /// ligne sur son propre maximum ferait paraître un saut à 2 ms aussi chargé
    /// qu'un saut à 200 ms.
    private func diagnosticCard(_ address: SentinelleAddress) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                SentinelleSectionTitle(title: "Le chemin jusqu’à toi", systemImage: "point.topleft.down.curvedto.point.bottomright.up")

                if diagnosticFailed {
                    unavailable
                } else if let hops = diagnostic?.hops {
                    if hops.isEmpty {
                        Text("Aucun relevé de chemin sur les dernières heures. Le premier arrive au plus tard un quart d’heure après la mise sous surveillance.")
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        familyMismatchNote(diagnostic?.family)
                        let peak = max(hops.compactMap(\.lastMs).max() ?? 10, 10)
                        VStack(spacing: SQSpace.md) {
                            ForEach(hops) { hop in
                                hopRow(hop, peak: peak)
                            }
                        }
                        Text("Chaque maillon est mesuré depuis nos serveurs. Un saut muet ne répond pas aux sondes mais laisse passer le trafic : ce n’est pas une panne.")
                            .font(SQType.micro)
                            .foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    loading
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func hopRow(_ hop: SentinelleHop, peak: Double) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.xs2) {
            HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
                Text(hop.collapsed > 1 ? "·" : "\(hop.idx)")
                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .frame(width: 16, alignment: .trailing)
                Text(hop.label)
                    .font(SQFont.body(14, hop.alwaysQuiet ? .regular : .semibold))
                    .foregroundStyle(hop.alwaysQuiet ? SQColor.labelSecondary : SQColor.label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: SQSpace.sm)
                Text(SentinelleWording.ms(hop.lastMs))
                    .font(SQFont.display(16, .bold))
                    .monospacedDigit()
                    .foregroundStyle(hop.lastMs == nil ? SQColor.labelSecondary : SQColor.label)
            }
            SentinelleBar(
                fraction: (hop.lastMs ?? 0) / peak,
                color: hop.alwaysQuiet ? SQColor.labelTertiary.opacity(0.4) : SQColor.brandRed,
                height: 6
            )
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Saut \(hop.idx), \(hop.label)"))
        .accessibilityValue(Text(SentinelleWording.ms(hop.lastMs)))
    }

    // MARK: Tendances

    private var trendsCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                SentinelleSectionTitle(title: "Comment la ligne évolue", systemImage: "chart.xyaxis.line")

                if trendsFailed {
                    unavailable
                } else if let trends {
                    familyMismatchNote(trends.family)
                    // Chaque phrase n'apparaît que si le serveur a jugé la mesure
                    // tenable : il renvoie `nil` plutôt qu'un chiffre fragile, et
                    // l'écran respecte ce silence au lieu d'afficher un zéro.
                    Text(worstSlotSentence(trends))
                        .font(SQType.body)
                        .foregroundStyle(SQColor.label)
                        .fixedSize(horizontal: false, vertical: true)

                    if let peers = trends.peers, let betterThan = peers.betterThanPct {
                        Text("Ta connexion répond plus vite que \(betterThan) % des \(peers.peerCount) lignes comparables du même opérateur.")
                            .font(SQType.body)
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    driftChart(trends.drift)
                } else {
                    loading
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func worstSlotSentence(_ trends: SentinelleTrends) -> String {
        guard let worst = trends.seasonality?.worst, let day = SentinelleWording.weekday(worst.dow) else {
            return String(localized: "Aucun créneau ne se détache : la ligne se comporte de la même façon à toute heure.")
        }
        let hour = String(format: "%02d", worst.hour)
        return String(localized: "Le créneau le plus lent est le \(day) vers \(hour) h, à \(SentinelleWording.ms(worst.p50)).")
    }

    @ViewBuilder
    private func driftChart(_ weeks: [SentinelleTrends.DriftWeek]) -> some View {
        let measured = weeks.compactMap(\.p50)
        if measured.count >= 2 {
            let peak = max(measured.max() ?? 1, 1)
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                Text("Dérive sur douze semaines")
                    .font(SQType.micro)
                    .foregroundStyle(SQColor.labelSecondary)
                HStack(alignment: .bottom, spacing: SQSpace.xs) {
                    ForEach(weeks) { week in
                        // Une semaine sans mesure garde sa place, en creux : la
                        // retirer resserrerait le graphe et inventerait une
                        // continuité qui n'existe pas.
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(week.p50 == nil ? SQColor.fill : SQColor.brandRed.opacity(0.8))
                            .frame(height: max(60 * ((week.p50 ?? 0) / peak), week.p50 == nil ? 3 : 6))
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 60, alignment: .bottom)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Dérive sur douze semaines"))
            .accessibilityValue(Text("de \(SentinelleWording.ms(measured.first)) à \(SentinelleWording.ms(measured.last))"))
        } else {
            Text("Il faut au moins deux semaines de mesures pour parler de dérive.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Preuve

    private func proofCard(_ target: SentinelleTarget, _ address: SentinelleAddress) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                SentinelleSectionTitle(title: "Journal horodaté", systemImage: "doc.text.magnifyingglass")

                if proofFailed {
                    unavailable
                } else if let proof {
                    if let availability = proof.availability {
                        SentinelleMetricRow(
                            label: "Disponibilité",
                            // Le dénominateur est le temps RÉELLEMENT couvert :
                            // annoncer 30 jours après trois jours de mesures
                            // serait un chiffre faux, pas une approximation.
                            hint: String(localized: "sur \(availability.coveredHours) h réellement mesurées"),
                            value: SentinelleWording.percent(availability.uptimePct, decimals: 3)
                        )
                        SentinelleMetricRow(
                            label: "Indisponibilité",
                            hint: "cumul sur 30 jours",
                            value: SentinelleWording.duration(availability.downSeconds)
                        )
                    } else {
                        Text("Pas encore assez d’heures mesurées pour avancer une disponibilité opposable.")
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    let outages = proof.incidents.filter(\.isOutage)
                    if outages.isEmpty {
                        Text("Aucune coupure enregistrée en \(address.familyLabel) sur 30 jours.")
                            .font(SQType.body)
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        VStack(spacing: SQSpace.sm) {
                            ForEach(outages) { incident in
                                incidentRow(incident)
                            }
                        }
                    }

                    // Encre pleine : `labelTertiary` reste volontairement sous le
                    // seuil du texte (DesignTokenContrastTests).
                    Text(probeExplanation(target))
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.label)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    loading
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func incidentRow(_ incident: SentinelleIncident) -> some View {
        HStack(alignment: .top, spacing: SQSpace.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(SentinelleWording.date(incident.startedAt))
                    .font(SQFont.body(13, .semibold))
                    .foregroundStyle(SQColor.label)
                Text(incident.family == nil
                    // Un incident sans famille vaut pour toute la box : le dire
                    // évite de l'attribuer à cette adresse-là.
                    ? String(localized: "\(SentinelleWording.cause(incident)) · toute la connexion")
                    : SentinelleWording.cause(incident))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
            Spacer(minLength: SQSpace.sm)
            Text(incident.endedAt == nil
                ? String(localized: "en cours")
                : SentinelleWording.duration(incident.durationSec))
                .font(SQFont.display(14, .bold))
                .monospacedDigit()
                .foregroundStyle(incident.endedAt == nil ? SQColor.dangerInk : SQColor.label)
        }
        .padding(.vertical, SQSpace.sm)
        .padding(.horizontal, SQSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqSurface(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: États partagés

    private var loading: some View {
        SQSpinner()
            .tint(SQColor.brandRed)
            .frame(maxWidth: .infinity, minHeight: 60)
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Text(sectionFailure ?? String(localized: "Cette lecture n’est pas encore disponible sur ce serveur."))
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Réessayer") {
                diagnosticFailed = false
                trendsFailed = false
                proofFailed = false
                sectionFailure = nil
                Task { await loadSection() }
            }
            .font(SQFont.body(14, .semibold))
            .foregroundStyle(SQColor.accentInk)
            .frame(minHeight: 44)
        }
    }

    /// Un 404 dit que la route manque ; le reste est une erreur à réessayer.
    private func describeFailure(_ error: Error) -> String {
        if case APIError.http(let status, _, _, _, _) = error, status == 404 {
            return String(localized: "Cette lecture n’est pas encore disponible sur ce serveur.")
        }
        return error.userFacingMessage
    }

    // MARK: Chargements

    private func loadSeries() async {
        let requestKey = seriesKey
        let context = seriesContext
        let requestedWindow = window
        let requestedFamily = family
        let (generation, clearPoints) = seriesLoad.begin(context: context, key: requestKey)
        // Une nouvelle fenêtre/adresse ne doit jamais montrer les anciens points.
        // Un rafraîchissement du même contexte les conserve avec un état explicite.
        if clearPoints {
            points = nil
            servedFamily = nil
            bucketSeconds = nil
            selected = nil
        }
        do {
            let response = try await model.service.series(
                targetId: targetId, window: requestedWindow, family: requestedFamily
            )
            guard !Task.isCancelled, requestKey == seriesKey,
                  seriesLoad.succeed(context: context, key: requestKey, generation: generation) else { return }
            // Filtre REFAIT sur le champ `family` de chaque point : un serveur qui
            // ignorerait le paramètre renverrait les deux piles mélangées, et une
            // IPv6 morte se dissoudrait dans les mesures IPv4 — exactement la panne
            // que cet écran doit rendre visible.
            points = response.family == nil ? response.points.inFamily(requestedFamily) : response.points
            servedFamily = response.family
            bucketSeconds = response.bucketSeconds
        } catch is CancellationError {
            // Une tâche ANNULÉE n'a rien appris. Elle laissait pourtant un
            // tableau vide, et l'écran annonçait « Aucune mesure sur cette
            // période. La sonde en produit une par minute. » — une affirmation
            // fausse, sur la foi d'un simple changement de fenêtre.
            return
        } catch {
            guard !Task.isCancelled, requestKey == seriesKey else { return }
            _ = seriesLoad.fail(key: requestKey, generation: generation)
        }
    }

    /// Diagnostic, tendances et preuve décrivaient l'ancienne adresse : on les efface
    /// et on relit l'onglet ouvert, sans attendre qu'on en change.
    private func resetSections() {
        diagnostic = nil
        trends = nil
        proof = nil
        diagnosticFailed = false
        trendsFailed = false
        proofFailed = false
        sectionFailure = nil
        Task { await loadSection() }
    }

    /// Les lectures longues ne sont chargées qu'à l'ouverture de leur onglet :
    /// elles coûtent des requêtes très différentes et personne ne les consulte
    /// toutes. Un échec se dit — le confondre avec « rien à montrer »
    /// déguiserait une route absente en ligne parfaitement saine.
    private func loadSection() async {
        switch tab {
        case .diagnostic:
            guard diagnostic == nil, !diagnosticFailed else { return }
            do { diagnostic = try await model.service.diagnostic(targetId: targetId, family: family) }
            catch { if !error.isCancellation { sectionFailure = describeFailure(error); diagnosticFailed = true } }
        case .trends:
            guard trends == nil, !trendsFailed else { return }
            do { trends = try await model.service.trends(targetId: targetId, family: family) }
            catch { if !error.isCancellation { sectionFailure = describeFailure(error); trendsFailed = true } }
        case .proof:
            guard proof == nil, !proofFailed else { return }
            do { proof = try await model.service.proof(targetId: targetId, family: family) }
            catch { if !error.isCancellation { sectionFailure = describeFailure(error); proofFailed = true } }
        }
    }
}

/// Sépare la fenêtre chargée de la requête courante : un échec de rafraîchissement
/// garde les anciens points, tandis qu'un changement d'adresse/fenêtre les efface.
struct SentinelleSeriesLoadState {
    private(set) var loadedContext: String?
    private(set) var isLoading = false
    private(set) var failed = false
    private var requestKey: String?
    private var generation = 0

    mutating func begin(context: String, key: String) -> (generation: Int, clearPoints: Bool) {
        generation += 1
        requestKey = key
        isLoading = true
        failed = false
        return (generation, loadedContext != context)
    }

    mutating func succeed(context: String, key: String, generation: Int) -> Bool {
        guard self.generation == generation, requestKey == key else { return false }
        loadedContext = context
        isLoading = false
        failed = false
        return true
    }

    mutating func fail(key: String, generation: Int) -> Bool {
        guard self.generation == generation, requestKey == key else { return false }
        isLoading = false
        failed = true
        return true
    }
}

enum SentinelleDetailTab: String, CaseIterable, Identifiable {
    case diagnostic
    case trends
    case proof

    var id: String { rawValue }

    var label: String {
        switch self {
        case .diagnostic: return "Diagnostic"
        case .trends: return "Tendances"
        case .proof: return "Preuve"
        }
    }
}
