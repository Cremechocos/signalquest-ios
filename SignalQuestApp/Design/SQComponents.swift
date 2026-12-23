import SwiftUI
import MapKit
import UIKit

/// Libellé visuel persistant ; le champ conserve son propre nom VoiceOver.
struct SQFormFieldLabel: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title)
            .font(SQFont.body(14, .bold, relativeTo: .subheadline))
            .foregroundStyle(SQColor.label)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
    }
}

enum SQFormPrompt {
    static func text(_ title: LocalizedStringKey) -> Text {
        Text(title).foregroundColor(SQColor.labelSecondary)
    }
}

struct TechBadge: View {
    let text: String
    var color: Color = SQColor.ink2

    var body: some View {
        Text(text)
            .font(SQFont.body(12, .semibold))
            .padding(.horizontal, SQSpace.sm2)
            .padding(.vertical, SQSpace.xs2)
            .background(color.opacity(0.13), in: Capsule(style: .continuous))
            .foregroundStyle(SQColor.label)
    }
}

struct MetricPill: View {
    let title: String
    let value: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(SQColor.ink2)
            VStack(alignment: .leading, spacing: 1) {
                Text(LocalizedStringKey(title))
                    .font(SQFont.body(12))
                    .foregroundStyle(SQColor.labelSecondary)
                Text(value)
                    .font(SQFont.display(15, .bold))
                    .foregroundStyle(SQColor.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .padding(.horizontal, SQSpace.md)
        .padding(.vertical, SQSpace.sm)
        .background(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous).strokeBorder(SQOledPalette.cardStroke, lineWidth: 1) }
        // VoiceOver : lire « titre : valeur » d'un bloc plutôt que l'icône + 2 textes.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(LocalizedStringKey(title))
        .accessibilityValue(value)
    }
}

/// Forme des avatars Halo : carré à coins de 30 % (« squircle »), quelle que
/// soit la taille. L'anneau de story reprend la même forme.
struct SQAvatarShape: InsettableShape {
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let radius = min(rect.width, rect.height) * 0.3 - inset
        return RoundedRectangle(cornerRadius: max(0, radius), style: .continuous).path(in: r)
    }

    func inset(by amount: CGFloat) -> SQAvatarShape {
        SQAvatarShape(inset: inset + amount)
    }
}

/// Avatar Halo : photo ou initiale sur la puce, coins à 30 %.
struct SQAvatar: View {
    let url: URL?
    let name: String
    var size: CGFloat = 44

    var body: some View {
        ZStack {
            SQAvatarShape().fill(SQColor.chip)
            if let url {
                RemoteImage(url: url, maxDimension: size, contentMode: .fill) {
                    initials
                }
            } else {
                initials
            }
        }
        .frame(width: size, height: size)
        .clipShape(SQAvatarShape())
    }

    private var initials: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(SQFont.display(max(12, size * 0.36), .bold, relativeTo: .title3))
            .foregroundStyle(SQColor.chipInk)
            .accessibilityHidden(true)
            .accessibilityIdentifier("feed.avatar.initial")
    }
}

    // `Text(String)` NE LOCALISE PAS — seule la surcharge `LocalizedStringKey`
    // le fait. Un libellé qui transite par un paramètre `String` contourne donc
    // le catalogue, ce qui laissait ces états en français une fois l'app passée
    // en anglais. `LocalizedStringKey(_:)` rétablit la recherche pour les
    // littéraux, et rend le texte inchangé quand la clé est absente — ce qui est
    // exactement le comportement voulu pour les quelques appels qui passent un
    // message venu du serveur.
struct EmptyStateView: View {
    let title: String
    let message: String
    let systemImage: String
    var messageColor: Color = SQColor.labelSecondary

    var body: some View {
        VStack(spacing: SQSpace.sm) {
            SQIconPastille(systemImage: systemImage, size: 46, tint: SQColor.chipInk, fill: SQColor.chip,
                           font: SQFont.body(22, .medium, relativeTo: .title3))
                .padding(.bottom, SQSpace.xs)
            Text(LocalizedStringKey(title))
                .font(SQType.stateTitle)
                .foregroundStyle(SQColor.label)
                .multilineTextAlignment(.center)
            Text(LocalizedStringKey(message))
                .font(SQType.callout)
                .foregroundStyle(messageColor)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(SQSpace.xxl + 2)
        // Un état vide se lit d'un bloc : titre puis explication. Le laisser en
        // trois éléments distincts obligerait à balayer trois fois pour une
        // information unique. Traiter ce composant couvre ses ~28 sites d'usage.
        // `sqCard` prend des `String` : sans recherche explicite, VoiceOver
        // énonçait le titre FRANÇAIS dans une app anglaise, alors même que le
        // texte affiché, lui, était traduit. `NSLocalizedString` accepte une clé
        // d'exécution — ce que `String(localized:)` ne fait pas.
        .sqCard(
            label: NSLocalizedString(title, comment: ""),
            value: NSLocalizedString(message, comment: "")
        )
    }
}

/// Échec d'une action, dit près de l'action et annoncé à VoiceOver : une
/// bannière globale passe sous les feuilles, et un échec avalé laisse croire
/// que l'action a réussi.
struct SQInlineError: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(SQType.caption)
            .foregroundStyle(SQColor.dangerInk)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("state.inlineError")
            .task(id: message) {
                UIAccessibility.post(notification: .announcement, argument: message)
            }
    }
}

extension View {
    /// Annonce `message` à VoiceOver quand il apparaît ou change (même mécanisme que
    /// `SQInlineError`). `message` est cherché dans les catalogues : les textes
    /// d'erreur affichés via `LocalizedStringKey` seraient sinon lus en français.
    func sqAnnounce(_ message: String) -> some View {
        task(id: message) {
            UIAccessibility.post(notification: .announcement, argument: NSLocalizedString(message, comment: ""))
        }
    }
}

/// Une ligne en taille normale ; en très grand texte (tailles d'accessibilité),
/// jusqu'à trois lignes plutôt qu'un texte coupé en « … » (TRX-12).
private struct SQSingleLine: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
    }
}

extension View {
    func sqSingleLine() -> some View { modifier(SQSingleLine()) }
}

/// Roue d'activité du design system. Une `SQSpinner()` nue ne disait rien
/// d'utile à VoiceOver : celle-ci s'annonce « Chargement… » (TRX-10).
struct SQSpinner: View {
    var body: some View {
        ProgressView()
            .accessibilityLabel(Text("Chargement…"))
    }
}

struct ErrorStateView: View {
    let title: String
    let message: String
    var retry: (() -> Void)?

    /// Une panne de connexion n'est pas une erreur de l'écran : elle se dit
    /// « Hors ligne », avec son icône, sur tous les écrans à la fois (TRX-10).
    private var isOffline: Bool { message == SQOfflineText.message }

    var body: some View {
        GlassCard {
            VStack(spacing: SQSpace.sm) {
                SQIconPastille(
                    systemImage: isOffline ? "wifi.slash" : "exclamationmark.triangle",
                    size: 46,
                    tint: isOffline ? SQColor.warning : SQColor.dangerInk,
                    fill: isOffline ? SQColor.warningSoft : SQColor.dangerSoft,
                    font: SQFont.body(22, .medium, relativeTo: .title3)
                )
                .padding(.bottom, SQSpace.xs)
                Text(LocalizedStringKey(isOffline ? "Hors ligne" : title))
                    .font(SQType.stateTitle)
                    .foregroundStyle(SQColor.label)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("state.error.title")
                Text(LocalizedStringKey(message))
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .multilineTextAlignment(.center)
                // Volontairement PAS de `.sqCard` ici : regrouper ce bloc faisait
                // échouer `testFiveTabsAndPrimaryStatesWithMockAuth`, qui ne
                // retrouvait plus `feed.header` ni le bouton « Messages » —
                // pourtant des FRÈRES de cet état d'erreur, pas des enfants.
                // Mécanisme non élucidé ; le gain (3 arrêts de balayage en 1)
                // ne valait pas de livrer une régression inexpliquée.
                if let retry {
                    // Bouton secondaire du design system (planche Halo, « Retours »).
                    GradientButton("Réessayer", systemImage: "arrow.clockwise",
                                   style: .secondary, action: retry)
                        .accessibilityIdentifier("state.error.retry")
                        .padding(.top, SQSpace.sm)
                }
            }
            .frame(maxWidth: .infinity)
        }
        // Hors ligne : l'écran se recharge seul au retour du réseau ; « Réessayer »
        // reste là pour qui n'attend pas.
        .onReceive(NotificationCenter.default.publisher(for: .sqNetworkRestored)) { _ in
            guard isOffline, let retry else { return }
            retry()
        }
    }
}

/// Bandeau d'avertissement VPN affiché sur les écrans Speedtest et Drive Test.
///
/// Sous tunnel VPN, l'IP publique reflète le VPN et non le réseau réel : l'app ne
/// peut pas détecter le vrai opérateur, et le test n'est donc PAS publié sur la
/// carte communautaire (il fausserait les données). On le signale clairement.
struct VPNWarningBanner: View {
    var message = String(localized: "VPN actif : ton opérateur ne peut pas être détecté, ce test ne sera pas publié sur la carte.")

    var body: some View {
        HStack(alignment: .top, spacing: SQSpace.sm) {
            Image(systemName: "lock.shield.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(SQColor.warning)
                .accessibilityHidden(true)
            Text(LocalizedStringKey(message))
                .font(.caption.weight(.medium))
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(SQSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SQColor.warningSoft, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Avertissement.") + Text(verbatim: " ") + Text(LocalizedStringKey(message)))
    }
}

/// Squelette de chargement du feed : imite la structure réelle d'une
/// `FeedItemCard` (avatar + auteur, média, texte, barre d'actions) pour éviter
/// le saut de mise en page à l'arrivée des données. À combiner avec `sqShimmer()`.
struct LoadingSkeleton: View {
    var count: Int = 3
    var showsMedia: Bool = true

    var body: some View {
        VStack(spacing: SQSpace.md2) {
            ForEach(0..<count, id: \.self) { _ in
                card
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Chargement…"))
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            HStack(spacing: SQSpace.sm) {
                Circle().fill(SQColor.skeleton).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 7) {
                    SkeletonBlock(width: 130, height: 12)
                    SkeletonBlock(width: 84, height: 10)
                }
                Spacer(minLength: 0)
            }
            if showsMedia {
                SkeletonBlock(height: 150, radius: SQRadius.lg)
            }
            SkeletonBlock(height: 11)
            SkeletonBlock(width: 220, height: 11)
            HStack(spacing: SQSpace.lg) {
                ForEach(0..<3, id: \.self) { _ in
                    SkeletonBlock(width: 46, height: 14, radius: SQRadius.sm)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
        .padding(SQSpace.lg)
        // Même fond que les cartes (liseré OLED compris), ombre portée par la forme seule :
        // sur la carte entière, chaque bloc animé du squelette avait la sienne (24/11).
        .sqCardBackground()
    }
}

/// Bloc gris arrondi de base d'un squelette (largeur pleine par défaut).
struct SkeletonBlock: View {
    var width: CGFloat? = nil
    var height: CGFloat = 12
    var radius: CGFloat = SQRadius.sm

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(SQColor.skeleton)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }
}

/// Squelette d'une liste de conversations : avatar + titre + aperçu, calqué sur
/// `conversationRow`. À combiner avec `sqShimmer()`.
struct ConversationListSkeleton: View {
    var count: Int = 7

    var body: some View {
        VStack(spacing: SQSpace.lg) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(spacing: SQSpace.md) {
                    Circle().fill(SQColor.skeleton).frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBlock(width: 150, height: 13)
                        SkeletonBlock(width: 220, height: 11)
                    }
                    Spacer(minLength: 0)
                    SkeletonBlock(width: 34, height: 10)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Chargement…"))
    }
}

// MARK: - New primitives

/// Pastille d'icône circulaire Halo : icône à l'encre secondaire sur la puce
/// (`--h-chip`). Le carmin reste à l'identité et à la sélection.
/// Décorative d'office (`accessibilityHidden`) — le libellé voisin porte le sens.
/// Sans `font`, l'icône fait 40 % du diamètre en semibold ; passer `font` pour
/// garder un rendu historique (Dynamic Type, taille ou graisse précises).
/// Pour une pastille carrée, voir `SQRadius.iconTile`.
struct SQIconPastille: View {
    let systemImage: String
    /// Diamètre de la pastille.
    var size: CGFloat = 40
    /// Neutre par défaut (ink2 sur chip) : une icône décorative n'est pas carmin. `accentInk` sur
    /// `accentSoft` ne vaut que pour une pastille qui se touche ou qui signale du nouveau.
    var tint: Color = SQColor.ink2
    var fill: Color = SQColor.chip
    var font: Font? = nil

    var body: some View {
        Image(systemName: systemImage)
            .font(font ?? .system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(fill, in: Circle())
            .accessibilityHidden(true)
    }
}

/// Barre de recherche Halo (`SearchField`) : 44 pt, 13 pt de coins, fond carte
/// et filet de 1 pt, loupe 16 pt.
struct SQSearchField: View {
    @Binding var text: String
    /// Clé du catalogue, traduite à l'affichage : passée en `String`, elle
    /// restait en français dans l'app anglaise (TRX-06).
    var placeholder: String = "Rechercher"
    var onSubmit: (() -> Void)? = nil
    /// Change de valeur pour mettre le curseur dans le champ (raccourci clavier).
    var focusRequest: Int = 0
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: SQSpace.sm) {
            Image(systemName: "magnifyingglass")
                .font(SQFont.body(16, .medium, relativeTo: .body))
                .foregroundStyle(SQColor.labelSecondary)
                .accessibilityHidden(true)
            TextField(LocalizedStringKey(placeholder), text: $text,
                      prompt: SQFormPrompt.text(LocalizedStringKey(placeholder)))
                .font(SQType.body)
                .focused($isFocused)
                .onChangeCompat(of: focusRequest) { _, _ in isFocused = true }
                .submitLabel(.search)
                .onSubmit { onSubmit?() }
                .foregroundStyle(SQColor.label)
            if !text.isEmpty {
                Button {
                    text = ""
                    Haptics.selection()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(SQColor.labelTertiary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Effacer la recherche"))
            }
        }
        .padding(.leading, SQSpace.md)
        .padding(.trailing, text.isEmpty ? SQSpace.md : SQSpace.xs)
        // Hauteur minimale et non fixe : en grande taille de texte, le champ
        // coupait sa propre saisie (TRX-12).
        .frame(minHeight: 44)
        // Liquid Glass (lot 4) : un champ de verre ; sinon la surface Halo et son filet.
        .sqGlassFill(SQColor.surface, outline: SQOledPalette.fieldStroke,
                     in: RoundedRectangle(cornerRadius: 13, style: .continuous), interactive: false)
    }
}

/// Sélecteur segmenté Halo (`Segmented`) : piste `segTrack` à 14 pt de coins,
/// segment actif en pastille pleine (`segThumb`), jamais un soulignement.
/// Au téléphone, la piste défile quand les segments dépassent la largeur.
struct SQSegmentedFilter<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, label: String, icon: String?)]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 3) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    segment(option)
                }
            }
            .padding(SQSpace.xs)
            // Liquid Glass (lot 4) : la piste en verre, le curseur reste plein.
            .sqGlassFill(SQColor.segTrack, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous),
                         interactive: false)
            .padding(.horizontal)
        }
    }

    private func segment(_ option: (value: Value, label: String, icon: String?)) -> some View {
        let isSelected = option.value == selection
        return Button {
            Haptics.selection()
            withAnimation(reduceMotion ? nil : SQMotion.snappy) { selection = option.value }
        } label: {
            HStack(spacing: SQSpace.xs) {
                if let icon = option.icon {
                    Image(systemName: icon).accessibilityHidden(true)
                }
                Text(LocalizedStringKey(option.label))
            }
            .font(SQType.chip)
            .foregroundStyle(isSelected ? SQColor.label : SQColor.labelSecondary)
            .padding(.horizontal, 13)
            .frame(minHeight: 44)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(SQColor.segThumb)
                        .shadow(color: SQColor.shadowSoft, radius: 2, y: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Puce de filtre Halo (`FilterChip`) : inactive sur la puce (`--h-chip`), active
/// en carmin doux au texte carmin, sans ombre ni bordure hors OLED. Zone de
/// toucher de 44 pt, état annoncé par VoiceOver (`.isSelected`).
///
/// Une seule implémentation pour tous les filtres en capsule : les variantes
/// passent par les paramètres (teinte du fond actif, point de couleur, coche,
/// pleine largeur) plutôt que par une copie locale.
struct SQChip: View {
    let label: String
    var systemImage: String? = nil
    var isSelected = false
    /// Remplace `systemImage` quand la pastille est active (ex. une coche : l'état
    /// ne repose alors pas sur la seule couleur).
    var selectedSystemImage: String? = nil
    /// Point de couleur en tête (opérateur) ; il prend l'encre de l'état actif.
    var dot: Color? = nil
    /// Fond et encre de l'état actif : carmin doux et carmin par défaut. Un fond
    /// d'opérateur demande l'encre calculée (`SQBrand.operatorBadgeForeground`).
    var selectedFill: Color = SQColor.accentSoft
    var selectedInk: Color = SQColor.accentInk
    /// Fond de l'état inactif, posé par `sqSurface` (liseré en « Noir intense »).
    var restFill: Color = SQColor.chip
    /// Occupe la largeur proposée (grilles de filtres) au lieu de celle du texte.
    var fillsWidth = false
    /// Texte VoiceOver à la place du libellé affiché (clés du catalogue).
    var spokenLabel: LocalizedStringKey? = nil
    var spokenValue: LocalizedStringKey? = nil
    var spokenHint: LocalizedStringKey? = nil
    let action: () -> Void

    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let ink = !isEnabled ? SQColor.labelSecondary : isSelected ? selectedInk : SQColor.chipInk
        let leadingImage = isSelected ? (selectedSystemImage ?? systemImage) : systemImage
        Button {
            Haptics.selection()
            action()
        } label: {
            HStack(spacing: SQSpace.xs2) {
                if let leadingImage {
                    Image(systemName: leadingImage)
                        .accessibilityHidden(true)
                } else if let dot {
                    Circle()
                        .fill(isSelected ? selectedInk : dot)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }
                // Clé du catalogue : un libellé passé en `String` restait en
                // français dans l'app anglaise.
                Text(LocalizedStringKey(label))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(SQType.chip)
            // Un libellé d'un seul caractère (« 1 », « 5 ») reste une vraie capsule.
            .frame(minWidth: SQSpace.lg)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .padding(.horizontal, SQSpace.md)
            .padding(.vertical, SQSpace.sm)
            .foregroundStyle(ink)
            // Liquid Glass (lot 4) : une puce de verre, teintée quand elle est choisie.
            .sqGlassFill(isSelected ? selectedFill : restFill, tint: isSelected ? selectedFill : nil,
                         outline: SQOledPalette.cardStroke, in: Capsule(style: .continuous))
            .frame(minWidth: 44, minHeight: controlSize == .large ? 50 : 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle(scale: 0.97))
        .sqChipAccessibility(label: spokenLabel, value: spokenValue, hint: spokenHint)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private extension View {
    /// Les valeurs absentes ne posent rien : un libellé vide écraserait celui du texte.
    @ViewBuilder
    func sqChipAccessibility(label: LocalizedStringKey?, value: LocalizedStringKey?, hint: LocalizedStringKey?) -> some View {
        let labeled = Group { if let label { self.accessibilityLabel(label) } else { self } }
        let valued = Group { if let value { labeled.accessibilityValue(value) } else { labeled } }
        if let hint { valued.accessibilityHint(hint) } else { valued }
    }
}

/// Compact "icon + value + optional label" chip for inline stats.
struct SQChipMetric: View {
    let value: String
    var label: String? = nil
    var systemImage: String? = nil

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: SQSpace.xs2) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(SQColor.ink2)
                }
                Text(value)
                    .font(SQFont.display(17, .bold, relativeTo: .headline))
                    .foregroundStyle(SQColor.label)
            }
            if let label {
                Text(LocalizedStringKey(label))
                    .font(SQType.micro)
                    .foregroundStyle(SQColor.labelSecondary)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Lightweight section header — title only, optional trailing action.
struct SQSectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: String, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(LocalizedStringKey(title))
                .font(SQType.title)
                .foregroundStyle(SQColor.label)
                .sqHeader()
            Spacer()
            trailing()
        }
    }
}

// MARK: - Données et listes Halo (planche P2-33)

/// Chiffre clé Halo (`Stat`) : surtitre, valeur 26/800 et unité 14/600 grise.
/// Sans fond : se pose dans une carte ou une tuile.
struct SQStatTile: View {
    let label: String
    let value: String
    var unit: String? = nil
    var caption: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Text(LocalizedStringKey(label)).sqKicker()
            HStack(alignment: .firstTextBaseline, spacing: SQSpace.xs) {
                Text(value)
                    .font(SQType.metricMedium)
                    .monospacedDigit()
                    .foregroundStyle(SQColor.label)
                if let unit {
                    Text(LocalizedStringKey(unit))
                        .font(SQType.callout(.semibold))
                        .foregroundStyle(SQColor.labelSecondary)
                }
            }
            if let caption {
                Text(LocalizedStringKey(caption))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Ligne clé-valeur Halo (`KeyValue`) : libellé gris, points de conduite, valeur
/// en 600. En très grand texte, la valeur passe sous le libellé.
struct SQFactRow: View {
    let label: String
    let value: String
    /// Symbole après la valeur (copie d'une ligne de la fiche d'un site) ; décoratif.
    var accessorySystemImage: String? = nil
    var accessoryTint: Color = SQColor.accentInk
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: SQSpace.xxs) {
                    labelText
                    HStack(alignment: .firstTextBaseline, spacing: SQSpace.xs) {
                        // Sous le libellé, une valeur sur deux lignes part du bord gauche
                        // comme lui ; alignée à droite, sa seconde ligne était décalée.
                        valueText
                            .multilineTextAlignment(.leading)
                        accessory
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // Avec un accessoire, l'icône prenait sa part de largeur au libellé, qui passait sur
                // deux lignes : libellé d'abord, puis valeur et icône, les points prennent le reste.
                HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
                    labelText
                        .layoutPriority(accessorySystemImage == nil ? 0 : 2)
                    SQDotLeader()
                        .frame(height: 1)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                    valueText
                        .multilineTextAlignment(.trailing)
                        .layoutPriority(accessorySystemImage == nil ? 0 : 1)
                    accessory
                        .layoutPriority(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var accessory: some View {
        if let accessorySystemImage {
            Image(systemName: accessorySystemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accessoryTint)
                .accessibilityHidden(true)
        }
    }

    private var labelText: some View {
        Text(LocalizedStringKey(label))
            .font(SQType.subhead(.regular))
            .foregroundStyle(SQColor.labelSecondary)
    }

    private var valueText: some View {
        Text(value)
            .font(SQType.subhead(.semibold))
            .foregroundStyle(SQColor.label)
            // Chiffres tabulaires : sans eux, la police ne dessine pas l'espace
            // fine des milliers (« 1180 » au lieu de « 1 180 »).
            .monospacedDigit()
    }
}

/// Points de conduite d'une ligne clé-valeur (`--h-dots`).
struct SQDotLeader: View {
    var body: some View {
        GeometryReader { proxy in
            Path { path in
                path.move(to: CGPoint(x: 0, y: proxy.size.height / 2))
                path.addLine(to: CGPoint(x: proxy.size.width, y: proxy.size.height / 2))
            }
            .stroke(SQColor.dots, style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [1, 3]))
        }
        .frame(minWidth: SQSpace.lg)
        .accessibilityHidden(true)
    }
}

/// Rangée de liste Halo (`ListRow`) : tuile d'icône 38 pt à 12 pt de coins, titre
/// 13/600, sous-titre 12 gris, pas de séparateur. 44 pt de hauteur au moins.
struct SQListRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var systemImage: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    init(
        _ title: String,
        subtitle: String? = nil,
        systemImage: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: SQSpace.md) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(SQFont.body(16, .semibold, relativeTo: .body))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(SQColor.ink2)
                    .frame(width: 38, height: 38)
                    .background(SQColor.chip, in: RoundedRectangle(cornerRadius: SQRadius.iconTile, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                Text(LocalizedStringKey(title))
                    .font(SQType.subhead(.semibold))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(LocalizedStringKey(subtitle))
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// Encadré Halo (`Notice`) : 14 pt de coins ; neutre sur la tuile avec un filet,
/// sinon sur un ton doux. Le texte reste à l'encre, l'icône porte la teinte ; le ton `brand`,
/// qui n'est ni un lien ni une action, reste sur la tuile neutre (le carmin ne marque que ce qui se touche).
struct SQNotice: View {
    enum Tone { case neutral, brand, success, warning, danger }

    let message: String
    var title: String? = nil
    var systemImage: String? = nil
    var tone: Tone = .neutral

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm2) {
            Image(systemName: systemImage ?? defaultIcon)
                .font(SQFont.body(15, .semibold, relativeTo: .body))
                .foregroundStyle(iconTint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                if let title {
                    // Comme le message : aux grandes tailles, le titre passe à la ligne au lieu de se couper.
                    Text(LocalizedStringKey(title))
                        .font(SQType.callout(.bold))
                        .foregroundStyle(SQColor.label)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(LocalizedStringKey(message))
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(SQSpace.md)
        .background(fill, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
                .strokeBorder(tone == .neutral ? SQOledPalette.fieldStroke : SQOledPalette.cardStroke, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        // Seule une erreur est annoncée : les autres tons sont des notes statiques,
        // que VoiceOver lirait à chaque apparition de l'écran.
        .task(id: tone == .danger ? message : "") {
            guard tone == .danger else { return }
            UIAccessibility.post(notification: .announcement, argument: NSLocalizedString(message, comment: ""))
        }
    }

    private var defaultIcon: String {
        switch tone {
        case .neutral, .brand: return "info.circle"
        case .success: return "checkmark.circle"
        case .warning, .danger: return "exclamationmark.triangle"
        }
    }

    private var fill: Color {
        switch tone {
        case .neutral: return SQColor.surfaceMuted
        case .brand: return SQColor.chip
        case .success: return SQColor.successSoft
        case .warning: return SQColor.warningSoft
        case .danger: return SQColor.dangerSoft
        }
    }

    private var iconTint: Color {
        switch tone {
        case .neutral: return SQColor.ink2
        case .brand: return SQColor.ink2
        case .success: return SQColor.success
        case .warning: return SQColor.warning
        case .danger: return SQColor.dangerInk
        }
    }
}

/// Compteur Halo (`CountBadge`) : fond d'encre, chiffre couleur papier, 6 pt de coins.
struct SQCountBadge: View {
    let count: Int
    /// À l'encre par défaut (dock, cloche) ; carmin sur la roue des Réglages du tiroir, où le
    /// compte des réponses de l'équipe était déjà rouge (17/12).
    var fill: Color = SQColor.label
    var ink: Color = SQColor.bg

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(SQType.micro(.bold))
            .monospacedDigit()
            .foregroundStyle(ink)
            .padding(.horizontal, SQSpace.xs2)
            .frame(minWidth: 20, minHeight: 20)
            .background(fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            // Posée sur une icône de taille fixe (cloche, dock, boutons d'en-tête) : en AX5 elle la
            // recouvrait entière. Le nombre est lu par VoiceOver sur le bouton porteur.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

// MARK: - File globale de notifications in-app

enum SQInAppNotificationVariant {
    case info, success, warning, error

    /// Pictogramme et teinte de la variante : ceux du bandeau, repris tels quels par une phrase
    /// affichée dans une feuille, où le bandeau ne se voit pas.
    var systemImage: String {
        switch self {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    var tint: Color {
        switch self {
        case .info: return SQColor.ink2
        case .success: return SQColor.success
        case .warning: return SQColor.warning
        case .error: return SQColor.dangerInk
        }
    }
}

enum SQInAppNotificationPriority: Int {
    case normal = 0
    case high = 1
    case urgent = 2
}

struct SQInAppNotificationItem: Identifiable {
    let id: UUID
    let title: String?
    let body: String
    let variant: SQInAppNotificationVariant
    let duration: Duration
    let actionLabel: String?
    let action: (@MainActor () -> Void)?
    let priority: SQInAppNotificationPriority
    let canBePreempted: Bool

    init(
        id: UUID = UUID(),
        title: String? = nil,
        body: String,
        variant: SQInAppNotificationVariant = .info,
        duration: Duration = .seconds(3),
        actionLabel: String? = nil,
        action: (@MainActor () -> Void)? = nil,
        priority: SQInAppNotificationPriority? = nil,
        canBePreempted: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.variant = variant
        self.duration = duration
        self.actionLabel = actionLabel
        self.action = action
        self.priority = priority ?? {
            switch variant {
            case .info, .success: return .normal
            case .warning: return .high
            case .error: return .urgent
            }
        }()
        // Une erreur garde sa fenêtre de lecture même si d'autres feedbacks arrivent.
        self.canBePreempted = canBePreempted ?? (variant != .error)
    }
}

struct SQQueuedInAppNotification {
    let sequence: UInt64
    let item: SQInAppNotificationItem
}

/// Algorithme pur : priorité décroissante, FIFO à priorité égale et aucune
/// préemption d'un Undo ou d'une erreur visible.
struct SQInAppNotificationQueue {
    private var nextSequence: UInt64 = 0
    private var pending: [SQQueuedInAppNotification] = []
    private(set) var current: SQQueuedInAppNotification?

    @discardableResult
    mutating func offer(_ item: SQInAppNotificationItem) -> Bool {
        let incoming = SQQueuedInAppNotification(sequence: nextSequence, item: item)
        nextSequence &+= 1
        guard let shown = current else {
            current = incoming
            return true
        }
        if shown.item.canBePreempted, incoming.item.priority.rawValue > shown.item.priority.rawValue {
            pending.append(shown)
            current = incoming
            sortPending()
            return true
        }
        pending.append(incoming)
        sortPending()
        return false
    }

    @discardableResult
    mutating func dismiss(id: UUID) -> SQQueuedInAppNotification? {
        guard current?.item.id == id else { return current }
        current = pending.isEmpty ? nil : pending.removeFirst()
        return current
    }

    var pendingItems: [SQInAppNotificationItem] { pending.map(\.item) }

    private mutating func sortPending() {
        pending.sort {
            if $0.item.priority != $1.item.priority {
                return $0.item.priority.rawValue > $1.item.priority.rawValue
            }
            return $0.sequence < $1.sequence
        }
    }
}

@MainActor
final class SQInAppNotificationCenter: ObservableObject {
    @Published private(set) var current: SQInAppNotificationItem?

    private var queue = SQInAppNotificationQueue()
    private var timeoutTask: Task<Void, Never>?

    func show(_ item: SQInAppNotificationItem) {
        if queue.offer(item) { presentCurrent() }
    }

    func showError(_ body: String, title: String? = nil) {
        show(SQInAppNotificationItem(title: title, body: body, variant: .error, duration: .seconds(4)))
    }

    func showUndo(body: String, actionLabel: String, duration: Duration = .seconds(5),
                  action: @escaping @MainActor () -> Void) {
        show(
            SQInAppNotificationItem(
                body: body,
                variant: .info,
                duration: duration,
                actionLabel: actionLabel,
                action: action,
                priority: .high,
                canBePreempted: false
            )
        )
    }

    func dismiss(_ id: UUID) {
        guard current?.id == id else { return }
        queue.dismiss(id: id)
        presentCurrent()
    }

    func performAction(_ id: UUID) {
        guard let shown = current, shown.id == id else { return }
        shown.action?()
        dismiss(id)
    }

    private func presentCurrent() {
        timeoutTask?.cancel()
        current = queue.current?.item
        guard let shown = current else { return }

        let announcement = [shown.title, shown.body]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ". ")
        if !announcement.isEmpty {
            Task { @MainActor in
                await Task.yield()
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
        }

        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: shown.duration)
            guard !Task.isCancelled else { return }
            self?.dismiss(shown.id)
        }
    }
}

struct SQInAppNotificationHost: View {
    @EnvironmentObject private var center: SQInAppNotificationCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let item = center.current {
                HStack(spacing: SQSpace.sm) {
                    Image(systemName: icon(for: item.variant))
                        .foregroundStyle(tint(for: item.variant))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        if let title = item.title, !title.isEmpty {
                            Text(title).font(SQType.caption.weight(.bold))
                        }
                        Text(item.body)
                            .font(SQType.caption.weight(.medium))
                            .lineLimit(3)
                    }
                    .foregroundStyle(SQColor.label)
                    Spacer(minLength: SQSpace.xs)
                    if let actionLabel = item.actionLabel, item.action != nil {
                        Button(actionLabel) { center.performAction(item.id) }
                            .font(SQType.caption.weight(.bold))
                            .tint(tint(for: item.variant))
                            .frame(minHeight: 44)
                    }
                    Button {
                        center.dismiss(item.id)
                    } label: {
                        Image(systemName: "xmark")
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fermer")
                }
                .padding(.leading, SQSpace.md)
                .padding(.trailing, SQSpace.xs)
                .padding(.vertical, SQSpace.xs)
                .frame(maxWidth: 520)
                // Ombre seule, jamais avec un contour : la variante se lit à l'icône
                // teintée. Le liseré ne sert qu'en OLED et en mode terrain. En Liquid Glass,
                // une bannière de verre, comme celles d'iOS 26.
                .sqGlassFill(SQColor.surface, outline: SQOledPalette.cardStroke,
                             in: RoundedRectangle(cornerRadius: 16, style: .continuous), interactive: false)
                .sqShadowDock()
                .padding(.horizontal, SQSpace.md)
                .accessibilityElement(children: .contain)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                .id(item.id)
            }
        }
        .animation(reduceMotion ? nil : SQMotion.snappy, value: center.current?.id)
    }

    private func icon(for variant: SQInAppNotificationVariant) -> String { variant.systemImage }

    private func tint(for variant: SQInAppNotificationVariant) -> Color { variant.tint }
}

// MARK: - En-têtes communs (lot UI 1)
//
// Depuis iOS 26, la barre de navigation et la barre d'outils du système dessinent
// leurs boutons dans des capsules de verre, et floutent le contenu qui défile
// dessous. Les pages et les feuilles Halo les remplacent par ces composants :
// un seul bouton rond, une barre du haut opaque, une seule place pour fermer.

/// Dessin du bouton rond Halo : pastille 44 pt, symbole SF. Sert de `label` à
/// un `Menu` ou un `ShareLink`, qui fournissent leur propre action.
struct SQIconButtonLabel: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(SQColor.label)
            .frame(width: 44, height: 44)
            // Verre d'iOS avec le réglage Liquid Glass (lot 4), pastille Halo sinon.
            .sqGlassSurface(SQColor.chip, in: Circle(), interactive: true)
            .contentShape(Circle())
    }
}

/// Bouton rond Halo, le même dans les pages, les feuilles et la carte.
struct SQIconButton: View {
    let systemImage: String
    let label: LocalizedStringKey
    let identifier: String
    let action: () -> Void

    init(_ systemImage: String, label: LocalizedStringKey, identifier: String, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.label = label
        self.identifier = identifier
        self.action = action
    }

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            SQIconButtonLabel(systemImage: systemImage)
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// État partagé entre la barre du haut et le grand titre de la page : quand le
/// titre passe sous la barre, la barre affiche le petit titre et son fondu.
@MainActor
final class SQPageBarState: ObservableObject {
    @Published private(set) var titleIsUnderBar = false
    private var barBottom: CGFloat = 0

    func update(barBottom: CGFloat) { self.barBottom = barBottom }

    /// Publié seulement au changement : le défilement envoie une valeur par image.
    func update(titleBottom: CGFloat) {
        let under = barBottom > 0 && titleBottom < barBottom
        if under != titleIsUnderBar { titleIsUnderBar = under }
    }
}

private struct SQPageBarStateKey: EnvironmentKey {
    static let defaultValue: SQPageBarState? = nil
}

extension EnvironmentValues {
    var sqPageBarState: SQPageBarState? {
        get { self[SQPageBarStateKey.self] }
        set { self[SQPageBarStateKey.self] = newValue }
    }
}

/// Barre du haut d'une page poussée : retour rond à gauche, actions rondes à
/// droite, sur le papier opaque. Le grand titre reste dans le contenu
/// (`SQPageTitle`) ; quand il passe dessous, la barre se condense : petit titre
/// au centre, fondu papier au lieu d'une coupure nette, comme au-dessus du dock.
struct SQTopBar<Trailing: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: LocalizedStringKey?
    /// Titre toujours affiché dans la barre, pour une page sans grand titre
    /// (une publication, une sous-page de feuille).
    var inlineTitle = false
    let backIdentifier: String
    @ObservedObject var state: SQPageBarState
    @ViewBuilder let trailing: Trailing
    @Environment(\.sqSharedPageBackground) private var sharedBackground
    @Environment(\.sqUsesLiquidGlass) private var usesGlass
    @Environment(\.sqInSheet) private var inSheet
    /// Racine d'une pile présentée en feuille : on ferme, on ne revient pas.
    @State private var closesSheet = false

    private var showsTitle: Bool { inlineTitle || state.titleIsUnderBar }

    /// Hauteur du fondu posé sous la barre quand le contenu passe dessous.
    static var fadeHeight: CGFloat { 16 }

    var body: some View {
        HStack(spacing: SQSpace.sm) {
            SQIconButton(closesSheet ? "xmark" : "chevron.left", label: closesSheet ? "Fermer" : "Retour",
                         identifier: backIdentifier) { dismiss() }
            Spacer(minLength: 0)
            trailing
        }
        .background(SQStackRootProbe { closesSheet = $0 }.frame(width: 0, height: 0).accessibilityHidden(true))
        .overlay {
            // Posé seulement quand il se voit : masqué, il restait un nœud que l'audit
            // d'accessibilité lisait comme un texte coupé.
            if let title, showsTitle {
                Text(title)
                    .font(SQType.heading)
                    .foregroundStyle(SQColor.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 56)
                    .transition(.opacity)
                    // Titre fixe : c'est le seul titre de la page, VoiceOver le lit.
                    // Titre condensé : le grand titre de la page reste l'élément lu.
                    .accessibilityHidden(!inlineTitle)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.top, SQSpace.xs)
        .padding(.bottom, SQSpace.sm)
        .frame(maxWidth: .infinity)
        // Le fond commun reste visible jusqu’à la condensation du titre.
        // En feuille vitrée, la barre reste transparente même après défilement.
        .background(SQColor.bg.opacity((usesGlass && inSheet) || (sharedBackground && !showsTitle) ? 0 : 1)
            .ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [SQColor.bg, SQColor.bg.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: Self.fadeHeight)
                .offset(y: Self.fadeHeight)
                .opacity(showsTitle && !(usesGlass && inSheet) ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { state.update(barBottom: geo.frame(in: .global).maxY) }
                .onChangeCompat(of: geo.frame(in: .global).maxY) { _, bottom in state.update(barBottom: bottom) }
        })
        .animation(reduceMotion ? nil : SQMotion.snappy, value: state.titleIsUnderBar)
    }
}

/// Grand titre d'une page, en tête du contenu, avec une phrase facultative.
struct SQPageTitle: View {
    @Environment(\.sqPageBarState) private var barState
    let title: LocalizedStringKey
    var subtitle: Text?

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Text(title)
                .font(SQFont.display(30, .bold, relativeTo: .largeTitle))
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .sqHeader()
            if let subtitle {
                subtitle
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Dit à la barre du haut quand le titre passe dessous.
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { barState?.update(titleBottom: geo.frame(in: .global).maxY) }
                .onChangeCompat(of: geo.frame(in: .global).maxY) { _, bottom in barState?.update(titleBottom: bottom) }
        })
    }
}

/// En-tête d'une feuille : titre à gauche, croix ronde à droite, et au besoin
/// des actions rondes juste avant la croix. Une seule place pour fermer.
struct SQSheetHeader<Actions: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: Text
    let closeIdentifier: String
    /// Le fond de la feuille, pour que le contenu passe dessous sans se voir.
    let background: Color
    @Environment(\.sqUsesLiquidGlass) private var usesGlass
    @Environment(\.sqInSheet) private var inSheet
    /// Fermeture propre à la feuille (confirmer l'abandon, couper une requête) ; sinon `dismiss`.
    var onClose: (() -> Void)?
    var closeDisabled = false
    /// Ce que VoiceOver lit sur la croix, quand « Fermer » ne dit pas tout (« Fermer sans choisir »).
    var closeLabel: LocalizedStringKey = "Fermer"
    @ViewBuilder let actions: Actions

    init(_ title: Text, closeIdentifier: String, background: Color = SQColor.bg,
         onClose: (() -> Void)? = nil, closeDisabled: Bool = false, closeLabel: LocalizedStringKey = "Fermer",
         @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.closeIdentifier = closeIdentifier
        self.background = background
        self.onClose = onClose
        self.closeDisabled = closeDisabled
        self.closeLabel = closeLabel
        self.actions = actions()
    }

    init(_ title: LocalizedStringKey, closeIdentifier: String, background: Color = SQColor.bg,
         onClose: (() -> Void)? = nil, closeDisabled: Bool = false, closeLabel: LocalizedStringKey = "Fermer",
         @ViewBuilder actions: () -> Actions) {
        self.init(Text(title), closeIdentifier: closeIdentifier, background: background,
                  onClose: onClose, closeDisabled: closeDisabled, closeLabel: closeLabel, actions: actions)
    }

    /// Très grand texte : le titre rétrécit un peu pour tenir sur une ligne, puis passe à la ligne ;
    /// un mot ne se coupe pas en pleine lettre (UI-21).
    @ViewBuilder
    private var fittedTitle: some View {
        if dynamicTypeSize.isAccessibilitySize {
            ViewThatFits(in: .horizontal) {
                title.lineLimit(1)
                title.lineLimit(1).dynamicTypeSize(...DynamicTypeSize.accessibility3)
                title.lineLimit(1).dynamicTypeSize(...DynamicTypeSize.accessibility1)
                title.fixedSize(horizontal: false, vertical: true).dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
        } else {
            title.fixedSize(horizontal: false, vertical: true)
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: SQSpace.sm) {
            fittedTitle
                .font(SQType.title)
                .foregroundStyle(SQColor.label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .sqHeader()
            actions
            SQIconButton("xmark", label: closeLabel, identifier: closeIdentifier) {
                if let onClose { onClose() } else { dismiss() }
            }
            .disabled(closeDisabled)
            // Échap ferme, comme le faisait le bouton « Annuler » ou « Fermer » de la barre système.
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.top, SQSpace.lg)
        .padding(.bottom, SQSpace.sm)
        // Liquid Glass (lot 4) : l'en-tête laisse voir le verre de la feuille.
        .background(usesGlass && inSheet ? Color.clear : background)
    }
}

extension SQSheetHeader where Actions == EmptyView {
    init(_ title: LocalizedStringKey, closeIdentifier: String, background: Color = SQColor.bg,
         onClose: (() -> Void)? = nil) {
        self.init(title, closeIdentifier: closeIdentifier, background: background, onClose: onClose) { EmptyView() }
    }
}

/// Action d'un en-tête de feuille (« Enregistrer », « Terminé », « Passer ») : capsule encre,
/// comme « Publier » du compositeur, ou pastille grise pour une action secondaire.
struct SQSheetActionButton: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: LocalizedStringKey
    var prominent = true
    var isBusy = false
    let identifier: String
    let action: () -> Void

    init(_ title: LocalizedStringKey, prominent: Bool = true, isBusy: Bool = false, identifier: String,
         action: @escaping () -> Void) {
        self.title = title
        self.prominent = prominent
        self.isBusy = isBusy
        self.identifier = identifier
        self.action = action
    }

    private var isInk: Bool { prominent && isEnabled }

    var body: some View {
        Button { Haptics.light(); action() } label: {
            Group {
                if isBusy {
                    SQSpinner().controlSize(.mini).tint(isInk ? SQColor.onInk : SQColor.label)
                } else {
                    Text(title).font(SQType.subhead(.bold)).lineLimit(1)
                }
            }
            .foregroundStyle(isInk ? SQColor.onInk : (isEnabled ? SQColor.label : SQColor.labelSecondary))
            .padding(.horizontal, SQSpace.lg)
            .frame(minHeight: 36)
            .background(isInk ? SQColor.label : SQColor.chip, in: Capsule(style: .continuous))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(identifier)
    }
}

extension View {
    /// La barre se condense au passage du grand titre et conserve le retour au balayage.
    /// `inlineTitle` garde le titre dans la barre. Pour une page sur fond uni
    /// personnalisé, désactiver `usesPageSurface` afin de conserver sa barre opaque.
    func sqPageBar<Trailing: View>(title: LocalizedStringKey? = nil, inlineTitle: Bool = false, backIdentifier: String,
                                   usesPageSurface: Bool = true,
                                   @ViewBuilder trailing: () -> Trailing) -> some View {
        modifier(SQPageBarModifier(title: title, inlineTitle: inlineTitle, backIdentifier: backIdentifier,
                                   usesPageSurface: usesPageSurface, trailing: trailing()))
    }

    func sqPageBar(title: LocalizedStringKey? = nil, inlineTitle: Bool = false, backIdentifier: String,
                   usesPageSurface: Bool = true) -> some View {
        sqPageBar(title: title, inlineTitle: inlineTitle, backIdentifier: backIdentifier,
                  usesPageSurface: usesPageSurface) { EmptyView() }
    }

    /// Feuille sans barre système : en-tête Halo fixe en haut, contenu dessous.
    func sqSheetBar<Actions: View>(_ title: LocalizedStringKey, closeIdentifier: String, background: Color = SQColor.bg,
                                   onClose: (() -> Void)? = nil, closeDisabled: Bool = false,
                                   closeLabel: LocalizedStringKey = "Fermer",
                                   @ViewBuilder actions: () -> Actions) -> some View {
        sqSheetBar(Text(title), closeIdentifier: closeIdentifier, background: background,
                   onClose: onClose, closeDisabled: closeDisabled, closeLabel: closeLabel, actions: actions)
    }

    /// Titre déjà composé (variable selon l'état, ou chaîne déjà traduite).
    func sqSheetBar<Actions: View>(_ title: Text, closeIdentifier: String, background: Color = SQColor.bg,
                                   onClose: (() -> Void)? = nil, closeDisabled: Bool = false,
                                   closeLabel: LocalizedStringKey = "Fermer",
                                   @ViewBuilder actions: () -> Actions) -> some View {
        let header = SQSheetHeader(title, closeIdentifier: closeIdentifier, background: background,
                                   onClose: onClose, closeDisabled: closeDisabled, closeLabel: closeLabel,
                                   actions: actions)
        return SQStackedTopBar(bar: header, content: self)
            .toolbar(.hidden, for: .navigationBar)
    }

    func sqSheetBar(_ title: LocalizedStringKey, closeIdentifier: String, background: Color = SQColor.bg,
                    onClose: (() -> Void)? = nil, closeDisabled: Bool = false,
                    closeLabel: LocalizedStringKey = "Fermer") -> some View {
        sqSheetBar(title, closeIdentifier: closeIdentifier, background: background, onClose: onClose,
                   closeDisabled: closeDisabled, closeLabel: closeLabel) { EmptyView() }
    }

    func sqSheetBar(_ title: Text, closeIdentifier: String, background: Color = SQColor.bg,
                    onClose: (() -> Void)? = nil, closeDisabled: Bool = false,
                    closeLabel: LocalizedStringKey = "Fermer") -> some View {
        sqSheetBar(title, closeIdentifier: closeIdentifier, background: background, onClose: onClose,
                   closeDisabled: closeDisabled, closeLabel: closeLabel) { EmptyView() }
    }
}

extension View {
    /// Sous-page poussée dans une feuille (bandes, légende…) : retour rond à gauche,
    /// titre centré et, au besoin, une ligne de contexte dessous. En-tête fixe sur
    /// le fond de la feuille : il ne part pas au défilement.
    func sqSheetSubpageBar(_ title: LocalizedStringKey, subtitle: Text? = nil, backIdentifier: String,
                           background: Color = SQColor.surface, onBack: @escaping () -> Void) -> some View {
        SQStackedTopBar(
            bar: SQSheetSubpageHeader(title: title, subtitle: subtitle, backIdentifier: backIdentifier, onBack: onBack)
                .background { SQPageSurface(fallback: background) },
            content: self.environment(\.sqPresentation, .subpage)
        )
    }
}

private struct SQSheetSubpageHeader: View {
    let title: LocalizedStringKey
    let subtitle: Text?
    let backIdentifier: String
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: SQSpace.sm) {
            SQIconButton("chevron.left", label: "Retour", identifier: backIdentifier, action: onBack)
            VStack(spacing: 1) {
                Text(title).font(SQType.heading).foregroundStyle(SQColor.label).sqHeader()
                if let subtitle {
                    subtitle.font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            // Contrepoids du retour : le titre reste au centre de la feuille.
            Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.top, SQSpace.lg)
        .padding(.bottom, SQSpace.sm)
    }
}

extension View {
    /// Liste d'une page Halo : le grand titre suit la barre du haut d'aussi près
    /// que dans les pages sans liste (iOS 17+ ; avant, marges du système).
    func sqPageListMargins() -> some View { modifier(SQPageListMargins()) }
}

private struct SQPageListMargins: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content
                .contentMargins(.top, SQSpace.xs, for: .scrollContent)
                .listSectionSpacing(SQSpace.lg)
        } else {
            content
        }
    }
}

private struct SQPageBarModifier<Trailing: View>: ViewModifier {
    let title: LocalizedStringKey?
    let inlineTitle: Bool
    let backIdentifier: String
    let usesPageSurface: Bool
    let trailing: Trailing
    @Environment(\.sqAppearance) private var appearance
    @Environment(\.sqPresentation) private var presentation
    @Environment(\.colorScheme) private var scheme
    @StateObject private var state = SQPageBarState()

    func body(content: Content) -> some View {
        // Un seul dégradé sur toute la hauteur. Deux dégradés adjacents
        // repartiraient de leur couleur initiale au bas de la barre.
        let shared = usesPageSurface && !inlineTitle && appearance.usesPageGradient(in: presentation, scheme: scheme)
        SQStackedTopBar(
            bar: SQTopBar(title: title, inlineTitle: inlineTitle, backIdentifier: backIdentifier, state: state) { trailing },
            content: content.environment(\.sqPageBarState, state)
        )
        .environment(\.sqSharedPageBackground, shared)
        .background { if shared { SQPageSurface().ignoresSafeArea() } }
        .toolbar(.hidden, for: .navigationBar)
        .sqKeepsSwipeBack()
    }
}

/// Barre fixe empilée au-dessus du contenu, et non posée dessus. Avec `safeAreaInset`,
/// le contenu passait sous la barre : les rangées d'une `List` qui défilaient dessous
/// gardaient leur cadre d'accessibilité par-dessus le retour ou la croix (VoiceOver
/// lisait la rangée cachée, XCTest disait le bouton hors d'atteinte). Le contenu garde
/// la place restante et son placement (centré s'il est court, comme avant), et le
/// fondu sous la barre reste dessiné par-dessus lui.
private struct SQStackedTopBar<Bar: View, Content: View>: View {
    let bar: Bar
    let content: Content

    var body: some View {
        VStack(spacing: 0) {
            bar.zIndex(1)
            content
                .modifier(SQHidesTopScrollEdge())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Dit si la page est la racine d'une pile présentée en feuille (une publication
/// ouverte depuis une conversation) : la barre montre alors une croix « Fermer »
/// au lieu du retour, qui aurait fermé la feuille sous l'apparence d'un retour.
/// Une vue sans taille ni accessibilité, qui remonte la chaîne des répondeurs :
/// un contrôleur enfant laissait un élément plein écran sans nom.
private struct SQStackRootProbe: UIViewRepresentable {
    let onChange: (Bool) -> Void

    func makeUIView(context: Context) -> Probe { Probe(onChange: onChange) }
    func updateUIView(_ view: Probe, context: Context) { view.onChange = onChange }

    final class Probe: UIView {
        var onChange: (Bool) -> Void

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            accessibilityElementsHidden = true
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            let host = sequence(first: self as UIResponder, next: \.next).lazy
                .compactMap { $0 as? UIViewController }.first
            var closes = false
            if let host, let navigation = host.navigationController, let root = navigation.viewControllers.first {
                var ancestor: UIViewController? = host
                while let current = ancestor, current !== root { ancestor = current.parent }
                closes = ancestor === root && navigation.presentingViewController != nil
            }
            let report = onChange
            DispatchQueue.main.async { report(closes) }
        }
    }
}

/// iOS 26 floute le contenu au bord haut d'une vue qui défile, même sans barre
/// visible. Sous une barre Halo opaque, ce flou n'a plus rien à séparer.
private struct SQHidesTopScrollEdge: ViewModifier {
    @Environment(\.sqUsesLiquidGlass) private var usesGlass

    func body(content: Content) -> some View {
        // Liquid Glass (lot 4) : le flou d'iOS au bord haut reste, comme dans les apps d'iOS 26.
        // Une valeur, pas deux branches : changer le réglage ne recrée pas la page (la liste des
        // Réglages remontait en haut au toucher de l'interrupteur).
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(!usesGlass, for: .top)
        } else {
            content
        }
    }
}
