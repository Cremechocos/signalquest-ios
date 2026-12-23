import SwiftUI
import CoreLocation
import MapKit

/// Données riches d'un ami géolocalisé pour le rendu « Find My » (avatar +
/// anneau de présence + cône de cap + badge techno). Portées par le payload afin
/// que la `MKAnnotationView` les rende sans dépendre du reste du modèle.
struct FriendAnnotationInfo: Equatable {
    let userId: String
    let displayName: String
    let avatarURL: URL?
    let presence: SocialPresenceStatus
    /// Cap en degrés (0 = nord), nil si indisponible → aucun cône dessiné.
    let heading: Double?
    let speedMps: Double?
    let accuracyMeters: Double?
    let technology: String?
    let operatorName: String?
    /// Position périmée (> TTL serveur) : marqueur rendu estompé. On NE porte PAS
    /// `updatedAt` ici : il changerait à chaque relevé et recréerait inutilement
    /// l'annotation (annulant le chargement async de l'avatar). La fraîcheur exacte
    /// est lue depuis le `SocialFriendLive` par la fiche.
    let isStale: Bool
}

/// Une direction et les opérateurs qui la pointent.
///
/// Sur un support partagé, deux opérateurs visent souvent le même azimut (site
/// 1853200 : Bouygues et Free tous deux à 0/120/240). Les grouper permet de
/// tracer UN trait dont les tirets alternent les couleurs, au lieu de deux
/// traits superposés dont un seul serait visible.
struct AzimuthBeam: Equatable {
    let azimuth: Double
    let tints: [Color]
}

/// Ce qu'une panne communautaire doit peindre sur la carte.
///
/// Porté par le payload, comme `FriendAnnotationInfo` : la `MKAnnotationView` rend l'état sans
/// rien connaître du modèle ni du service.
///
/// Une seule structure pour deux intentions, parce que c'est la même panne : marqueur de plein
/// droit quand le filtre « Pannes » est allumé, badge accroché au point d'antenne quand il est
/// éteint. Une panne signalée n'est donc JAMAIS entièrement masquée.
struct CommunityOutageMark: Equatable {
    let severity: OutageSeverity
    /// Corroborée par assez de monde. Une panne seulement signalée est rendue ÉVIDÉE : la
    /// peindre comme une confirmée ferait passer une voix isolée pour un fait établi.
    let confirmed: Bool

    /// Couleur sémantique, fixe en clair comme en sombre (cf. `OutageTint`).
    var tint: Color { OutageTint.of(severity) }
}

/// Ce qu'un incident DÉCLARÉ PAR UN OPÉRATEUR peint sur le point d'antenne.
///
/// Volontairement distinct de `CommunityOutageMark`, alors que les deux ne portent qu'une gravité :
/// leur fusion aurait rendu impossible ce que toute la fonctionnalité cherche à établir — qui
/// affirme la panne. Le badge de l'un est un TRIANGLE plein (une déclaration signée), celui de
/// l'autre un cercle (une observation à corroborer).
struct OperatorIncidentMark: Equatable {
    /// « down » | « maintenance » | « degraded », tel que le flux le publie.
    let issueType: String

    /// Couleur sémantique de la gravité — la même échelle que le communautaire. La couleur
    /// répond à « à quel point ? », la forme à « qui l'affirme ? ».
    var tint: Color { OperatorIncidentCard.tint(for: issueType) }
}

struct MapAnnotationPayload: Identifiable, Equatable {
    let id: String
    let kind: MapDisplayItem.Kind
    let title: String
    let subtitle: String
    let coordinate: CLLocationCoordinate2D
    let metric: String?
    let backendId: String?
    let details: MapItemDetails?
    let antennaId: String?
    let clusterCount: Int?
    let azimuths: [Double]
    let showsAzimuths: Bool
    /// Couleur registry de l'opérateur ; prioritaire sur les heuristiques de
    /// `markerColor` quand elle est connue.
    var tint: Color? = nil
    /// Cellule communautaire seulement « observée » (vs site probable) : rendu
    /// plus translucide pour signaler une confiance moindre.
    var communityObserved: Bool = false
    /// Vignette à afficher directement sur la carte (couche Photos) : le marqueur
    /// devient une mini-photo « polaroïd » au lieu d'une pastille.
    var thumbnailURL: URL? = nil
    /// Couche Photos dézoomée : un petit rond blanc avec un appareil photo, sans vignette.
    /// Les vignettes ne reviennent qu'au zoom où elles ne couvrent plus les antennes.
    var showsPhotoDot: Bool = false
    /// Statut d'activation d'un site prévisionnel : pilote l'anneau + le badge
    /// (actif ✓ / upgrade ↑ / déclaré / prévu).
    var plannedStatus: PlannedActivationStatus? = nil
    /// Glyphe SF Symbol forcé (ex. pannes colorées par type d'incident).
    var glyphOverride: String? = nil
    /// Speedtest d'un trajet vu seul : pastille compacte plutôt que marqueur.
    var isTripSpeedDot: Bool = false
    /// Point de couverture d'un trajet vu seul : sa mesure entière, pour la fiche.
    var tripPoint: TripPointDetail? = nil
    /// Nombre de photos publiques sur le site (antennes) → badge appareil-photo.
    var contributionPhotos: Int = 0
    /// Ce que la communauté a identifié (dès le zoom 12) → une coche verte, dorée ou violette.
    var identification: AntennaIdentification? = nil
    /// Le site porte de la 5G → anneau fin autour de la pastille.
    var has5G: Bool = false
    /// Longueur des lobes d'azimut, en points d'écran. 0 = pas de lobes. Croît
    /// avec le zoom : à z14 les sites sont serrés à l'écran et des lobes longs se
    /// recouvriraient ; plus on zoome, plus il y a de place pour les déployer.
    var azimuthReachPoints: CGFloat = 0
    /// Couleurs des opérateurs du site, dans l'ordre du backend. Une seule (ou
    /// zéro) → pastille unie ; plusieurs → camembert. N'est peuplé qu'en filtre
    /// « Tous » : sur un opérateur précis, le site n'a qu'une facette.
    var operatorTints: [Color] = []
    /// Rendu des azimuts choisi par l'utilisateur.
    var azimuthStyle: AzimuthStyle = .lobes
    /// Parmi `operatorTints`, lesquelles émettent en 5G — mêmes indices, donc
    /// l'arc d'un opérateur se dessine exactement au-dessus de sa part de
    /// camembert. Vide → anneau 5G classique d'une seule couleur.
    var fiveGTintIndices: [Int] = []
    /// Azimuts groupés par direction avec les couleurs des opérateurs qui la
    /// pointent. Vide → tous les azimuts prennent la couleur du site (cas
    /// mono-opérateur, ou backend qui n'émet pas encore le détail par facette).
    var azimuthBeams: [AzimuthBeam] = []
    /// Données d'un ami vivant (couche Amis) : pilote le rendu « Find My ».
    var friend: FriendAnnotationInfo? = nil
    /// Panne communautaire. Sur un marqueur `.communityOutage` elle pilote toute la pastille ;
    /// sur une antenne, elle n'ajoute qu'un badge — l'antenne reste l'antenne.
    var communityOutage: CommunityOutageMark? = nil
    /// Incident déclaré par l'opérateur sur ce point d'antenne. Badge SEULEMENT, et seulement
    /// filtre « Pannes » éteint : allumé, l'incident a son propre marqueur et le doubler d'un
    /// badge ferait compter deux fois la même coupure.
    var operatorIncident: OperatorIncidentMark? = nil
    /// Pointeur transitoire posé par une recherche de lieu. Ce n'est ni une
    /// antenne, ni une donnée métier : il vit uniquement dans l'état de scène de
    /// la carte et reste donc indépendant des couches et des filtres radio.
    var isSearchPin: Bool = false
    /// Marqueur de panne écarté de sa coordonnée (22 pt en diagonale) pour dégager le point
    /// d'antenne : seulement quand la couche Antennes est affichée. Sans antenne, ce décalage
    /// fixe à l'écran déplaçait la panne de plusieurs km au zoom large et la faisait glisser à
    /// chaque zoom (retour d'Alexandre du 11/11). Sur un même site, l'incident opérateur passe
    /// au-dessus de la panne signalée (cf. `SQMapKitMarkerView.operatorIncidentZPriority`), et deux
    /// pannes proches sans antenne s'écartent à l'horizontale (cf. `pairNudge`).
    var stepsAside: Bool = false
    /// Couleur de l'opérateur d'une panne, en petite pastille sur son marqueur : seulement
    /// en vue « Tous », où rien d'autre ne dit l'opérateur (choix d'Alexandre du 11/11).
    /// La couleur du marqueur reste celle de la gravité.
    var operatorDot: Color? = nil
    /// Écart horizontal, en points (+ à droite, − à gauche), d'une panne communautaire et d'un
    /// incident opérateur à 120 m ou moins l'un de l'autre, sans couche Antennes : les deux
    /// restent touchables (OUTAGE-MERGE §3, décision d'Alexandre du 11/11). 0 ailleurs.
    var pairNudge: CGFloat = 0
    /// Incident opérateur qui porte des pannes communautaires masquées : anneau autour de son
    /// marqueur (OUTAGE-MERGE §3). Le compte des membres est dans la fiche, pas sur la carte.
    var carriesCommunity: Bool = false
    /// Ce que VoiceOver lit à la place du titre et de la nature (ex. « Panne, Free Mobile, Lyon »).
    var spokenLabel: String? = nil
    /// Ce que VoiceOver lit à la place du sous-titre : les opérateurs par leur nom complet.
    var spokenSubtitle: String? = nil

    /// Étiquette VoiceOver du marqueur : sans elle, antennes/clusters/speedtests/
    /// amis/photos sont des éléments anonymes non lisibles (A11Y-03/T1-6).
    var accessibilityLabel: String {
        if let count = clusterCount, count > 1 {
            return String(localized: "Groupe de \(count) éléments. \(title)")
        }
        var parts = [title]
        if !subtitle.isEmpty { parts.append(subtitle) }
        if let metric, !metric.isEmpty { parts.append(metric) }
        if let identification { parts.append(identification.label) }
        if carriesCommunity { parts.append(String(localized: "Signalée aussi par la communauté")) }
        return parts.joined(separator: ", ")
    }

    static func == (lhs: MapAnnotationPayload, rhs: MapAnnotationPayload) -> Bool {
        lhs.id == rhs.id &&
        lhs.kind == rhs.kind &&
        lhs.title == rhs.title &&
        lhs.subtitle == rhs.subtitle &&
        lhs.coordinate.latitude == rhs.coordinate.latitude &&
        lhs.coordinate.longitude == rhs.coordinate.longitude &&
        lhs.metric == rhs.metric &&
        lhs.backendId == rhs.backendId &&
        lhs.details == rhs.details &&
        lhs.antennaId == rhs.antennaId &&
        lhs.clusterCount == rhs.clusterCount &&
        lhs.azimuths == rhs.azimuths &&
        lhs.showsAzimuths == rhs.showsAzimuths &&
        lhs.tint == rhs.tint &&
        lhs.communityObserved == rhs.communityObserved &&
        lhs.thumbnailURL == rhs.thumbnailURL &&
        lhs.showsPhotoDot == rhs.showsPhotoDot &&
        lhs.plannedStatus == rhs.plannedStatus &&
        lhs.glyphOverride == rhs.glyphOverride &&
        lhs.isTripSpeedDot == rhs.isTripSpeedDot &&
        lhs.tripPoint == rhs.tripPoint &&
        lhs.contributionPhotos == rhs.contributionPhotos &&
        lhs.identification == rhs.identification &&
        lhs.has5G == rhs.has5G &&
        lhs.azimuthReachPoints == rhs.azimuthReachPoints &&
        lhs.operatorTints == rhs.operatorTints &&
        lhs.azimuthStyle == rhs.azimuthStyle &&
        lhs.fiveGTintIndices == rhs.fiveGTintIndices &&
        lhs.azimuthBeams == rhs.azimuthBeams &&
        lhs.friend == rhs.friend &&
        lhs.communityOutage == rhs.communityOutage &&
        lhs.operatorIncident == rhs.operatorIncident &&
        lhs.isSearchPin == rhs.isSearchPin &&
        lhs.stepsAside == rhs.stepsAside &&
        lhs.operatorDot == rhs.operatorDot &&
        lhs.carriesCommunity == rhs.carriesCommunity &&
        lhs.pairNudge == rhs.pairNudge &&
        lhs.spokenLabel == rhs.spokenLabel &&
        lhs.spokenSubtitle == rhs.spokenSubtitle
    }
}

extension MapAnnotationPayload {
    static func searchPin(
        latitudeText: String,
        longitudeText: String,
        title: String,
        subtitle: String
    ) -> MapAnnotationPayload? {
        guard let latitude = Double(latitudeText),
              let longitude = Double(longitudeText),
              latitude.isFinite,
              longitude.isFinite,
              (-90.0...90.0).contains(latitude),
              (-180.0...180.0).contains(longitude),
              latitude != 0 || longitude != 0
        else { return nil }

        return MapAnnotationPayload(
            id: "searched-place-pin",
            kind: .customSite,
            title: title.isEmpty ? String(localized: "Lieu recherché") : title,
            subtitle: subtitle,
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            metric: nil,
            backendId: nil,
            details: nil,
            antennaId: nil,
            clusterCount: nil,
            azimuths: [],
            showsAzimuths: false,
            tint: SQColor.searchPin,
            glyphOverride: "mappin.circle.fill",
            isSearchPin: true
        )
    }

    var markerColor: Color {
        // La couleur registry de l'opérateur prime quand elle est connue
        // (antennes, sites communautaires).
        if let tint { return tint }
        if kind == .antenna {
            // TEL-MAP-02 : couleur de marque via la résolution tolérante SQBrand
            // (Orange/Free/SFR/Bouygues + ultramarins) au lieu d'une déduction par
            // sous-chaîne qui renvoyait Orange ET Free en rouge.
            return SQBrand.operatorColor(subtitle)
        }
        switch kind {
        case .speedtest:
            return speedtestColor(downloadMbps: firstNumber(in: title) ?? 0)
        case .photo: return SQColor.brandPink
        case .friend: return SQColor.brandBlue
        case .coverage:
            return coverageColor(rsrp: firstNumber(in: subtitle).map { -abs($0) })
        case .validation: return SQColor.brandGreen
        case .outage: return .red
        case .communityOutage: return communityOutage?.tint ?? OutageTint.down
        case .planned: return SQColor.brandBlue
        case .session: return SQColor.brandOrange
        case .antenna: return .red
        case .communitySite: return SQColor.brandPink
        // Site pointé à la main : rose communautaire quand l'opérateur saisi n'a
        // pas pu être résolu en couleur de marque (`tint` absent).
        case .customSite: return SQColor.brandPink
        }
    }

    func firstNumber(in text: String) -> Double? {
        let pattern = #"[-+]?\d+(?:[.,]\d+)?"#
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        return Double(text[range].replacingOccurrences(of: ",", with: "."))
    }

    /// Échelle unique (`SQQualityScale`), la même que le web et Android.
    func speedtestColor(downloadMbps: Double) -> Color {
        SQNetworkColors.speedColor(downloadMbps)
    }

    /// Même échelle RSRP que la carte Signal, garde-fou « pas de mesure » compris.
    func coverageColor(rsrp: Double?) -> Color {
        SQNetworkColors.rsrpColor(rsrp)
    }
}

extension AndroidCustomSiteMarker {
    /// Couleur de l'opérateur du site.
    ///
    /// `radio.operator` porte le plus souvent une CLÉ de registre (« TANGO_LU »,
    /// « POST_LU ») que seul le registre du marché sait colorier — `SQBrand`, qui
    /// ne connaît que la France, les rendait toutes en gris neutre. Quelques
    /// saisies gardent un nom libre (« BH Mobile ») : `operatorKey`, quand le
    /// backend l'émet, donne alors la clé exacte, sinon on retombe sur la
    /// résolution tolérante par nom.
    func operatorTint(resolve registryColor: (String) -> Color) -> Color? {
        if let key = operatorKey, !key.isEmpty { return registryColor(key) }
        guard let name = radio?.operatorName, !name.isEmpty else { return nil }
        // Une clé de registre est en majuscules sans espace : la distinguer d'un
        // nom libre évite d'interroger le registre pour rien.
        let looksLikeKey = name == name.uppercased() && !name.contains(" ")
        return looksLikeKey ? registryColor(name) : SQBrand.operatorColor(name)
    }
}
