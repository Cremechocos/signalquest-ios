import SwiftUI
import MapKit
import UIKit

/// Marqueur photo « polaroïd » : la vignette géolocalisée est rendue directement
/// sur la carte dans un cadre crème arrondi (marge basse épaissie façon polaroïd)
/// plutôt qu'en pastille appareil-photo. Chargement async + downsampling via
/// `ImagePipeline`. Dézoomée, la couche passe par `SQPhotoDotMarkerView`.
final class SQPhotoMarkerView: MKAnnotationView, SQAccessibleAnnotationView {
    static let reuseID = "sq-photo-marker"
    let card = UIView()
    let photo = UIImageView()
    let placeholder = UIImageView()
    var imageTask: Task<Void, Never>?
    var currentURL: URL?

    let cardWidth: CGFloat = 52
    let cardHeight: CGFloat = 60
    let inset: CGFloat = 4

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        // Sous les antennes et les pannes : une vignette ne cache jamais un repère.
        zPriority = .min
        frame = CGRect(x: 0, y: 0, width: cardWidth, height: cardHeight)
        clipsToBounds = false

        card.frame = bounds
        card.backgroundColor = UIColor(SQColor.surface)
        card.layer.cornerRadius = 12
        card.layer.cornerCurve = .continuous
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.22
        card.layer.shadowRadius = 5
        card.layer.shadowOffset = CGSize(width: 0, height: 3)
        addSubview(card)

        let side = cardWidth - inset * 2
        let imageRect = CGRect(x: inset, y: inset, width: side, height: side)
        photo.frame = imageRect
        photo.layer.cornerRadius = 8
        photo.layer.cornerCurve = .continuous
        photo.clipsToBounds = true
        photo.contentMode = .scaleAspectFill
        photo.backgroundColor = UIColor(SQColor.surfaceMuted)
        card.addSubview(photo)

        placeholder.frame = imageRect
        placeholder.contentMode = .center
        placeholder.tintColor = UIColor(SQColor.labelTertiary)
        placeholder.image = UIImage(systemName: "camera.fill")?
            .withConfiguration(UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        card.addSubview(placeholder)
    }
    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel()
        imageTask = nil
        currentURL = nil
        photo.image = nil
        placeholder.isHidden = false
    }

    func apply(url: URL?, displayScale: CGFloat) {
        if let payload = (annotation as? SQMapKitAnnotation)?.payload {
            applyAccessibility(for: payload)
            // Au-dessus du repère de l'antenne, qui sinon cacherait la photo prise sur ce site.
            centerOffset = payload.stepsAside ? CGPoint(x: 0, y: -(cardHeight / 2 + 20)) : .zero
        }
        guard url != currentURL else { return }
        currentURL = url
        photo.image = nil
        placeholder.isHidden = false
        imageTask?.cancel()
        guard let url else { return }
        let maxPixel = (cardWidth - inset * 2) * displayScale
        imageTask = Task { @MainActor [weak self] in
            let image = try? await ImagePipeline.shared.image(for: url, maxPixel: maxPixel)
            guard let self, !Task.isCancelled, self.currentURL == url, let image else { return }
            self.photo.image = image
            self.placeholder.isHidden = true
        }
    }
}

/// Photos au niveau de la ville et du quartier : un rond blanc de 30 pt avec un appareil
/// photo (zone tactile de 44 pt), et le nombre en badge quand elles sont regroupées.
/// Une seule vue légère par repère, sans chargement d'image.
final class SQPhotoDotMarkerView: MKAnnotationView, SQAccessibleAnnotationView {
    static let reuseID = "sq-photo-dot-marker"
    static let dotSize: CGFloat = 30
    static let touchSize: CGFloat = 44

    private let disc = UIView()
    private let glyph = UIImageView()
    private let badge = SQInsetLabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        clipsToBounds = false
        // Sous les antennes et les pannes.
        zPriority = .min
        frame = CGRect(x: 0, y: 0, width: Self.touchSize, height: Self.touchSize)

        let origin = (Self.touchSize - Self.dotSize) / 2
        disc.frame = CGRect(x: origin, y: origin, width: Self.dotSize, height: Self.dotSize)
        disc.backgroundColor = UIColor(SQColor.surface)
        disc.layer.cornerRadius = Self.dotSize / 2
        disc.layer.shadowColor = UIColor.black.cgColor
        disc.layer.shadowOpacity = 0.28
        disc.layer.shadowRadius = 2
        disc.layer.shadowOffset = CGSize(width: 0, height: 1)
        disc.isUserInteractionEnabled = false
        addSubview(disc)

        glyph.frame = disc.bounds
        glyph.contentMode = .center
        glyph.tintColor = UIColor(SQColor.label)
        glyph.image = UIImage(systemName: "camera")?
            .withConfiguration(UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        disc.addSubview(glyph)

        badge.insets = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        badge.font = UIFont.systemFont(ofSize: 10, weight: .bold)
        badge.textColor = UIColor(SQColor.onInk)
        badge.backgroundColor = UIColor(SQColor.label)
        badge.textAlignment = .center
        badge.layer.cornerRadius = 8
        badge.layer.masksToBounds = true
        badge.isHidden = true
        addSubview(badge)
    }
    required init?(coder: NSCoder) { nil }

    func apply(_ payload: MapAnnotationPayload) {
        applyAccessibility(for: payload)
        // Une photo seule se décale au-dessus de l'antenne ; un groupe reste au centre de sa zone.
        centerOffset = payload.stepsAside && payload.clusterCount == nil
            ? CGPoint(x: 0, y: -(Self.dotSize / 2 + 18)) : .zero
        guard let count = payload.clusterCount, count > 1 else {
            badge.isHidden = true
            return
        }
        badge.text = count > 99 ? "99+" : "\(count)"
        badge.isHidden = false
        let width = max(16, badge.intrinsicContentSize.width)
        // Coin haut droit du rond, débordant de 4 pt comme sur la maquette.
        let discRight = disc.frame.maxX
        badge.frame = CGRect(x: discRight + 4 - width, y: disc.frame.minY - 4, width: width, height: 16)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        badge.isHidden = true
    }

    var badgeTextForTesting: String? { badge.isHidden ? nil : badge.text }
}
