import SwiftUI
import UIKit

/// Ce que l'en-tête de la fiche antenne montre. Une valeur simple : la fiche (`AntennaDetailSheet`)
/// la calcule, l'en-tête ne lit aucun état de la fiche.
struct AntennaHeaderContent: Equatable {
    struct Status: Equatable {
        enum Tone { case good, pending, neutral }
        let text: String
        let tone: Tone
    }

    /// « Support 573532 ».
    var kicker: String?
    var title: String
    /// Code postal et commune, ou l'adresse d'un site nommé.
    var place: String?
    /// Nombre d'opérateurs du support quand il est partagé, 0 sinon.
    var sharedCount = 0
    var distance: String?
    var status: Status?
    var hasFhLink = false
    /// Photo validée la plus utile, en tête de la fiche ; `nil` : en-tête sans photo.
    var heroURL: URL?
    /// Les tuiles de la carte annoncent des photos mais la fiche n'est pas encore lue : la place de
    /// la photo est gardée, pour que l'en-tête ne saute pas à son arrivée.
    var reservesPhoto = false
}

/// En-tête de la fiche antenne. Avec photo : la photo en tête, bord à bord, l'état en bas à gauche,
/// « Voir les photos » en bas à droite ; Suivre, Partager et Fermer (barre épinglée de la fiche)
/// flottent dessus. Sans photo, ou si elle ne charge pas : le même en-tête sans image, l'état et le
/// partage sur une ligne. La photo passe par le chargeur d'images de l'app, à la taille affichée.
struct AntennaDetailHeader<Reserved: View>: View {
    let content: AntennaHeaderContent
    /// Vrai tant que la photo (ou sa place) est montrée : la barre épinglée passe ses boutons en blanc.
    @Binding var showsPhoto: Bool
    let barState: SQPageBarState
    let onOpenPhotos: () -> Void
    /// La place des boutons épinglés quand il n'y a pas de photo : leur copie masquée.
    @ViewBuilder let reservedActions: Reserved

    @State private var image: UIImage?
    @State private var failedURL: URL?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var heroHeight: CGFloat { 216 }
    /// Plus grand côté demandé au chargeur : la largeur d'un iPhone Pro Max ou du panneau iPad.
    private static var heroDimension: CGFloat { 440 }

    private var heroVisible: Bool {
        if let url = content.heroURL { return image != nil || failedURL != url }
        return content.reservesPhoto
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if heroVisible { hero }
            textBlock
                .padding(.horizontal, SQSpace.lg)
                .padding(.top, heroVisible ? SQSpace.md2 : SQSpace.lg)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: content.heroURL) { await loadHero() }
        .onAppear { showsPhoto = heroVisible }
        .onChangeCompat(of: heroVisible) { _, visible in showsPhoto = visible }
    }

    // MARK: Photo

    private var hero: some View {
        Color.clear
            .frame(height: Self.heroHeight)
            .frame(maxWidth: .infinity)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .accessibilityHidden(true)
                } else {
                    SQColor.surfaceMuted
                }
            }
            .overlay {
                // Voile sous les boutons du haut et sous les pastilles du bas.
                LinearGradient(
                    stops: [
                        .init(color: SQColor.scrim, location: 0),
                        .init(color: .clear, location: 0.38),
                        .init(color: .clear, location: 0.62),
                        .init(color: SQColor.scrim, location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .overlay(alignment: .bottom) {
                // Une seule rangée : la pastille et le bouton ne se recouvrent pas en grand texte.
                HStack(alignment: .bottom, spacing: SQSpace.sm) {
                    if let status = content.status {
                        AntennaStatusPill(status: status, onPhoto: true)
                            .padding(.bottom, SQSpace.md2)
                    }
                    Spacer(minLength: SQSpace.sm)
                    if image != nil { photosButton }
                }
                .padding(.leading, SQSpace.lg)
            }
            .clipped()
            .transition(.opacity)
            .animation(reduceMotion ? nil : SQMotion.standard, value: image != nil)
    }

    private var photosButton: some View {
        Button {
            Haptics.selection()
            onOpenPhotos()
        } label: {
            Text("Voir les photos")
                .font(SQType.chip)
                .foregroundStyle(SQColor.onGlass)
                .padding(.horizontal, SQSpace.md)
                .padding(.vertical, SQSpace.xs2)
                .background(SQColor.glassDense, in: Capsule(style: .continuous))
                // La capsule reste fine ; la zone touchable fait 44 pt.
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .padding(.trailing, SQSpace.lg)
        .padding(.bottom, SQSpace.xs)
        .accessibilityIdentifier("antenna.detail.heroPhotos")
    }

    private func loadHero() async {
        guard let url = content.heroURL else {
            image = nil
            failedURL = nil
            return
        }
        failedURL = nil
        let maxPixel = Self.heroDimension * displayScale
        if let cached = ImagePipeline.shared.cachedImage(for: url, maxPixel: maxPixel) {
            image = cached
            return
        }
        image = nil
        do {
            let loaded = try await ImagePipeline.shared.image(for: url, maxPixel: maxPixel)
            guard !Task.isCancelled else { return }
            image = loaded
        } catch {
            guard !Task.isCancelled else { return }
            // Photo illisible : l'en-tête redevient celui d'une fiche sans photo.
            failedURL = url
        }
    }

    // MARK: Texte

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm2) {
            HStack(alignment: .top, spacing: SQSpace.sm) {
                titles
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    // Dit à la barre épinglée quand le titre passe dessous.
                    .background(GeometryReader { geo in
                        Color.clear
                            .onAppear { barState.update(titleBottom: geo.frame(in: .global).maxY) }
                            .onChangeCompat(of: geo.frame(in: .global).maxY) { _, bottom in
                                barState.update(titleBottom: bottom)
                            }
                    })
                // Sans photo, la place des boutons épinglés : le titre ne passe pas dessous.
                if !heroVisible { reservedActions.hidden() }
            }
            if !heroVisible, content.status != nil || content.sharedCount > 1 {
                HStack(spacing: SQSpace.sm) {
                    if let status = content.status { AntennaStatusPill(status: status, onPhoto: false) }
                    if content.sharedCount > 1 {
                        Text("Partagée par \(content.sharedCount) opérateurs")
                            .font(SQType.subhead)
                            .foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if content.hasFhLink {
                SQEditorialTag(text: String(localized: "Relais hertzien"), color: SQColor.labelSecondary)
            }
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            if let kicker = content.kicker {
                // Dans le panneau de côté, cette ligne passe à la hauteur des boutons de la fenêtre.
                Text(verbatim: kicker).sqKicker().sqClearsWindowCorner(margin: SQSpace.lg * 2, lowersHeader: false)
            }
            Text(verbatim: content.title)
                .font(SQType.display)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text(verbatim: subtitle)
                    .font(SQType.subhead)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Sous le titre : la localité, le partage (avec photo seulement : sans photo, il est sur la
    /// ligne de l'état), puis la distance.
    private var subtitle: String? {
        let shared = heroVisible && content.sharedCount > 1
            ? String(localized: "partagée par \(content.sharedCount) opérateurs") : nil
        let line = [content.place, shared, content.distance].compactMap { $0 }
        return line.isEmpty ? nil : line.joined(separator: " · ")
    }
}

/// L'état du support : un point de couleur et son libellé, en capsule. Sur la photo, fond de carte ;
/// sinon, teinte de l'état. Le texte garde l'encre du thème, lisible sur les deux fonds.
struct AntennaStatusPill: View {
    let status: AntennaHeaderContent.Status
    let onPhoto: Bool

    private var tint: Color {
        switch status.tone {
        case .good: return SQColor.success
        case .pending: return SQColor.warning
        case .neutral: return SQColor.labelSecondary
        }
    }

    var body: some View {
        HStack(spacing: SQSpace.xs2) {
            Circle().fill(tint).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(verbatim: status.text)
                .font(SQType.chip)
                .foregroundStyle(SQColor.label)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, SQSpace.sm2)
        .padding(.vertical, SQSpace.xs + 1)
        .background(onPhoto ? AnyShapeStyle(SQColor.surface) : AnyShapeStyle(tint.opacity(0.13)), in: Capsule(style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// « Sa couverture » (encre, l'action principale) et « Itinéraire » (crème), posés sous le contenu
/// de la fiche : toujours visibles. Si l'une n'existe pas pour ce site, l'autre prend la largeur.
/// Elle mesure sa hauteur, que la fiche réserve en bas de son défilement.
struct AntennaBottomBar: View {
    let coverage: (() -> Void)?
    let route: (() -> Void)?
    @Binding var height: CGFloat
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: SQSpace.sm))
            : AnyLayout(HStackLayout(spacing: SQSpace.sm2))
        layout {
            if let coverage {
                GradientButton("Sa couverture", systemImage: "dot.radiowaves.left.and.right", action: coverage)
                    .accessibilityIdentifier("antenna.detail.coverage")
            }
            if let route {
                GradientButton("Itinéraire", systemImage: "arrow.triangle.turn.up.right.diamond", style: .secondary, action: route)
                    .accessibilityIdentifier("antenna.detail.route")
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.top, SQSpace.sm)
        .padding(.bottom, SQSpace.md)
        .frame(maxWidth: .infinity)
        // Fondu : le contenu qui défile passe sous la barre sans être coupé net.
        .background(alignment: .bottom) {
            LinearGradient(
                stops: [.init(color: SQColor.bg.opacity(0), location: 0), .init(color: SQColor.bg, location: 0.32)],
                startPoint: .top, endPoint: .bottom
            )
            // Jusqu'au bord de l'écran : le contenu ne réapparaît pas sous les boutons.
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { height = geo.size.height }
                .onChangeCompat(of: geo.size.height) { _, value in height = value }
        })
    }
}

/// La ligne « Discussion » de la fiche d'un opérateur, avec le nombre de messages quand on le sait.
/// Un échec de lecture du compteur n'écrit jamais « aucun message » : la ligne n'a alors pas de compteur.
struct AntennaDiscussionRow: View {
    /// `nil` : compteur pas encore lu, ou lecture en échec.
    let count: Int?
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            HStack(spacing: SQSpace.sm2) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                Text("antenna.tab.discussion")
                    .font(SQType.callout(.semibold))
                    .foregroundStyle(SQColor.label)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let countText = Self.countText(count) {
                    Text(verbatim: countText)
                        .font(SQType.caption)
                        .monospacedDigit()
                        .foregroundStyle(SQColor.labelSecondary)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, SQSpace.md)
            .frame(minHeight: 52)
            .frame(maxWidth: .infinity)
            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityIdentifier("antenna.detail.discussion")
    }

    /// « Aucun message », « 1 message », « 12 messages » ; rien tant que le nombre est inconnu.
    nonisolated static func countText(_ count: Int?) -> String? {
        guard let count else { return nil }
        switch count {
        case ..<1: return String(localized: "Aucun message")
        case 1: return String(localized: "\(count) message")
        default: return String(localized: "\(count) messages")
        }
    }
}
