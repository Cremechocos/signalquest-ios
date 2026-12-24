import Foundation
import SwiftUI

/// Centralised formatters shared by the specialised social cards.
enum SignalFormatters {
    /// Débit selon la langue (« 64,0 Mbit/s », « 64.0 Mbps ») : le fil
    /// affichait « 64.0 Mbps » en français (TRX-24).
    static func speed(_ value: Double?) -> String {
        guard let value else { return "—" }
        return SQUnits.throughput(mbps: value)
    }

    static func ms(_ value: Double?) -> String {
        guard let value else { return "—" }
        return "\(Int(value.rounded())) ms"
    }

    static func dbm(_ value: Double?) -> String {
        guard let value else { return "—" }
        return "\(Int(value.rounded())) dBm"
    }

    static func db(_ value: Double?) -> String {
        guard let value else { return "—" }
        return "\(Int(value.rounded())) dB"
    }

    static func meters(_ value: Double?) -> String {
        guard let value else { return "—" }
        return SQUnits.distance(meters: value)
    }

    static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds > 0 else { return "—" }
        if seconds < 60 { return "\(Int(seconds)) s" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) min" }
        return String(format: "%d h %02d", minutes / 60, minutes % 60)
    }

    static func count(_ value: Int?) -> String {
        guard let value else { return "—" }
        // Abréviation selon la langue (« 1,2 k » en français, « 1.2K » en anglais).
        if value >= 1_000 { return value.formatted(.number.notation(.compactName)) }
        return "\(value)"
    }

    nonisolated private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    /// Jour seul du registre : lu à minuit UTC, il se dit en UTC (aux Antilles ou au Canada, le
    /// fuseau de l'appareil afficherait la veille).
    nonisolated private static let utcDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    nonisolated private static let dayTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    nonisolated(unsafe) private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    /// Une date renvoyée par l'API, rendue lisible.
    ///
    /// Le backend émet de l'ISO 8601 brut (`2026-05-11T12:46:37.220Z`) : affiché
    /// tel quel, c'est illisible, et le parser sans `.withFractionalSeconds`
    /// échoue silencieusement sur les millisecondes. `SQDateParsing.parse` couvre
    /// déjà toutes les formes reçues (ISO avec/sans fraction, local, jour seul).
    ///
    /// `relative` donne « il y a 3 jours » — juste pour une mesure récente, mais
    /// trompeur pour une date de mise en service qui remonte à des années : au
    /// delà d'un mois, on retombe sur la date absolue.
    static func date(_ value: String?, includingTime: Bool = false, relative: Bool = false) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard let date = SQDateParsing.parse(value) ?? spacedTimestamp(value) else { return value }
        if isDayOnly(value) {
            if relative, abs(date.timeIntervalSinceNow) < 30 * 24 * 60 * 60 {
                return relativeFormatter.localizedString(for: date, relativeTo: Date())
            }
            return utcDayFormatter.string(from: date)
        }
        return self.date(date, includingTime: includingTime, relative: relative)
    }

    /// « 2019-04-01 » : une date sans heure ni fuseau.
    static func isDayOnly(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Array(trimmed.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return false }
        return bytes.enumerated().allSatisfy { $0.offset == 4 || $0.offset == 7 || (48...57).contains($0.element) }
    }

    /// Horodatage PostgreSQL sans fuseau, à espace et jusqu'à 6 décimales (« 2026-11-12
    /// 15:15:26.732616 », `lastUpdated` d'un support ANFR) : le lecteur commun le refuse, et la
    /// fiche montrait la chaîne brute. Ramené à « 2026-11-12T15:15:26.732 », lu en UTC comme les
    /// autres dates sans fuseau. Affichage seulement : le décodage JSON ne change pas.
    static func spacedTimestamp(_ value: String) -> Date? {
        let parts = value.trimmingCharacters(in: .whitespaces).split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 10 else { return nil }
        var time = String(parts[1])
        if let dot = time.firstIndex(of: ".") {
            let fraction = String(time[time.index(after: dot)...])
            guard !fraction.isEmpty, fraction.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            time = String(time[..<dot]) + "." + String((fraction + "000").prefix(3))
        }
        return SQDateParsing.parse("\(parts[0])T\(time)")
    }

    /// Même rendu, pour les modèles qui décodent déjà une `Date` (tuiles carte)
    /// et n'ont donc pas de chaîne brute à reparser.
    static func date(_ date: Date, includingTime: Bool = false, relative: Bool = false) -> String {
        if relative, abs(date.timeIntervalSinceNow) < 30 * 24 * 60 * 60 {
            return relativeFormatter.localizedString(for: date, relativeTo: Date())
        }
        return includingTime ? dayTimeFormatter.string(from: date) : dayFormatter.string(from: date)
    }

    /// « 20 juil. », avec l'année hors année en cours (« 20 juil. 2025 ») : dans un
    /// historique, l'année ne doit pas se deviner (IOS-036).
    static func shortDay(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let text = calendar.isDate(date, equalTo: now, toGranularity: .year)
            ? date.formatted(.dateTime.day().month(.abbreviated))
            : date.formatted(.dateTime.day().month(.abbreviated).year())
        return firstOfMonth(text, day: calendar.component(.day, from: date))
    }

    /// « 1er décembre » en français : le format système écrit « 1 décembre ». Sans effet
    /// hors du français ou un autre jour que le 1er ; `locale` ne sert qu'aux tests.
    static func firstOfMonth(_ text: String, day: Int, locale: Locale = .current) -> String {
        guard day == 1, locale.language.languageCode?.identifier == "fr",
              let range = text.range(of: "(?<![0-9])1(?=[\\s\\x{00A0}\\x{202F}])", options: .regularExpression)
        else { return text }
        var result = text
        result.replaceSubrange(range, with: "1er")
        return result
    }

    /// Heure tronquée par le serveur (tuiles publiques, `timestampPrecision` "hour") :
    /// « 5 nov. 2026 vers 11 h », jamais « 11:00 ».
    static func dateAroundHour(_ date: Date) -> String {
        String(localized: "\(dayFormatter.string(from: date)) vers \(hourFormatter.string(from: date))")
    }

    /// Même heure tronquée, en relatif tant qu'elle est récente : « aujourd'hui vers 11 h »,
    /// « hier vers 23 h », puis « il y a 3 jours » ; au-delà d'un mois, `dateAroundHour`.
    /// Jamais « il y a 12 min » : la vraie heure peut être jusqu'à une heure plus tard.
    static func approximateDate(_ date: Date) -> String {
        let hour = hourFormatter.string(from: date)
        if Calendar.current.isDateInToday(date) { return String(localized: "aujourd’hui vers \(hour)") }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "hier vers \(hour)") }
        if abs(date.timeIntervalSinceNow) < 30 * 24 * 60 * 60 {
            return relativeFormatter.localizedString(for: date, relativeTo: Date())
        }
        return dateAroundHour(date)
    }

    nonisolated private static let hourFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("j")
        return formatter
    }()
}

/// Date et heure en toutes lettres : « 2 nov. 2026 à 00:36 », « 00:36 ».
///
/// Remplace `formatted(date:time: .shortened)`, qui donne « 0:36 » en
/// français sur iOS 27 ; `DateFormatter` garde les deux chiffres de l'heure,
/// comme la barre d'état.
extension Date {
    /// `locale` et `timeZone` ne servent qu'aux tests.
    func sqFormatted(date dateStyle: DateFormatter.Style, locale: Locale? = nil, timeZone: TimeZone? = nil) -> String {
        guard locale != nil || timeZone != nil else { return SQDateTimeFormatters.formatter(dateStyle).string(from: self) }
        let formatter = SQDateTimeFormatters.make(dateStyle)
        if let locale { formatter.locale = locale }
        if let timeZone { formatter.timeZone = timeZone }
        return formatter.string(from: self)
    }
}

private enum SQDateTimeFormatters {
    nonisolated private static let time = make(.none)
    nonisolated private static let short = make(.short)
    nonisolated private static let medium = make(.medium)
    nonisolated private static let long = make(.long)
    nonisolated private static let full = make(.full)

    static func formatter(_ dateStyle: DateFormatter.Style) -> DateFormatter {
        switch dateStyle {
        case .none: return time
        case .short: return short
        case .medium: return medium
        case .long: return long
        case .full: return full
        @unknown default: return medium
        }
    }

    static func make(_ dateStyle: DateFormatter.Style) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateStyle = dateStyle
        formatter.timeStyle = .short
        return formatter
    }
}

/// Date relative courte : « il y a 5 min », « il y a 3 j », puis « il y a 5 mois »
/// en toutes lettres — l'abréviation « m. » se lit minutes autant que mois.
struct SQRelativeDateFormatStyle: FormatStyle {
    var locale: Locale = .autoupdatingCurrent

    func format(_ value: Date) -> String {
        let style: Date.RelativeFormatStyle.UnitsStyle = abs(value.timeIntervalSinceNow) < 28 * 86_400 ? .abbreviated : .wide
        return Date.RelativeFormatStyle(presentation: .named, unitsStyle: style, locale: locale).format(value)
    }

    func locale(_ locale: Locale) -> SQRelativeDateFormatStyle {
        var copy = self
        copy.locale = locale
        return copy
    }
}

extension FormatStyle where Self == SQRelativeDateFormatStyle {
    static var sqRelative: SQRelativeDateFormatStyle { SQRelativeDateFormatStyle() }
}

/// A small accent palette indexed by network technology. Routed through the
/// editorial DA palette (`SQBrand.techColor`, web --color-5g/4g/3g/2g) so the
/// cards share the exact technology colours used elsewhere in the app.
enum TechAccent {
    static func color(for tech: String?) -> Color {
        guard let tech, !tech.isEmpty else { return SQColor.label }
        return SQBrand.techColor(tech)
    }

    /// Libellé court de techno pour une pastille (« 5G », « 4G », « Wi-Fi »), ou
    /// nil si la valeur du serveur est trop brute pour être affichée.
    static func shortLabel(for tech: String?) -> String? {
        guard let tech, !tech.isEmpty else { return nil }
        let upper = tech.uppercased()
        if upper.contains("5G") || upper.contains("NR") { return "5G" }
        if upper.contains("4G") || upper.contains("LTE") { return "4G" }
        if upper.contains("3G") || upper.contains("UMTS") { return "3G" }
        if upper.contains("2G") || upper.contains("GSM") { return "2G" }
        if upper.contains("WIFI") || upper.contains("WI-FI") { return "Wi-Fi" }
        return nil
    }
}

/// Tag de carte (DA Crème) : capsule teintée douce, libellé Figtree SemiBold
/// 11,5 pt en casse normale (« Speedtest », « Photo »). Ni bordure, ni
/// majuscules.
struct SQEditorialTag: View {
    private let label: Text
    let color: Color

    /// Littéral ou clé du catalogue : le libellé est localisé.
    init(text: LocalizedStringKey, color: Color = SQColor.labelSecondary) {
        self.label = Text(text)
        self.color = color
    }

    /// `String` à l'exécution (technologie, opérateur, nom de site du serveur) :
    /// affichée telle quelle, sans consulter le catalogue.
    @_disfavoredOverload
    init<S: StringProtocol>(text: S, color: Color = SQColor.labelSecondary) {
        self.label = Text(verbatim: String(text))
        self.color = color
    }

    var body: some View {
        label
            .font(SQType.caption(.semibold))
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SQSpace.sm2)
            .padding(.vertical, SQSpace.xs + 1)
            // La teinte reste portée par la capsule. Le texte utilise l'encre
            // sémantique : plusieurs couleurs opérateur/tech ne garantissent
            // pas 4,5:1 sur leur propre fond translucide.
            .foregroundStyle(SQColor.label)
            .background(color.opacity(0.13), in: Capsule(style: .continuous))
            .accessibilityIdentifier("feed.tag")
    }
}

/// Header shared by every card (avatar, name, place, kind badge).
/// `onAuthorTap` rend l'avatar + nom tappables (navigation vers le profil).
struct CardHeader: View {
    let author: SocialFeedAuthor
    let place: String?
    let createdAt: Date?
    /// `nil` pour un post simple : un badge « Post » sur chaque carte
    /// n'apprenait rien (UI-08).
    let kindBadge: String?
    let kindColor: Color
    var onAuthorTap: (() -> Void)? = nil
    /// Publication épinglée sur le profil de son auteur : une pastille le dit.
    var isPinned: Bool = false
    /// Texte modifié par l'auteur (`editedAt`, D-5) : « modifié » à côté de l'heure.
    var isEdited: Bool = false
    /// Lieu masqué aux autres (`locationPrecision: none`) : l'auteur le voit, avec la précision.
    var placeOnlyForMe: Bool = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.feedCardMenu) private var menu
    @Environment(\.feedCardShowsAuthor) private var showsAuthor
    @Environment(\.feedCardExactTime) private var exactTime
    @Environment(\.feedCardSpotlightPostId) private var spotlightPostId
    @Environment(\.feedCardRepost) private var repost

    /// Marge intérieure commune aux cartes du fil (`.padding(SQSpace.lg)`) : le bandeau la
    /// traverse pour toucher les bords de la carte.
    private static let cardPadding = SQSpace.lg
    private static let bannerHeight: CGFloat = 36
    @Environment(\.feedHasCover) private var covered
    @Environment(\.feedOnImage) private var onImage

    /// Mise en valeur de l'auteur, dans le fil seulement.
    private var spotlight: ProfileSpotlight? {
        spotlightPostId == nil || !showsAuthor ? nil : author.spotlight
    }

    var body: some View {
        if !covered { content }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            // La série du profil décrit plusieurs tests. Sur une publication, seul
            // le test joint peut porter une courbe. Conserver la photo de profil
            // personnalisée sur les cartes qui n’ont pas déjà une photo en fond.
            if let spotlight, case .photo = spotlight.banner, !onImage {
                spotlightBanner(spotlight)
            }
            // Repartage (social-quotes r3 §B-2) : qui a fait remonter la carte d'origine.
            if let repost { FeedRepostLine(repost: repost) }
            if isPinned { pinnedTag }
            headerRow
        }
    }

    /// Bandeau de 36 pt en haut de la carte, au-dessus de l'en-tête : il ne touche ni le texte
    /// ni les résultats. Coins hauts de la carte ; le bas est coupé net.
    private func spotlightBanner(_ spotlight: ProfileSpotlight) -> some View {
        let radius = SQRadius.xl
        return SQSpotlightBanner(spotlight: spotlight)
            .frame(height: Self.bannerHeight)
            .mask(alignment: .top) {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .frame(height: Self.bannerHeight + radius)
            }
            .padding(.horizontal, -Self.cardPadding)
            .padding(.top, -Self.cardPadding)
            .padding(.bottom, SQSpace.sm)
    }

    private var pinnedTag: some View {
        Label("Épinglé", systemImage: "pin.fill")
            .font(SQType.caption(.semibold))
            .foregroundStyle(SQColor.chipInk)
            .padding(.horizontal, SQSpace.sm2)
            .padding(.vertical, SQSpace.xs)
            .sqGlassFill(SQColor.chip, in: Capsule(style: .continuous), interactive: false)
            .accessibilityIdentifier("feed.pinned")
    }

    private var headerRow: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    HStack(alignment: .top) {
                        authorContent.frame(maxWidth: .infinity, alignment: .leading)
                        menuButton
                    }
                    if let kindBadge {
                        SQEditorialTag(text: LocalizedStringKey(kindBadge), color: kindColor)
                    }
                }
            } else if let kindBadge {
                // La pastille passe sous l'auteur plutôt que de repousser l'heure
                // sur une troisième ligne (lot F, F-22).
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: SQSpace.sm) {
                        authorContent
                        Spacer(minLength: SQSpace.xs)
                        SQEditorialTag(text: LocalizedStringKey(kindBadge), color: kindColor)
                        menuButton
                    }
                    VStack(alignment: .leading, spacing: SQSpace.sm) {
                        HStack(alignment: .top) {
                            authorContent
                            Spacer(minLength: 0)
                            menuButton
                        }
                        SQEditorialTag(text: LocalizedStringKey(kindBadge), color: kindColor)
                    }
                }
            } else {
                HStack(spacing: SQSpace.sm) {
                    authorContent.frame(maxWidth: .infinity, alignment: .leading)
                    menuButton
                }
            }
        }
    }

    /// ⋯ visible : le même menu que l'appui long, qu'on ne trouvait pas.
    @ViewBuilder
    private var menuButton: some View {
        if let menu {
            SQMenu("Publication") {
                menu
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(onImage ? SQColor.onGlass : SQColor.labelSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Plus d’actions")
            // VoiceOver trouve ces choix parmi les actions de la carte, après
            // les siennes (CardActionsBar) : un ⋯ en tête les faisait passer
            // avant « J’aime » (F-50).
            .accessibilityHidden(true)
            .accessibilityIdentifier("feed.card.menu")
            .padding(.trailing, -SQSpace.sm2)
            .padding(.vertical, -SQSpace.sm)
        }
    }

    /// Un geste plutôt qu'un bouton : dans une carte, VoiceOver change un bouton
    /// imbriqué en action et tait son texte. La carte disait « Speedtest » sans
    /// son auteur ni son heure (lot F, F-47) ; le profil reste une action nommée.
    @ViewBuilder
    private var authorContent: some View {
            if !showsAuthor {
                // Le lieu et l'heure seuls ; VoiceOver garde le nom en tête,
                // comme sur toute autre carte.
                metadata
                    .font(SQType.caption)
                    .foregroundStyle(onImage ? SQColor.onGlass : SQColor.labelSecondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: spokenAuthorLine))
            } else if let onAuthorTap {
                authorBlock
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        Haptics.light()
                        onAuthorTap()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAction(named: Text(SQElision.apply(String(localized: "Voir le profil de \(author.displayName)"), name: author.displayName))) { onAuthorTap() }
            } else {
                authorBlock
                    .accessibilityElement(children: .combine)
            }
    }

    /// Dans un fil chronologique, le séparateur de jour dit déjà le jour : au-delà de 24 h,
    /// l'heure exacte (« 21:40 ») remplace « il y a 2 j » (plan Fil Communauté, C8).
    nonisolated static func timeLabel(exact: Bool, now: Date = Date()) -> (Date) -> String {
        { date in
            exact && now.timeIntervalSince(date) >= 86_400
                // Même format que la liste Messages (« 09:00 » en français).
                ? date.formatted(.dateTime.hour().minute())
                : date.formatted(.sqRelative)
        }
    }

    /// Carte de repartage : le séparateur de jour suit la date du repartage ; l'heure seule du post
    /// (« 02:40 ») s'y lirait comme celle de ce jour-là. Elle garde l'heure relative (IOS-105).
    private var showsExactTime: Bool { exactTime && repost == nil }

    private var spokenAuthorLine: String {
        [author.displayName,
         place.map { placeOnlyForMe ? String(localized: "\($0), visible de toi seul") : $0 },
         createdAt.map(Self.timeLabel(exact: showsExactTime)),
         isEdited ? String(localized: "modifié") : nil]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    private var authorBlock: some View {
        HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: SQSpace.sm2) {
            SQAvatar(url: author.avatarUrl, name: author.displayName, size: 38)
                .overlay {
                    // Premium mis en valeur : l'anneau de SON encre, dessiné hors du cadre pour
                    // ne rien décaler.
                    if let spotlight {
                        SQAvatarShape(inset: -4).strokeBorder(spotlight.accent.ink, lineWidth: 2.5)
                    }
                }
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                HStack(spacing: 5) {
                    Text(author.displayName)
                        .font(SQType.rowTitle)
                        .foregroundStyle(onImage ? SQColor.onGlass : SQColor.label)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    // Badges accolés au nom, comme sur le web et Android.
                    SQUserBadges(badges: author.badges,
                                 premiumArcAnimationKey: spotlight == nil ? nil : spotlightPostId)
                }
                metadata
                    .font(SQType.caption)
                    .foregroundStyle(onImage ? SQColor.onGlass : SQColor.labelSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Lieu et date restent deux informations distinctes. La version
    /// précédente ajoutait des pictogrammes sans action, ce qui formait une
    /// ligne dense et mal alignée. Le texte suffit et se replie proprement.
    private var metadata: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                metadataItems(includeSeparator: true)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 3) { metadataItems() }
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feed.metadata")
    }

    @ViewBuilder
    private func metadataItems(includeSeparator: Bool = false) -> some View {
        if let place {
            Group {
                if placeOnlyForMe {
                    Text("\(place), visible de toi seul")
                } else {
                    Text(place)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("feed.metadata.place")
        }
        if let createdAt {
            if includeSeparator, place != nil {
                Text("·")
                    .accessibilityHidden(true)
                    .accessibilityIdentifier("feed.metadata.separator")
            }
            Text(verbatim: Self.timeLabel(exact: showsExactTime)(createdAt))
                .sqSingleLine()
                .accessibilityIdentifier("feed.metadata.date")
            if isEdited {
                if includeSeparator {
                    Text("·").accessibilityHidden(true)
                }
                Text("modifié")
                    .sqSingleLine()
                    .accessibilityIdentifier("feed.metadata.edited")
            }
        }
    }
}

extension UnifiedSocialFeedItem {
    /// L'utilisateur a-t-il déjà réagi avec CET emoji ? Le ❤️ retombe sur `likedByMe`
    /// quand la liste de réactions ne le porte pas.
    func hasReacted(with emoji: String) -> Bool {
        if let reacted = reactions.first(where: { $0.emoji == emoji })?.reactedByMe { return reacted }
        return emoji == "❤️" && likedByMe
    }

    /// Texte sous l'en-tête d'une carte. Celui qu'écrit le serveur pour un
    /// speedtest, une identification ou une session répète la fiche (« a partagé
    /// un speedtest », « Session de couverture terminée : 3.42 km… ») : il n'est
    /// pas affiché (lot F, F-16 à F-19). La légende d'une photo, écrite par son
    /// auteur, reste ; seuls les textes par défaut du serveur sont retirés.
    var cardText: String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard generated == true else { return trimmed }
        switch kind.lowercased() {
        // Un test d'expérience compose sa ligne depuis ses valeurs : le texte du
        // serveur n'est qu'un repli français pour les anciennes versions.
        case "speedtest", "validation", "coverage", "session", "drive_test", "experience": return nil
        case "photo", "antenna_photo":
            return Self.serverPhotoTexts.contains { trimmed.hasPrefix($0) } ? nil : trimmed
        // « A évalué ce signal · ★★★★ » : les étoiles sont déjà sur la carte.
        case "rating": return trimmed.hasPrefix("A évalué ce signal") ? nil : trimmed
        // La phrase du serveur dans la langue de l'app quand sa clé est connue (F8).
        default: return feedText ?? trimmed
        }
    }

    /// Textes par défaut d'un post photo (`photo-post.ts`, `materialize.ts`).
    private static let serverPhotoTexts = [
        "a partagé une photo terrain", "Photo terrain du site ", "Photo terrain partagée sur SignalQuest",
        "Photo partagée sur SignalQuest", "Photo uploadée pour le site", "Photo approuvée", "Photo terrain ajoutée pour « ",
    ]
}

/// Tuiles de mesure d'une carte du fil : sur une rangée quand la plus large y
/// tient sur une ligne, sinon deux par rangée, sinon une. Plus de « Distanc/e »
/// ni de « 3,4 / km » coupés, et les tuiles d'une rangée ont la même hauteur
/// (lot F, F-20, F-21, F-25).
struct FeedMetricGrid: View {
    struct Metric: Equatable {
        let label: String
        let value: String
        var highlight = false
    }

    let metrics: [Metric]

    var body: some View {
        FeedMetricLayout(spacing: SQSpace.sm) {
            ForEach(metrics, id: \.label) { metric in
                SQMetricTile(
                    label: metric.label, value: metric.value, highlight: metric.highlight,
                    fillsHeight: true, valueLineLimit: 3, identifierPrefix: "feed.metric"
                )
                .feedTileSpeech(label: metric.label, value: metric.value)
            }
        }
    }
}

extension View {
    /// « Distance : 3,4 km » d'un seul énoncé. Lue dans une carte, une tuile
    /// libellé + valeur se séparait : les libellés d'abord, toutes les valeurs à
    /// la fin (« Distance, Durée… 3,4 km, 21 min ») (lot F, F-49).
    func feedTileSpeech(label: String, value: String) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(LocalizedStringKey(label)) + Text(verbatim: " : \(value)"))
    }
}

/// Colonnes de largeur égale : une rangée ne partage pas sa largeur selon le
/// contenu, c'est donc la tuile la plus large qui décide du nombre de colonnes.
private struct FeedMetricLayout: Layout {
    var spacing: CGFloat

    private func columns(for width: CGFloat, subviews: Subviews) -> Int {
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        for columns in [subviews.count, 2] where columns >= 2 && columns <= subviews.count {
            if CGFloat(columns) * widest + CGFloat(columns - 1) * spacing <= width { return columns }
        }
        return 1
    }

    private func rows(width: CGFloat, columns: Int, subviews: Subviews) -> (columnWidth: CGFloat, heights: [CGFloat]) {
        let columnWidth = (width - CGFloat(columns - 1) * spacing) / CGFloat(columns)
        let heights = stride(from: 0, to: subviews.count, by: columns).map { start in
            subviews[start..<min(start + columns, subviews.count)]
                .map { $0.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height }
                .max() ?? 0
        }
        return (columnWidth, heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        guard let width = proposal.width, width.isFinite else {
            // Taille idéale : une rangée de tuiles aussi larges que la plus large.
            let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
            let widest = sizes.map(\.width).max() ?? 0
            return CGSize(
                width: CGFloat(sizes.count) * widest + CGFloat(sizes.count - 1) * spacing,
                height: sizes.map(\.height).max() ?? 0
            )
        }
        let layout = rows(width: width, columns: columns(for: width, subviews: subviews), subviews: subviews)
        return CGSize(width: width, height: layout.heights.reduce(0, +) + CGFloat(layout.heights.count - 1) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = columns(for: bounds.width, subviews: subviews)
        let layout = rows(width: bounds.width, columns: columns, subviews: subviews)
        var y = bounds.minY
        for (row, height) in layout.heights.enumerated() {
            // Une tuile seule sur la dernière ligne prend toute la largeur plutôt
            // que d'en laisser la moitié vide (cinq valeurs d'un test d'expérience).
            let isLoneTile = row * columns + 1 == subviews.count
            for column in 0..<columns where row * columns + column < subviews.count {
                subviews[row * columns + column].place(
                    at: CGPoint(x: bounds.minX + CGFloat(column) * (layout.columnWidth + spacing), y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: isLoneTile ? bounds.width : layout.columnWidth, height: height)
                )
            }
            y += height + spacing
        }
    }
}

/// Bottom toolbar with the reaction / repost / comment / share controls.
struct CardActionsBar: View {
    let item: UnifiedSocialFeedItem
    var onLike: () -> Void
    var onRepost: () -> Void
    var onComment: () -> Void
    var onFavorite: () -> Void
    var onShare: () -> Void
    /// Réaction emoji via l'appui long sur ❤️ (REACT-FEAT-01). Repli sur onLike.
    var onReact: ((String) -> Void)? = nil

    @Environment(\.feedCardMenu) private var menu

    @Environment(\.feedHasCover) private var covered
    @Environment(\.feedOnImage) private var onImage
    @Environment(\.feedImmersive) private var immersive

    @Environment(\.feedQuoteAction) private var quote

    private var ink: Color { onImage ? SQColor.onGlass : SQColor.chipInk }

    var body: some View {
        if !covered { controls }
    }

    private var controls: some View {
        // J'aime, Commenter, Repartager à gauche ; Enregistrer et Partager à
        // droite. Plus de fond gris : la carte suffit à les regrouper. Quand
        // tout ne tient pas sur une ligne (très grand texte), les deux groupes
        // passent sur deux rangées plutôt que de couper les compteurs (F-24).
        ViewThatFits(in: .horizontal) {
            HStack(spacing: SQSpace.xs) {
                leadingActions
                Spacer(minLength: 0)
                trailingActions
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: SQSpace.xs) { leadingActions }
                HStack(spacing: SQSpace.xs) {
                    Spacer(minLength: 0)
                    trailingActions
                }
            }
        }
        .padding(.horizontal, -SQSpace.sm)
        .padding(.vertical, -SQSpace.xs)
        .buttonStyle(SQPressButtonStyle())
        .font(SQType.subhead(.semibold))
        .sqAnimation(SQMotion.snappy, value: reactionCount)
        .sqAnimation(SQMotion.standard, value: item.repostedByMe)
        // VoiceOver lit la carte d'un bloc : la barre y ajoute ses compteurs en
        // mots (« 4 réactions, 2 commentaires », pas « 4, 🔥 4, 2 ») et ses
        // actions dans l'ordre d'usage, puis celles du menu ⋯ : plus de
        // Signaler en tête ni de J'aime en 9e (lot F, F-49, F-50).
        .accessibilityElement(children: immersive ? .contain : .ignore)
        .accessibilityLabel("Actions de la publication")
        .accessibilityValue(Text(verbatim: spokenCounts))
        // Déclarées À REBOURS : mesuré à la sonde, SwiftUI expose ces actions dans
        // l'ordre inverse de leur déclaration (pas l'intérieur d'un ForEach).
        // VoiceOver propose donc J'aime, Commenter, Repartager, Enregistrer,
        // Partager, les réactions, puis le menu.
        .accessibilityActions {
            let like: LocalizedStringKey = item.likedByMe ? "Ne plus aimer" : "J’aime"
            let repost: LocalizedStringKey = item.repostedByMe ? "Annuler le repartage" : "Repartager"
            let favorite: LocalizedStringKey = item.favoritedByMe ? "Retirer des enregistrées" : "Enregistrer la publication"
            if let menu { menu }
            // Le sélecteur d'emojis s'ouvre à l'appui long, introuvable au
            // lecteur d'écran : chaque réaction est une action nommée.
            if let onReact {
                // À rebours aussi : sur cette énumération, la sonde les lisait inversées.
                ForEach(Array(FeedReaction.allCases.dropFirst().reversed()), id: \.self) { reaction in
                    Button(String(localized: "Réagir : \(reaction.name)")) { onReact(reaction.rawValue) }
                }
            }
            if item.offersFeedShare { Button("Partager", action: onShare) }
            Button(favorite, action: onFavorite)
            if item.allowsRepost { Button(repost, action: onRepost) }
            Button("Commenter", action: onComment)
            Button(like, action: onLike)
        }
    }

    /// « 4 réactions (Génial 3), 2 commentaires, 1 repartage » ; rien sans activité.
    private var spokenCounts: String {
        var parts: [String] = []
        if reactionCount > 0 {
            let others = item.reactions
                .filter { $0.count > 0 && FeedReaction(emoji: $0.emoji) != .like }
                .sorted { $0.count > $1.count }
                .map { "\(FeedReaction.name(for: $0.emoji)) \($0.count)" }
            let total = String(localized: "\(reactionCount) réactions")
            parts.append(others.isEmpty ? total : "\(total) (\(others.joined(separator: ", ")))")
        }
        if item.commentsCount > 0 { parts.append(String(localized: "\(item.commentsCount) commentaires")) }
        if item.repostsCount > 0 { parts.append(String(localized: "\(item.repostsCount) repartages")) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var leadingActions: some View {
        likeButton
        actionButton(
            count: item.commentsCount,
            systemImage: "bubble.right",
            label: "Commenter",
            action: onComment
        )
        .accessibilityIdentifier("feed.action.comment.\(item.id)")
        // « arrow.2.squarepath.circle.fill » n'existe pas dans SF Symbols : repartagé, l'icône
        // disparaissait et seul le compteur vert restait. Même glyphe, en gras et en vert, pour
        // que l'état ne se lise pas qu'à la couleur.
        // social-quotes r3 §C : `canRepost` du serveur ; jamais sur un speedtest ni une panne.
        if item.allowsRepost {
            actionButton(
                count: item.repostsCount,
                systemImage: "arrow.2.squarepath",
                tint: item.repostedByMe ? SQColor.success : ink,
                label: "Repartager",
                action: onRepost
            )
            .accessibilityIdentifier("feed.action.repost.\(item.id)")
            .fontWeight(item.repostedByMe ? .bold : nil)
            .background {
                if item.repostedByMe {
                    Capsule().fill(SQColor.success.opacity(0.13)).padding(.vertical, SQSpace.xs)
                }
            }
            .sqLikePop(trigger: item.repostedByMe)
            .contextMenu {
                Button(action: onRepost) {
                    Label(item.repostedByMe ? "Annuler le repartage" : "Repartager", systemImage: "arrow.2.squarepath")
                }
                if let quote, item.allowsQuote {
                    Button(action: quote) { Label("Citer", systemImage: "quote.opening") }
                        .accessibilityIdentifier("feed.repost.quote")
                }
            }
            .accessibilityLabel(item.repostedByMe ? "Annuler le repartage" : "Repartager")
            .accessibilityAddTraits(item.repostedByMe ? .isSelected : [])
        }
    }

    @ViewBuilder
    private var trailingActions: some View {
        // Même ordre dans le fil et dans la publication ouverte : Partager, puis Enregistrer.
        if item.offersFeedShare { shareButton }
        Button(action: onFavorite) {
            Image(systemName: item.favoritedByMe ? "bookmark.fill" : "bookmark")
                .foregroundStyle(item.favoritedByMe ? SQColor.accentInk : ink)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(item.favoritedByMe ? "Retirer des enregistrées" : "Enregistrer la publication")
        .accessibilityAddTraits(item.favoritedByMe ? .isSelected : [])
        .sqLikePop(trigger: item.favoritedByMe)
        .accessibilityIdentifier("feed.action.favorite.\(item.id)")
    }

    private var shareButton: some View {
        Button(action: onShare) {
            Image(systemName: "paperplane")
                .foregroundStyle(ink)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Partager")
        .accessibilityIdentifier("feed.action.share.\(item.id)")
    }

    /// Bouton ❤️ : tap = like ; appui long = les six réactions.
    /// Un vrai bouton, pas un geste de toucher : Contrôle de sélection et le clavier
    /// (Accès complet au clavier) l'atteignent aussi (COM-10).
    private var likeButton: some View {
        Button(action: onLike) { likeLabel }
            .buttonStyle(.plain)
            .accessibilityLabel(item.likedByMe ? "Ne plus aimer" : "J’aime")
            .accessibilityIdentifier("feed.action.like.\(item.id)")
            .accessibilityValue(Text(verbatim: reactionCount.formatted()))
            .accessibilityAddTraits(item.likedByMe ? .isSelected : [])
            // Un menu propre au ❤️ : l'appui long de la carte ouvre son propre menu
            // contextuel, qui prenait le pas sur l'ancien sélecteur flottant, jamais
            // affiché dans le fil. Le menu le plus proche du doigt l'emporte.
            .contextMenu { reactionMenu }
    }

    private var likeLabel: some View {
        HStack(spacing: 5) {
            Image(systemName: item.likedByMe ? "heart.fill" : "heart")
            if reactionCount > 0 {
                Text(SignalFormatters.count(reactionCount))
                    .contentTransition(.numericText())
                    .accessibilityIdentifier("feed.action.count")
            }
            // Les autres réactions posées sur la publication, du plus fréquent au
            // moins fréquent : le total seul cachait les réactions non ❤️. Des
            // symboles SF, pas les emojis stockés (Halo, F-27).
            if !topOtherSymbols.isEmpty {
                HStack(spacing: 2) {
                    ForEach(topOtherSymbols, id: \.self) { Image(systemName: $0) }
                }
                .font(SQType.caption)
                .accessibilityIdentifier("feed.action.emojis")
            }
        }
        .foregroundStyle(item.likedByMe ? SQColor.like : (reactedByMe ? SQColor.accentInk : ink))
        .sqLikePop(trigger: item.likedByMe)
        .padding(.horizontal, SQSpace.sm)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }

    /// Rangée de symboles sous iOS 17 ; liste de libellés avant.
    @ViewBuilder
    private var reactionMenu: some View {
        let react = onReact ?? { _ in onLike() }
        if #available(iOS 17.0, *) {
            ControlGroup {
                ForEach(FeedReaction.allCases, id: \.self) { reaction in
                    Button { react(reaction.rawValue) } label: { Label(reaction.name, systemImage: reaction.symbol) }
                }
            }
            .controlGroupStyle(.palette)
            // Une palette reste ouverte après un choix par défaut.
            .menuActionDismissBehavior(.enabled)
        } else {
            ForEach(FeedReaction.allCases, id: \.self) { reaction in
                Button { react(reaction.rawValue) } label: { Label(reaction.name, systemImage: reaction.symbol) }
            }
        }
    }

    /// Réaction quelconque posée par l'utilisateur (❤️ ou un autre emoji).
    private var reactedByMe: Bool {
        item.likedByMe || item.reactions.contains { $0.reactedByMe == true }
    }

    private var topOtherSymbols: [String] {
        var symbols: [String] = []
        for reaction in item.reactions.filter({ $0.count > 0 && FeedReaction(emoji: $0.emoji) != .like }).sorted(by: { $0.count > $1.count }) {
            let symbol = FeedReaction.symbol(for: reaction.emoji)
            if !symbols.contains(symbol) { symbols.append(symbol) }
        }
        return Array(symbols.prefix(3))
    }

    private var reactionCount: Int { item.reactions.reduce(0) { $0 + $1.count } }

    private func actionButton(count: Int, systemImage: String, tint: Color? = nil, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                if count > 0 {
                    Text(SignalFormatters.count(count))
                        .contentTransition(.numericText())
                        .accessibilityIdentifier("feed.action.count")
                }
            }
            .foregroundStyle(tint ?? ink)
            .padding(.horizontal, SQSpace.sm)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(LocalizedStringKey(label))
        .accessibilityValue(count > 0 ? "\(count)" : "")
    }
}

// MARK: - Contexte posé par l'écran du fil

private struct FeedCardExactTimeKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}

private struct FeedCardShowsAuthorKey: EnvironmentKey {
    static var defaultValue: Bool { true }
}

private struct FeedCardSpotlightPostIdKey: EnvironmentKey {
    static var defaultValue: String? { nil }
}

private struct FeedCardMenuKey: EnvironmentKey {
    static var defaultValue: AnyView? { nil }
}

private struct FeedHashtagActionKey: EnvironmentKey {
    static var defaultValue: ((String) -> Void)? { nil }
}

private struct SignedInUserKey: EnvironmentKey {
    static var defaultValue: AuthUser? { nil }
}

extension EnvironmentValues {
    /// Contenu du menu ⋯ des cartes. Seul l'écran qui le pose sait quelles
    /// actions offrir ; ailleurs, la carte n'affiche pas de ⋯.
    var feedCardMenu: AnyView? {
        get { self[FeedCardMenuKey.self] }
        set { self[FeedCardMenuKey.self] = newValue }
    }

    /// Faux sur le profil d'un membre : son nom et son avatar en tête de
    /// chaque carte ne disaient rien de plus que la page (lot F, F-35).
    /// Fil chronologique (Suivis, ou un onglet réglé sur Récent) : heure exacte au-delà de 24 h.
    var feedCardExactTime: Bool {
        get { self[FeedCardExactTimeKey.self] }
        set { self[FeedCardExactTimeKey.self] = newValue }
    }

    var feedCardShowsAuthor: Bool {
        get { self[FeedCardShowsAuthorKey.self] }
        set { self[FeedCardShowsAuthorKey.self] = newValue }
    }

    /// Identifiant de la publication quand la carte est dans le fil : seul le fil montre la
    /// couleur et l’arc du badge Premium, ainsi que la bannière photo hors couverture.
    var feedCardSpotlightPostId: String? {
        get { self[FeedCardSpotlightPostIdKey.self] }
        set { self[FeedCardSpotlightPostIdKey.self] = newValue }
    }

    /// Filtre le fil sur un hashtag touché dans une carte. Sans action, les
    /// hashtags restent du texte.
    var feedHashtagAction: ((String) -> Void)? {
        get { self[FeedHashtagActionKey.self] }
        set { self[FeedHashtagActionKey.self] = newValue }
    }

    /// Compte connecté, posé à la racine. Une feuille qui n'en montre que
    /// l'avatar le lit ici : sans session injectée (rendu isolé, invité),
    /// elle reçoit `nil` au lieu de s'arrêter.
    var signedInUser: AuthUser? {
        get { self[SignedInUserKey.self] }
        set { self[SignedInUserKey.self] = newValue }
    }
}

/// Hashtags d'une publication, touchables quand l'écran sait filtrer.
struct CardHashtags: View {
    let tags: [String]
    @Environment(\.feedHashtagAction) private var onTap

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: SQSpace.xs) {
                ForEach(tags, id: \.self) { tag in
                    if let onTap {
                        Button {
                            onTap(tag)
                        } label: {
                            label(tag)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Filtre le fil sur ce hashtag")
                        .accessibilityIdentifier("feed.hashtag.\(tag)")
                    } else {
                        label(tag)
                    }
                }
            }
        }
        .padding(.vertical, onTap == nil ? 0 : -SQSpace.sm2)
    }

    private func label(_ tag: String) -> some View {
        Text(verbatim: "#\(tag)")
            .font(SQType.subhead(.semibold))
            .foregroundStyle(SQColor.accentInk)
            .padding(.trailing, SQSpace.xs)
    }
}

/// Bloc de mesure d'un speedtest : grand débit de réception, puis envoi,
/// latence, opérateur et technologie sur une ligne.
struct FeedMeasureBlock: View {
    private let download: Double?
    private let upload: Double?
    private let ping: Double?
    private let operatorAndTech: String?
    /// SIM d'origine, montrée seulement quand elle voyage.
    private let roamingSim: String?

    init(signal: SocialSignalSummary?) {
        download = signal?.downloadMbps
        upload = signal?.uploadMbps
        ping = signal?.pingMs
        operatorAndTech = Self.networkLabel(operator: signal?.servingOperator ?? signal?.operator, technology: signal?.technology)
        roamingSim = signal?.isRoaming == true ? signal?.simOperator : nil
    }

    /// Speedtest joint au compositeur : même bloc que dans le fil.
    init(speedtest: SocialShareableSpeedtest) {
        download = speedtest.averageSpeed ?? speedtest.downloadSpeed
        upload = speedtest.uploadSpeed
        ping = speedtest.ping
        let parts = [SpeedtestAccountHistory.operatorLabel(display: speedtest.operatorDisplay, raw: speedtest.mobileOperator), speedtest.networkType].compactMap { $0 }
        operatorAndTech = parts.isEmpty ? nil : parts.joined(separator: " ")
        roamingSim = nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            // Surtitre à l'encre forte : le gris secondaire de `sqKicker` manque
            // de contraste en 11 pt sur la tuile.
            Text("Speedtest · réception")
                .font(SQFont.body(11, .bold, relativeTo: .caption2))
                .tracking(11 * 0.18)
                .textCase(.uppercase)
                .foregroundStyle(SQColor.ink2)
                .accessibilityIdentifier("feed.measure.kicker")
            if let measured = measuredDownload {
                HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
                    Text(verbatim: SQUnits.throughputValue(mbps: measured))
                        .font(SQFont.display(26, .heavy, relativeTo: .title))
                        .monospacedDigit()
                        .foregroundStyle(SQColor.label)
                    Text(verbatim: SQUnits.throughputUnit(mbps: measured))
                        .font(SQType.subhead(.bold))
                        .foregroundStyle(SQColor.labelSecondary)
                }
            } else {
                // Anciens posts dont le speedtest a disparu : pas de « — Mb/s » (F-12).
                Text("Résultat indisponible")
                    .font(SQType.subhead(.bold))
                    .foregroundStyle(SQColor.ink2)
            }
            if !details.isEmpty {
                Text(verbatim: details)
                    .font(SQType.subhead)
                    .monospacedDigit()
                    .foregroundStyle(SQColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("feed.measure.details")
            }
        }
        .padding(.horizontal, SQSpace.md2)
        .padding(.vertical, SQSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Speedtest"))
        .accessibilityValue(Text(spoken))
        .accessibilityIdentifier("feed.speedtest.measure")
    }

    /// « Orange France 4G LTE » en mobile ; « Wi-Fi (Free) » en Wi-Fi, où le nom est
    /// celui du fournisseur d'accès et jamais un opérateur mobile (revue q34, constat 1).
    static func networkLabel(operator rawOperator: String?, technology: String?) -> String? {
        let trimmed = rawOperator?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed?.isEmpty == false ? trimmed : nil
        if TechAccent.shortLabel(for: technology) == "Wi-Fi" {
            return name.map { "Wi-Fi (\($0))" } ?? "Wi-Fi"
        }
        let parts = [name.map { SQBrand.operatorName($0) ?? $0 }, technology].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Débit de réception réellement mesuré ; zéro ou absent ne s'affiche pas.
    private var measuredDownload: Double? {
        guard let download, download > 0 else { return nil }
        return download
    }

    /// « ↑ 64 Mbit/s · 18 ms · SFR 5G », plus la SIM quand elle voyage.
    private var details: String {
        var parts: [String] = []
        if let upload { parts.append("↑ " + SignalFormatters.speed(upload)) }
        if let ping { parts.append(SignalFormatters.ms(ping)) }
        if let operatorAndTech { parts.append(operatorAndTech) }
        if let roamingSim {
            parts.append(String(localized: "SIM \(roamingSim)"))
        }
        return parts.joined(separator: " · ")
    }

    private var spoken: String {
        var parts = [measuredDownload.map { String(localized: "réception \(SignalFormatters.speed($0))") }
            ?? String(localized: "Résultat indisponible")]
        if let upload { parts.append(String(localized: "envoi \(SignalFormatters.speed(upload))")) }
        if let ping { parts.append(String(localized: "latence \(SignalFormatters.ms(ping))")) }
        if let operatorAndTech { parts.append(operatorAndTech) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Editorial card surface

extension View {
    /// Surface de carte douce (DA « Crème & Terre cuite ») : la carte partagée
    /// (`sqCardBackground`, TRX-11), rayon 22, ombre carte chaude, et le
    /// liseré qui la détache du fond en noir intense (OLED). Passe
    /// `clip = true` pour rogner un média plein cadre (PhotoCard).
    func sqSoftCard(clip: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous)
        return self
            .modifier(ConditionalClip(shape: shape, clip: clip))
            .sqCardBackground(cornerRadius: SQRadius.xl)
    }

    /// Alias historique : les ~15 appels existants passent sur la carte douce.
    func sqEditorialCard(clip: Bool = false) -> some View {
        sqSoftCard(clip: clip)
    }
}

private struct ConditionalClip: ViewModifier {
    let shape: RoundedRectangle
    let clip: Bool
    func body(content: Content) -> some View {
        if clip {
            content.clipShape(shape)
        } else {
            content
        }
    }
}
