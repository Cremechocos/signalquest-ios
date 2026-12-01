import SwiftUI

// Réputation (REP-1), comme Android `HaloReputation` (maquette validée du 06/10) : le palier de
// confiance sur la carte du niveau, son détail en feuille, et « Tes premiers jours » tant que les
// limites d'un nouveau compte s'appliquent. Route : GET /api/me/reputation, recalculée à chaque
// appel depuis les contributions encore en ligne (un retrait fait baisser le palier de lui-même).

/// La réputation de la personne connectée, telle que le serveur la calcule.
struct MyReputation: Decodable, Equatable, Sendable {
    /// Palier suivant : ce qu'il manque, et la date à partir de laquelle l'ancienneté ou la fin
    /// d'un plafond le permet (nil si rien ne bloque).
    struct Next: Equatable, Sendable {
        let level: MessageRequestTier
        let missingContributions: Int
        let eligibleFrom: Date?
    }

    /// Limites d'un nouveau compte ; absentes une fois publications et liens levés.
    struct NewAccount: Equatable, Sendable {
        let dailyUsed: Int
        let dailyLimit: Int
        let liftsAt: Int?
        let liftedLimit: Int?
        let linksAllowed: Bool
        let linksFrom: Date?
    }

    /// Contributions encore en ligne, par famille ; leur somme fait le score.
    struct Counts: Equatable, Sendable {
        var identifications = 0
        var photos = 0
        var outages = 0
        var bugs = 0
        var customSites = 0
    }

    /// nil pour un palier que l'app ne connaît pas : aucune pastille plutôt qu'un texte inventé.
    let level: MessageRequestTier?
    let counts: Counts
    let next: Next?
    /// Une décision de modération plafonne le palier à « Membre ».
    let isCapped: Bool
    let cappedUntil: Date?
    let newAccount: NewAccount?

    init(level: MessageRequestTier?, counts: Counts = Counts(), next: Next? = nil, isCapped: Bool = false,
         cappedUntil: Date? = nil, newAccount: NewAccount? = nil) {
        self.level = level
        self.counts = counts
        self.next = next
        self.isCapped = isCapped
        self.cappedUntil = cappedUntil
        self.newAccount = newAccount
    }

    private enum CodingKeys: String, CodingKey { case level, counts, next, capped, newAccount }
    private enum CountKeys: String, CodingKey { case identifications, photos, outages, bugs, customSites }
    private enum NextKeys: String, CodingKey { case level, missingContributions, eligibleFrom }
    private enum CapKeys: String, CodingKey { case until }
    private enum NewAccountKeys: String, CodingKey { case dailyPosts, linksAllowed, linksFrom }
    private enum DailyKeys: String, CodingKey { case used, limit, liftsAt, liftedLimit }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        level = c.decodeFlexibleString(forKey: .level).flatMap(MessageRequestTier.init(rawValue:))

        let served = try? c.nestedContainer(keyedBy: CountKeys.self, forKey: .counts)
        func count(_ key: CountKeys) -> Int { max(((try? served?.decodeIfPresent(Int.self, forKey: key)) ?? nil) ?? 0, 0) }
        counts = Counts(identifications: count(.identifications), photos: count(.photos), outages: count(.outages),
                        bugs: count(.bugs), customSites: count(.customSites))

        if let n = try? c.nestedContainer(keyedBy: NextKeys.self, forKey: .next),
           let nextLevel = n.decodeFlexibleString(forKey: .level).flatMap(MessageRequestTier.init(rawValue:)) {
            next = Next(level: nextLevel,
                        missingContributions: max((try? n.decodeIfPresent(Int.self, forKey: .missingContributions)) ?? 0, 0),
                        eligibleFrom: (try? n.decodeIfPresent(Date.self, forKey: .eligibleFrom)) ?? nil)
        } else {
            next = nil
        }

        if let cap = try? c.nestedContainer(keyedBy: CapKeys.self, forKey: .capped) {
            isCapped = true
            cappedUntil = (try? cap.decodeIfPresent(Date.self, forKey: .until)) ?? nil
        } else {
            isCapped = false
            cappedUntil = nil
        }

        if let limits = try? c.nestedContainer(keyedBy: NewAccountKeys.self, forKey: .newAccount) {
            let daily = try? limits.nestedContainer(keyedBy: DailyKeys.self, forKey: .dailyPosts)
            func count(_ key: DailyKeys) -> Int? { ((try? daily?.decodeIfPresent(Int.self, forKey: key)) ?? nil).map { max($0, 0) } }
            newAccount = NewAccount(
                dailyUsed: count(.used) ?? 0,
                dailyLimit: count(.limit) ?? 0,
                liftsAt: count(.liftsAt).flatMap { $0 > 0 ? $0 : nil },
                liftedLimit: count(.liftedLimit).flatMap { $0 > 0 ? $0 : nil },
                linksAllowed: ((try? limits.decodeIfPresent(Bool.self, forKey: .linksAllowed)) ?? nil) == true,
                linksFrom: (try? limits.decodeIfPresent(Date.self, forKey: .linksFrom)) ?? nil
            )
        } else {
            newAccount = nil
        }
    }
}

protocol ReputationServicing: Sendable {
    func mine() async throws -> MyReputation
}

final class ReputationService: ReputationServicing {
    private let api: APIClient
    init(api: APIClient) { self.api = api }

    func mine() async throws -> MyReputation {
        try await api.request(APIEndpoint(path: "/api/me/reputation"), as: MyReputation.self)
    }
}

/// Textes de la réputation, vérifiables sans vue.
enum ReputationText {
    /// Libellé du palier sur le profil (plus long que la pastille d'une demande de message).
    nonisolated static func tierLabel(_ tier: MessageRequestTier) -> String {
        switch tier {
        case .new: return String(localized: "Nouveau membre")
        case .member: return String(localized: "Membre")
        case .contributor: return String(localized: "Contributeur")
        case .trusted: return String(localized: "Membre de confiance")
        }
    }

    /// Les cinq familles qui comptent, dans l'ordre d'Android.
    nonisolated static func contributionRows(_ counts: MyReputation.Counts) -> [(label: String, value: Int)] {
        [(String(localized: "Identifications actives"), counts.identifications),
         (String(localized: "Photos approuvées"), counts.photos),
         (String(localized: "Pannes confirmées"), counts.outages),
         (String(localized: "Bugs résolus"), counts.bugs),
         (String(localized: "Sites communautaires"), counts.customSites)]
    }

    nonisolated static func nextTitle(_ next: MyReputation.Next) -> String {
        String(localized: "Prochain palier : \(tierLabel(next.level))")
    }

    /// « encore 3 contributions · à partir du 8 décembre » ; « À portée de main » si rien ne bloque.
    nonisolated static func nextDetail(_ next: MyReputation.Next) -> String {
        var parts: [String] = []
        if next.missingContributions > 0 {
            parts.append(String(localized: "encore \(next.missingContributions) contributions"))
        }
        if let from = next.eligibleFrom {
            parts.append(String(localized: "à partir du \(day(from))"))
        }
        return parts.isEmpty ? String(localized: "À portée de main") : parts.joined(separator: " · ")
    }

    nonisolated static func capNotice(_ reputation: MyReputation) -> String? {
        guard reputation.isCapped else { return nil }
        guard let until = reputation.cappedUntil else {
            return String(localized: "Ton palier est plafonné à « Membre » après une décision de modération.")
        }
        return String(localized: "Ton palier est plafonné à « Membre » jusqu’au \(day(until)) après une décision de modération.")
    }

    nonisolated static func postsValue(_ limits: MyReputation.NewAccount) -> String {
        "\(limits.dailyUsed.formatted()) / \(limits.dailyLimit.formatted())"
    }

    /// « Monte à 20 par jour après 3 contributions », seulement si la limite monte vraiment.
    nonisolated static func postsLift(_ limits: MyReputation.NewAccount) -> String? {
        guard let liftsAt = limits.liftsAt, let lifted = limits.liftedLimit, lifted > limits.dailyLimit else { return nil }
        return liftsAt == 1
            ? String(localized: "Monte à \(lifted) par jour après une contribution")
            : String(localized: "Monte à \(lifted) par jour après \(liftsAt) contributions")
    }

    nonisolated static func linksValue(_ limits: MyReputation.NewAccount) -> String {
        if limits.linksAllowed { return String(localized: "Autorisés") }
        guard let from = limits.linksFrom else { return String(localized: "Plus tard") }
        return String(localized: "À partir du \(day(from))")
    }

    private nonisolated static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide))
    }
}

/// Pastille neutre du palier : un statut, pas une mesure, donc ni carmin ni couleur de signal.
struct ReputationPill: View {
    let tier: MessageRequestTier

    var body: some View {
        Text(verbatim: ReputationText.tierLabel(tier))
            .font(SQType.caption(.bold))
            .foregroundStyle(SQColor.chipInk)
            .padding(.horizontal, SQSpace.sm2)
            .padding(.vertical, 4)
            .background(SQColor.chip, in: Capsule(style: .continuous))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Rangée « Palier de confiance » de la carte du niveau ; toucher ouvre le détail.
struct ReputationSummaryRow: View {
    let reputation: MyReputation
    let tier: MessageRequestTier
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: SQSpace.sm) {
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                // En grande police, la pastille passe sous le libellé au lieu de couper un mot.
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: SQSpace.xs) {
                        title
                        ReputationPill(tier: tier)
                    }
                } else {
                    HStack(spacing: SQSpace.sm) {
                        title
                        Spacer(minLength: SQSpace.xs)
                        ReputationPill(tier: tier)
                    }
                }
                if let next = reputation.next {
                    Text(verbatim: ReputationText.nextTitle(next))
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(SQColor.labelTertiary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text("Ouvre le détail du palier"))
    }

    private var title: some View {
        Text("Palier de confiance")
            .font(SQType.callout(.bold))
            .foregroundStyle(SQColor.label)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Feuille du palier, ouverte depuis la carte du niveau.
struct ReputationSheet: View {
    let reputation: MyReputation
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                ReputationDetail(reputation: reputation)
                    .padding(SQSpace.lg)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(SQColor.bg.ignoresSafeArea())
            .navigationTitle("Palier de confiance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
    }
}

/// Détail du palier : les quatre paliers, le plafond éventuel, ce qui mène au suivant et les
/// contributions qui comptent. Sans défilement, pour être rendu tel quel.
struct ReputationDetail: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let reputation: MyReputation

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.lg) {
            VStack(spacing: SQSpace.sm) {
                ForEach([MessageRequestTier.new, .member, .contributor, .trusted], id: \.self) { tier in
                    tierRow(tier, current: tier == reputation.level)
                }
            }
            if let notice = ReputationText.capNotice(reputation) {
                Text(verbatim: notice)
                    .font(SQType.callout(.semibold))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(SQSpace.md)
                    .background(SQColor.chip, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                    .accessibilityIdentifier("reputation.capped")
            }
            if let next = reputation.next {
                VStack(alignment: .leading, spacing: SQSpace.xxs) {
                    Text(verbatim: ReputationText.nextTitle(next))
                        .font(SQType.callout(.bold))
                        .foregroundStyle(SQColor.label)
                    Text(verbatim: ReputationText.nextDetail(next))
                        .font(SQType.callout)
                        .foregroundStyle(SQColor.labelSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("reputation.next")
            }
            contributions
        }
    }

    /// Ce qui compte, encore en ligne : un retrait fait baisser le palier de lui-même.
    private var contributions: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text("Contributions comptées")
                .font(SQType.callout(.bold))
                .foregroundStyle(SQColor.label)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                let rows = ReputationText.contributionRows(reputation.counts)
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Rectangle().fill(SQColor.separator).frame(height: 1).accessibilityHidden(true) }
                    // Très grand texte : le nombre passe sous le libellé ; à côté, « Sites
                    // communautaires » se coupait au milieu du mot (IOS-108).
                    (dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xxs))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: SQSpace.sm))) {
                        Text(verbatim: row.label)
                            .font(SQType.callout)
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                        if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: SQSpace.sm) }
                        Text(verbatim: row.value.formatted())
                            .font(SQType.callout(.bold))
                            .monospacedDigit()
                            .foregroundStyle(SQColor.label)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, SQSpace.sm)
                    .accessibilityElement(children: .combine)
                }
            }
            .accessibilityIdentifier("reputation.contributions")
            Text("Pas de « j’aime » dans le calcul : seules comptent tes identifications, photos approuvées, pannes confirmées, bugs résolus et sites communautaires encore en ligne.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Un retrait ou une décision de modération retire la contribution du compte.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tierRow(_ tier: MessageRequestTier, current: Bool) -> some View {
        HStack(spacing: SQSpace.sm2) {
            Circle()
                .fill(current ? SQColor.accentInk : SQColor.separator)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(verbatim: ReputationText.tierLabel(tier))
                .font(current ? SQType.callout(.bold) : SQType.callout(.semibold))
                .foregroundStyle(current ? SQColor.accentInk : SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SQSpace.md)
        .padding(.vertical, SQSpace.sm2)
        .frame(minHeight: 44)
        .background(current ? SQColor.accentSoft : SQColor.chip.opacity(0.5),
                    in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityValue(current ? Text("Ton palier actuel") : Text(verbatim: ""))
        .accessibilityIdentifier("reputation.tier.\(tier.rawValue)")
    }
}

/// « Tes premiers jours » : les limites d'un nouveau compte, dites clairement, et ce qui les lève.
struct ReputationFirstDaysCard: View {
    let limits: MyReputation.NewAccount

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text("Tes premiers jours")
                .sqKicker()
                .padding(.leading, SQSpace.xs)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: SQSpace.md) {
                VStack(alignment: .leading, spacing: SQSpace.xxs) {
                    limitRow(Text("Publications aujourd’hui"), value: ReputationText.postsValue(limits))
                    if let lift = ReputationText.postsLift(limits) { hint(lift) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("reputation.firstDays.posts")
                VStack(alignment: .leading, spacing: SQSpace.xxs) {
                    limitRow(Text("Liens dans les messages"), value: ReputationText.linksValue(limits))
                    if !limits.linksAllowed {
                        hint(String(localized: "Contre le spam ; les photos d’antenne restent libres dès le premier jour."))
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("reputation.firstDays.links")
                Text("Identifie un site, confirme une panne ou fais approuver une photo : chaque contribution comptée relève ta limite de publications.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(SQSpace.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sqCardBackground()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func limitRow(_ label: Text, value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
                label.font(SQType.callout(.semibold)).foregroundStyle(SQColor.label)
                Spacer(minLength: SQSpace.sm)
                Text(verbatim: value).font(SQType.callout(.bold)).monospacedDigit().foregroundStyle(SQColor.label)
            }
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                label.font(SQType.callout(.semibold)).foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: value).font(SQType.callout(.bold)).monospacedDigit().foregroundStyle(SQColor.label)
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(verbatim: text)
            .font(SQType.caption)
            .foregroundStyle(SQColor.labelSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
