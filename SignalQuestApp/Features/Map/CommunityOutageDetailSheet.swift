import SwiftUI
import UIKit

/// La feuille d'une panne SIGNALÉE PAR LA COMMUNAUTÉ, ouverte depuis son marqueur de carte ou
/// depuis une ligne de « Pannes signalées ».
///
/// Distincte d'`OutageDetailSheet`, qui affiche un incident publié par un opérateur : les deux
/// n'ont ni les mêmes champs (aucune date de rétablissement prévu ici, mais un décompte de
/// confirmations), ni surtout la même autorité. Les fondre ferait perdre la distinction que
/// toute la fonctionnalité cherche à établir — qui affirme quoi.
///
/// Ce que la feuille ajoute au marqueur : l'identité du site, son adresse, depuis quand, qui l'a
/// signalée, et la CHRONOLOGIE. L'état, la progression vers la confirmation et l'arbitrage restent
/// portés par `CommunityOutageCard`, déjà utilisé par la fiche antenne et la page « Pannes
/// signalées ». Les réécrire ici ferait exister trois versions du même geste — et surtout trois
/// occasions de laisser filer l'égalité visuelle stricte entre « Oui, c'est HS » et « Non, ça
/// marche », qui est précisément ce qui empêche l'arbitrage d'orienter la communauté.
struct CommunityOutageDetailSheet: View {
    let service: CommunityOutageServicing
    /// Nom d'opérateur tel que le registre du marché l'écrit — le même que le marqueur de carte.
    /// Résolu par l'appelant, comme `PlannedDetailSheet` : le registre vit dans le modèle de la
    /// carte, et la clé brute (« BOUYGUES_TELECOM ») donnerait deux noms pour une même panne.
    let operatorLabel: String
    /// Appelé quand la panne a changé d'état : la carte doit se recharger, sinon son marqueur
    /// garderait les compteurs d'avant le vote.
    var onChanged: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var services: AppServices

    /// La panne, remplacée par la version que le serveur renvoie après chaque vote. Le serveur
    /// fait autorité sur l'état, le décompte et `canVote` — les recalculer localement finirait
    /// par diverger de sa machine à états.
    @State private var outage: CommunityOutage
    @State private var voting = false
    @State private var errorMessage: String?
    /// Fermeture en vol : le bouton s'y remplace par un indicateur.
    @State private var closing = false
    /// La fermeture attend confirmation. Le geste est irréversible ET collectif : il ne part
    /// jamais du premier appui.
    @State private var confirmingClose = false
    /// Chronologie dépliée. Une panne très confirmée aligne une voix par personne : la feuille
    /// s'ouvre sur les derniers événements, qui sont ceux qu'on vient chercher.
    @State private var timelineExpanded = false
    /// L33 : le lieu créé depuis cette feuille, et la phrase qui suit « Surveiller cette zone ».
    /// Dite DANS la feuille : le bandeau de l'app s'affiche sous elle et ne se verrait pas.
    @State private var placeFromHere: OutagePlaceRef?
    @State private var watching = false
    @State private var watchNotice: OutageWatchOutcome?
    @State private var watchNoticeTask: Task<Void, Never>?
    /// Ce lieu préviendra-t-il ? Lu après « Surveiller » (règle commune du 15/12).
    @State private var alertReadiness: OutageAlertReadiness = .unknown
    @State private var enablingAlerts = false
    /// La phrase qui suit « Activer les alertes » : réussite, ou échec (l'avertissement reste).
    @State private var alertsResult: (text: String, failed: Bool)?
    @State private var showNotificationSettings = false

    /// Au-delà, la chronologie se replie. Cinq lignes couvrent la vie d'une panne ordinaire —
    /// signalement, deux ou trois voix, confirmation.
    private static let collapsedTimelineCount = 5

    init(
        outage: CommunityOutage,
        service: CommunityOutageServicing,
        operatorLabel: String,
        onChanged: (() -> Void)? = nil
    ) {
        _outage = State(initialValue: outage)
        self.service = service
        self.operatorLabel = operatorLabel
        self.onChanged = onChanged
    }

    private var tint: Color {
        outage.state.isVisible ? OutageTint.of(outage.severity) : OutageTint.resolved
    }

    /// La même gravité, en version LISIBLE : les teintes de marqueur ne tiennent pas le 4,5:1 de
    /// WCAG 1.4.3 dès qu'elles portent des mots.
    private var ink: Color {
        outage.state.isVisible ? OutageTint.inkOf(outage.severity) : OutageTint.resolvedInk
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                header
                if outage.state.isVisible {
                    // L'ARBITRAGE seul : l'en-tête ci-dessus vient d'écrire l'état et la gravité,
                    // et la carte de la fiche antenne les aurait réécrits juste en dessous.
                    OutageArbitrationBlock(
                        outage: outage,
                        onVote: { _, kind in Task { await vote(kind) } },
                        isVoting: voting
                    )
                    .disabled(voting)
                } else {
                    closedNotice
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.dangerInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                // La même ligne que dans « Pannes signalées » : surveiller la zone, ou dire quel
                // lieu la couvre déjà.
                if outage.state.isVisible {
                    OutageWatchLine(
                        place: outage.inMyPlaces ?? placeFromHere,
                        canWatch: canWatch,
                        isWatching: watching,
                        isDisabled: voting
                    ) {
                        Task { await watch() }
                    }
                }
                if let watchNotice {
                    watchNoticeView(watchNotice)
                }
                if placeFromHere != nil, alertReadiness.isWarning {
                    OutageAlertWarning(
                        readiness: alertReadiness,
                        enabling: enablingAlerts,
                        onEnable: { Task { await enableAlerts() } },
                        onOpenSettings: { showNotificationSettings = true }
                    )
                }
                if let alertsResult {
                    Text(alertsResult.text)
                        .font(SQType.caption)
                        .foregroundStyle(alertsResult.failed ? SQColor.dangerInk : SQColor.labelSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Les MÊMES actions que sur la page « Pannes signalées » : deux chemins vers la
                // même panne doivent offrir les mêmes gestes. L'auteur pouvait refermer la sienne
                // depuis la liste mais pas depuis la feuille ouverte par le marqueur ou par une
                // notification — c'est-à-dire précisément là où il l'apprend.
                if outage.canClose { closeButton }
                // LA CONVERSATION, sous l'arbitrage et nettement séparée de lui : voter demande
                // d'être sur zone et fait bouger l'état de la panne, commenter est ouvert à tous
                // et ne change rien. Le bouton ne se glisse donc pas parmi ceux d'arbitrage.
                if let postId = outage.socialPostId {
                    OutageThreadSection(postId: postId, commentCount: outage.commentCount)
                }
                timelineSection
                infoSection
            }
            .padding()
            .padding(.top, SQSpace.sm)
            // L'arrivée sur l'état de la panne, et son basculement quand un vote la fait changer :
            // deux des trois moments où le mouvement dit quelque chose. Rien ne bouge en régime
            // permanent.
            .sqAnimation(SQMotion.standard, value: outage.state)
            .sqAnimation(SQMotion.standard, value: watchNotice)
        }
        .presentationDetents([.height(440), .medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackgroundCompat(SQColor.bg)
        .task { await loadTimeline() }
        .sqPresent(isPresented: $showNotificationSettings) {
            NavigationStack {
                NotificationSettingsView(userService: services.users)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("OK") { showNotificationSettings = false }
                        }
                    }
            }
        }
        // `alert` et non `confirmationDialog`, pour la même raison que la page « Pannes
        // signalées » : les deux issues doivent être NOMMÉES et la phrase de portée rester
        // lisible, ce qu'un dialogue en popover ne garantit pas.
        .alert("Refermer cette panne ?", isPresented: $confirmingClose) {
            Button("Refermer", role: .destructive) { Task { await close() } }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Elle disparaîtra de la carte pour tout le monde, tout de suite. On ne peut pas revenir en arrière.")
        }
    }

    /// « La panne est terminée » — le composant partagé, pour que le geste soit rigoureusement le
    /// même ici, dans la page « Pannes signalées » et dans la fiche antenne.
    ///
    /// Désactivé aussi pendant un vote : les deux écritures portent sur la même panne, et laisser
    /// partir une fermeture par-dessus une voix en vol ferait revenir la réponse du serveur dans un
    /// ordre imprévisible.
    private var closeButton: some View {
        OutageCloseButton(closing: closing) { confirmingClose = true }
            .disabled(voting)
    }

    // MARK: - Surveiller cette zone (L33)

    /// Un lieu appartient à un compte : en invité, le bouton n'existe pas.
    private var canWatch: Bool {
        AppEnvironment.usesDemoData || LocalAccountScope.sessionSnapshot() != nil
    }

    private func watch() async {
        guard !watching, placeFromHere == nil, outage.inMyPlaces == nil else { return }
        watching = true
        defer { watching = false }
        guard let outcome = await OutageWatchPlace.create(for: outage, in: services.privacy) else { return }
        if let place = outcome.place {
            placeFromHere = place
            // La phrase ne promet l'alerte que si la lecture le permet : lue AVANT de la dire.
            alertReadiness = await alertCheck.readiness()
            alertsResult = nil
        }
        if case .alreadyThere = outcome,
           let place = await OutageWatchPlace.existingPlace(for: outage, in: services.privacy) {
            // La ligne dit le lieu qui couvre déjà la panne ; rien à annuler ni à activer ici.
            placeFromHere = place
        }
        showWatchNotice(outcome)
    }

    private var alertCheck: OutageAlertCheck { .live(api: services.api, users: services.users) }

    private func enableAlerts() async {
        guard !enablingAlerts else { return }
        enablingAlerts = true
        defer { enablingAlerts = false }
        if let failure = await alertCheck.enable() {
            alertsResult = (failure, true)
            return
        }
        alertReadiness = .on
        alertsResult = (String(localized: "Alertes de pannes activées pour tous tes lieux"), false)
    }

    /// Six secondes, comme le bandeau : le temps de lire et de revenir sur un appui de trop.
    private func showWatchNotice(_ outcome: OutageWatchOutcome) {
        watchNoticeTask?.cancel()
        watchNotice = outcome
        let announcement = [outcome.title, outcome.sentence(alerts: alertReadiness)].compactMap { $0 }.joined(separator: ". ")
        UIAccessibility.post(notification: .announcement, argument: announcement)
        watchNoticeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            watchNotice = nil
        }
    }

    private func undoWatch(_ place: OutagePlaceRef) async {
        watchNoticeTask?.cancel()
        if let failure = await OutageWatchPlace.undo(place, in: services.privacy) {
            showWatchNotice(.failed(failure))
            return
        }
        placeFromHere = nil
        watchNotice = nil
        alertReadiness = .unknown
        alertsResult = nil
    }

    private func watchNoticeView(_ notice: OutageWatchOutcome) -> some View {
        HStack(alignment: .center, spacing: SQSpace.sm) {
            Image(systemName: notice.variant.systemImage)
                .foregroundStyle(notice.variant.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if let title = notice.title {
                    Text(title).font(SQType.caption.weight(.bold))
                }
                Text(notice.sentence(alerts: alertReadiness)).font(SQType.caption)
            }
            .foregroundStyle(SQColor.label)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if notice.canUndo, let place = notice.place {
                Button(String(localized: "Annuler")) { Task { await undoWatch(place) } }
                    .font(SQType.caption.weight(.bold))
                    .tint(notice.variant.tint)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("outage.watchUndo")
            }
        }
        .padding(SQSpace.md)
        .sqCardBackground()
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("outage.watchNotice")
    }

    // MARK: - Sections

    /// Le site EN TÊTE, avant la gravité : on arrive ici en se demandant « quel endroit ? », la
    /// couleur ayant déjà répondu à « à quel point ? » sur la carte. En-tête Halo : l'opérateur en
    /// petites capitales, le lieu, son adresse, puis l'état et la gravité en étiquette.
    private var header: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm2) {
            HStack(alignment: .top, spacing: SQSpace.sm) {
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    Text(verbatim: operatorLabel).sqKicker()
                    Text(siteLabel)
                        .font(SQType.title)
                        .foregroundStyle(SQColor.label)
                        .fixedSize(horizontal: false, vertical: true)
                    // L'adresse juste sous le lieu : « quel endroit ? » est la question de
                    // l'en-tête, et un nom de site (« Site 3079254 ») n'y répond pas.
                    if let address = secondaryAddress {
                        Text(address)
                            .font(SQType.subhead)
                            .foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                SQIconButton("xmark", label: "Fermer", identifier: "outage.detail.close") {
                    dismiss()
                }
            }
            HStack(spacing: SQSpace.xs) {
                Image(systemName: outage.state.isVisible ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .accessibilityHidden(true)
                Text(headline)
                    .font(SQFont.body(13, .semibold, relativeTo: .footnote))
            }
            .foregroundStyle(ink)
            .padding(.horizontal, SQSpace.sm2)
            .padding(.vertical, SQSpace.xs + 1)
            .background(tint.opacity(0.13), in: Capsule(style: .continuous))
            .accessibilityElement(children: .combine)
        }
    }

    /// Une panne close ouverte depuis une carte pas encore rechargée. Le bloc d'arbitrage ne
    /// connaît que les pannes ouvertes : sans ce texte, la feuille serait muette.
    private var closedNotice: some View {
        Text(closedReason)
            .font(SQType.subhead)
            .foregroundStyle(SQColor.labelSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(SQSpace.md)
            .background(SQColor.fill, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
    }

    /// La chronologie.
    ///
    /// Absente tant que le serveur ne l'a pas chargée, et c'est une VRAIE distinction : une panne
    /// porte toujours au moins son signalement d'origine, donc un bloc vide signalerait une
    /// anomalie, pas une absence d'événement.
    ///
    /// Le serveur la rend du plus ANCIEN au plus récent ; on l'inverse à l'affichage. Ce qu'on
    /// vient lire sur une panne en cours, c'est ce qui s'est passé en dernier — et c'est aussi ce
    /// qu'un repli à cinq lignes doit garder.
    @ViewBuilder
    private var timelineSection: some View {
        if let timeline = outage.timeline, !timeline.isEmpty {
            let events = Array(timeline.reversed())
            let shown = timelineExpanded ? events : Array(events.prefix(Self.collapsedTimelineCount))
            VStack(alignment: .leading, spacing: SQSpace.xs2) {
                Text("Chronologie").sqKicker().accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: SQSpace.md) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { index, entry in
                        timelineRow(entry, isFirst: index == 0, isLast: index == shown.count - 1)
                    }
                }
                if !timelineExpanded, events.count > Self.collapsedTimelineCount {
                    Button("Voir tout") { timelineExpanded = true }
                        .font(SQFont.body(13, .semibold))
                        .foregroundStyle(SQColor.accentInk)
                        .frame(minHeight: 44, alignment: .leading)
                }
                }
                .padding(SQSpace.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .sqCardBackground()
            }
        }
    }

    /// Une ligne d'événement : pastille, filet de liaison, heure relative, phrase.
    ///
    /// Le filet est un rectangle ÉTIRÉ dans la colonne de gauche, pas un séparateur entre deux
    /// rangées : il doit suivre la hauteur du texte, qui passe à deux lignes dès que la phrase
    /// s'allonge. L'espacement inter-rangées est porté par le padding bas de la colonne de droite,
    /// pour que le filet le traverse au lieu de s'y interrompre.
    private func timelineRow(_ entry: OutageTimelineEntry, isFirst: Bool, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: SQSpace.md) {
            VStack(spacing: 0) {
                Circle()
                    .fill(isFirst ? ink : SQColor.separator)
                    .frame(width: 9, height: 9)
                    .padding(.top, 5)
                if !isLast {
                    Rectangle()
                        .fill(SQColor.separator)
                        .frame(width: 1.5)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: 9)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                if let when = SignalFormatters.date(entry.at, includingTime: true, relative: true) {
                    Text(when)
                        .font(SQFont.body(13, .semibold))
                        .foregroundStyle(SQColor.label)
                }
                Text(phrase(for: entry))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, isLast ? 0 : SQSpace.md)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var infoSection: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs2) {
        Text("Détails").sqKicker().accessibilityAddTraits(.isHeader)
        VStack(alignment: .leading, spacing: 0) {
            infoRow("Depuis", SignalFormatters.date(outage.startedAt, includingTime: true, relative: true))
            infoRow("Adresse", outage.address)
            infoRow("Signalée par", outage.reporterName)
            infoRow("Opérateur", operatorLabel)
            infoRow("Site", outage.siteName ?? outage.targetId)
            infoRow("Démentis", outage.disputeCount > 0 ? "\(outage.disputeCount)" : nil)
            // Bandes et secteurs : absents d'une panne totale, où la question n'est pas posée —
            // `infoRow` masque donc la ligne d'elle-même. Les jetons sont affichés tels quels,
            // en majuscules : une bande inconnue de cette version doit rester lisible.
            infoRow(
                "Fréquences",
                outage.affectedBands.isEmpty
                    ? nil
                    : outage.affectedBands.map { $0.uppercased() }.joined(separator: " · ")
            )
            infoRow(
                "Secteurs",
                outage.affectedSectors.isEmpty
                    ? nil
                    : outage.affectedSectors.map { "\($0)°" }.joined(separator: " · ")
            )
            // Le RÉSUMÉ de la capture, jamais la capture : le serveur l'a déjà purgé de toute
            // position, et c'est lui qui étiquette les captures iOS comme partielles.
            infoRow("Mesure jointe", outage.radioSummary)
            /* « Trois personnes captent à nouveau, la dernière il y a 4 min. »
               La seule voie par laquelle un iPhone peut savoir qu'un site répond de nouveau :
               Apple n'expose aucune métrique radio, et cette app ne lira jamais un eNB elle-même.
               Ce sont les téléphones Android qui constatent ; celui-ci lit.

               Un CONSTAT, jamais un vote : la ligne vit ici, parmi les faits, et non parmi les
               boutons d'arbitrage. Capter une cellule ne veut pas dire que le service est rendu. */
            infoRow("Captent à nouveau", sightingsLabel)
        }
        .padding(.vertical, SQSpace.xs)
        .sqCardBackground()
        }
    }


    /**
     « 3 personnes · il y a 4 min », ou rien.

     Rien, et surtout pas « 0 personne » : ça se lirait comme une panne aggravée, alors que ça ne
     veut dire que « aucun appareil Android n'est passé par là ».
     */
    private var sightingsLabel: String? {
        guard outage.sightingCount > 0 else { return nil }
        let people = outage.sightingCount == 1
            ? String(localized: "1 personne")
            : String(localized: "\(outage.sightingCount) personnes")
        guard let iso = outage.lastSightingAt, let date = parseISODate(iso) else { return people }
        let ago = RelativeDateTimeFormatter()
        ago.unitsStyle = .short
        return "\(people) · \(ago.localizedString(for: date, relativeTo: Date()))"
    }


    /**
     Une date ISO du serveur, avec ou sans fraction de seconde.

     Deux passes, comme partout ailleurs dans l'app : Postgres rend les timestamps avec les
     millisecondes, mais pas toujours — et `ISO8601DateFormatter` refuse tout net ce qu'il n'a pas
     été configuré à attendre.
     */
    private func parseISODate(_ raw: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    @ViewBuilder
    private func infoRow(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            HStack(alignment: .top) {
                Text(LocalizedStringKey(label))
                    .font(SQType.subhead)
                    .foregroundStyle(SQColor.labelSecondary)
                Spacer()
                Text(value)
                    .font(SQFont.body(13.5, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(SQColor.label)
                    .multilineTextAlignment(.trailing)
            }
            .padding(.horizontal, SQSpace.md)
            .padding(.vertical, SQSpace.sm + 1)
            Divider().padding(.leading, SQSpace.md)
        }
    }

    // MARK: - Présentation

    private var siteLabel: String {
        if let name = outage.siteName, !name.isEmpty { return name }
        return outage.targetId.isEmpty ? String(localized: "Panne signalée") : String(localized: "Site \(outage.targetId)")
    }

    /// L'adresse, sauf quand elle RÉPÈTE mot pour mot le titre.
    ///
    /// Les deux champs viennent du même référentiel : sur les sites sans nom propre, `siteName`
    /// vaut déjà la voie — « route des Serrières », constaté sur l'API de production. L'en-tête
    /// afficherait alors deux fois le même texte. Une adresse plus complète, elle, reste affichée.
    private var secondaryAddress: String? {
        guard let address = outage.address?.trimmingCharacters(in: .whitespacesAndNewlines),
              !address.isEmpty,
              address.localizedCaseInsensitiveCompare(siteLabel) != .orderedSame
        else { return nil }
        return address
    }

    /// L'état ET la gravité, sur une seule ligne.
    ///
    /// La gravité n'était portée que par la COULEUR de l'en-tête : « Panne signalée » ne dit pas
    /// si le service est dégradé ou totalement absent. Un lecteur d'écran ne pouvait donc pas
    /// l'apprendre, ni personne ne distinguant l'ambre du rouge — alors que c'est ce qui décide
    /// s'il faut se déplacer. Le modèle de carte exige que cette feuille soit complète.
    ///
    /// Écrite ICI et nulle part ailleurs dans la feuille : le bloc d'arbitrage en dessous ne
    /// réécrit ni l'état ni la gravité, c'est tout l'objet de sa séparation d'avec la carte de la
    /// fiche antenne. Rien pour une panne close — « Rétablie » se suffit, et rappeler la gravité
    /// d'alors ferait lire une coupure en cours.
    private var headline: String {
        guard outage.state.isVisible else { return stateLabel }
        let severity = outage.severity == .degraded
            ? String(localized: "Service dégradé")
            : String(localized: "Plus aucun service")
        return "\(stateLabel) · \(severity)"
    }

    /// Suit ce qu'est DEVENUE la panne, pas ce qu'elle a été : garder « Panne signalée » sur une
    /// panne rétablie ferait lire une coupure en cours.
    private var stateLabel: String {
        switch outage.state {
        case .resolved: return String(localized: "Rétablie")
        case .rejected: return String(localized: "Écartée")
        case .dormant: return String(localized: "En veille")
        case .confirmed:
            return outage.operatorConfirmed
                ? String(localized: "Confirmée par l'opérateur")
                : String(localized: "Panne confirmée")
        case .reported: return String(localized: "Panne signalée")
        }
    }

    private var closedReason: String {
        switch outage.state {
        case .rejected: return String(localized: "La communauté n'a pas retrouvé cette panne.")
        case .dormant: return String(localized: "Sans nouvelle depuis un moment. Elle se refermera seule.")
        default: return String(localized: "Le réseau est revenu. Merci de l'avoir signalée.")
        }
    }

    /// La phrase d'un événement, écrite ICI et nulle part ailleurs.
    ///
    /// Le serveur ne rend qu'un genre : une phrase française renvoyée par l'API serait lue telle
    /// quelle par un utilisateur anglophone. `isSelf` remplace le nom de l'acteur — d'où une
    /// variante par verbe, « Quelqu'un confirme » et « Vous confirmez » ne se conjuguant pas de la
    /// même façon. Un genre inconnu n'arrive jamais jusqu'ici : le décodeur l'a déjà écarté.
    private func phrase(for entry: OutageTimelineEntry) -> String {
        switch entry.kind {
        case .reported:
            return entry.isSelf
                ? String(localized: "Tu as signalé la panne")
                : String(localized: "Signalé par quelqu'un")
        case .reportedAgain:
            return entry.isSelf
                ? String(localized: "Tu signales aussi la panne")
                : String(localized: "Quelqu'un signale aussi la panne")
        case .confirm:
            guard let services = inlineServices(entry.services) else {
                return entry.isSelf
                    ? String(localized: "Tu confirmes")
                    : String(localized: "Quelqu'un confirme")
            }
            return entry.isSelf
                ? String(localized: "Tu confirmes — \(services)")
                : String(localized: "Quelqu'un confirme — \(services)")
        case .dispute:
            return entry.isSelf
                ? String(localized: "Tu dis que ça marche")
                : String(localized: "Quelqu'un dit que ça marche")
        case .repaired:
            return entry.isSelf
                ? String(localized: "Tu signales le rétablissement")
                : String(localized: "Quelqu'un signale le rétablissement")
        case .stateConfirmed:
            return String(localized: "Panne confirmée par la communauté")
        case .operatorConfirmed:
            return String(localized: "\(operatorLabel) liste l'incident")
        case .dormant:
            return String(localized: "Panne mise en veille")
        case .resolvedCommunity:
            return String(localized: "La communauté signale le rétablissement")
        case .resolvedAuthor:
            return entry.isSelf
                ? String(localized: "Tu as refermé la panne")
                : String(localized: "Panne refermée par son auteur")
        case .resolvedOperator:
            return String(localized: "\(operatorLabel) a rétabli le service")
        case .resolvedMeasured:
            return String(localized: "Réseau mesuré comme revenu")
        case .resolvedAdmin:
            return String(localized: "Panne close par la modération")
        case .resolvedExpired:
            return String(localized: "Sans nouvelles : refermée automatiquement")
        case .rejected:
            return String(localized: "Panne écartée")
        }
    }

    /// « Internet, Voix » — les mêmes trois mots que partout ailleurs dans la fonctionnalité, et
    /// composés par le même helper.
    ///
    /// Pas de forme minuscule dédiée (« données », « appels ») : ce sont les libellés de services
    /// choisis pour le produit, et en donner deux versions rendrait le vocabulaire flottant.
    private func inlineServices(_ services: [String]) -> String? {
        let label = OutageServices.label(codes: services)
        return label.isEmpty ? nil : label
    }

    // MARK: - Actions

    /// Va chercher la chronologie, que seule la route de détail porte.
    ///
    /// La carte et la page « Pannes signalées » rendent `timeline` à `nil` — le serveur ne la
    /// charge pas sur une liste. Un échec reste SILENCIEUX : le bloc ne se monte pas, et tout le
    /// reste de la feuille est déjà là. Une bannière d'erreur pour un complément d'information
    /// crierait plus fort que ce qu'elle apporte.
    private func loadTimeline() async {
        guard outage.timeline == nil else { return }
        if let detailed = try? await service.detail(outageId: outage.id) {
            outage = detailed
        }
    }

    /// Se prononcer, puis adopter la panne que le serveur renvoie.
    ///
    /// La position accompagne le vote sans jamais être vérifiée ici : l'éligibilité se joue côté
    /// serveur. Un refus arrive sous forme de CODE, que `OutageWriteError` met en mots.
    private func vote(_ kind: String) async {
        guard !voting else { return }
        voting = true
        errorMessage = nil
        // Le serveur vérifie l'éligibilité du vote depuis ce point : ne pas lui
        // présenter une ancienne position si le GPS ou l'autorisation a disparu.
        let here = services.location.cachedLocation()
        do {
            let response = try await service.vote(
                outageId: outage.id,
                kind: kind,
                latitude: here?.coordinate.latitude,
                longitude: here?.coordinate.longitude,
                accuracyMeters: here.flatMap { $0.horizontalAccuracy > 0 ? $0.horizontalAccuracy : nil }
            )
            // La réponse d'écriture porte la chronologie à jour : c'est ce vote-ci qui vient de
            // s'y ajouter, et le lecteur doit l'y voir sans relire la fiche.
            if let updated = response.outage { outage = updated }
            onChanged?()
        } catch {
            errorMessage = OutageWriteError.message(for: error)
        }
        voting = false
    }

    /// L'auteur referme sa panne.
    ///
    /// On adopte la panne renvoyée par le serveur plutôt que de fermer la feuille : elle bascule
    /// sous les yeux en « Rétablie », avec sa chronologie complétée de la ligne qu'on vient
    /// d'écrire. `onChanged` prévient la carte, dont le marqueur doit disparaître pour tout le
    /// monde. Le refus, lui, est écrit par le client sur le CODE reçu : `NOT_AUTHOR` et
    /// `OUTAGE_CLOSED` ne se disent pas pareil, et la phrase du serveur n'existe qu'en français.
    private func close() async {
        guard !closing else { return }
        closing = true
        errorMessage = nil
        do {
            let response = try await service.close(outageId: outage.id)
            if let updated = response.outage { outage = updated }
            onChanged?()
        } catch {
            errorMessage = OutageWriteError.message(for: error)
        }
        closing = false
    }
}
