import Foundation

/// Catalogue de filtres carte spécifique au marché (pays).
///
/// Porté du client Android (`MarketFrequencyBands`, `AntennaSharingFilter`,
/// `MapTechnologyFormatter`). Permet aux sections « Technologies », « Partage »
/// et « Bandes » de la feuille de filtres de s'adapter à 100 % au pays
/// sélectionné, avec un **repli européen** pour les marchés communautaires sans
/// définition dédiée (Allemagne, Italie, Espagne, Luxembourg…).
///
/// Les valeurs (`band`, `value` de techno/partage) restent les identifiants
/// canoniques côté filtre ; seuls les **libellés** affichés s'adaptent au marché
/// (ex. Amérique du Nord : « 4G » → « LTE »).
enum MapFilterCatalog {

    // MARK: - Bandes de fréquence

    /// Option de bande : numéro de bande 3GPP, libellé affiché, génération.
    struct BandOption: Hashable {
        let band: Int
        let label: String
        /// Génération radio ("4G" | "5G") — utile pour un filtrage croisé futur.
        let technology: String
    }

    /// Bandes par marché. Tout marché sans catalogue dédié retombe sur
    /// [`defaultEuropean`]. FR et DROM partagent les mêmes bandes ; BE/CH sont
    /// identiques au repli européen.
    static func bands(forMarket code: String) -> [BandOption] {
        switch normalize(code) {
        case "FR", "DROM": return franceBands
        // Les États-Unis partagent les bandes nord-américaines du Canada (B2, B4,
        // B5, B12, B13, B66, B71, n71…) : le repli européen ne les avait pas.
        case "CA", "US":   return canadaBands
        case "BE", "CH":   return defaultEuropean
        default:           return defaultEuropean
        }
    }

    /// France métropolitaine + DROM (mêmes attributions ARCEP).
    private static let franceBands: [BandOption] = [
        BandOption(band: 1, label: "B1/n1 (2100)", technology: "4G"),
        BandOption(band: 3, label: "B3 (1800)", technology: "4G"),
        BandOption(band: 7, label: "B7 (2600)", technology: "4G"),
        BandOption(band: 8, label: "B8 (900)", technology: "4G"),
        BandOption(band: 20, label: "B20 (800)", technology: "4G"),
        BandOption(band: 28, label: "B28/n28 (700)", technology: "4G"),
        BandOption(band: 78, label: "n78 (3500)", technology: "5G")
    ]

    /// Canada (attributions ISED — bandes nord-américaines, AWS, 600 MHz…).
    private static let canadaBands: [BandOption] = [
        BandOption(band: 2, label: "B2/n2 (1900)", technology: "4G"),
        BandOption(band: 4, label: "B4 (AWS)", technology: "4G"),
        BandOption(band: 5, label: "B5/n5 (850)", technology: "4G"),
        BandOption(band: 7, label: "B7/n7 (2600)", technology: "4G"),
        BandOption(band: 12, label: "B12/n12 (700)", technology: "4G"),
        BandOption(band: 13, label: "B13/n13 (700)", technology: "4G"),
        BandOption(band: 14, label: "B14/n14 (700 PS)", technology: "4G"),
        BandOption(band: 17, label: "B17 (700)", technology: "4G"),
        BandOption(band: 26, label: "B26/n26 (850 ext)", technology: "4G"),
        BandOption(band: 29, label: "B29 (700 SDL)", technology: "4G"),
        BandOption(band: 30, label: "B30/n30 (2300)", technology: "4G"),
        BandOption(band: 41, label: "B41/n41 (2500 TDD)", technology: "4G"),
        BandOption(band: 42, label: "B42 (3500)", technology: "4G"),
        BandOption(band: 66, label: "B66/n66 (AWS-3)", technology: "4G"),
        BandOption(band: 70, label: "B70/n70 (AWS-4)", technology: "4G"),
        BandOption(band: 71, label: "B71/n71 (600)", technology: "4G"),
        BandOption(band: 77, label: "n77 (3800)", technology: "5G"),
        BandOption(band: 78, label: "n78 (3500)", technology: "5G")
    ]

    /// Bandes par défaut pour les marchés communautaires sans définition dédiée
    /// (Allemagne, Italie, Espagne, Pays-Bas…). Reflète les bandes utilisées en
    /// Europe par les principaux MNO. Identique à BE/CH.
    private static let defaultEuropean: [BandOption] = [
        BandOption(band: 1, label: "B1/n1 (2100)", technology: "4G"),
        BandOption(band: 3, label: "B3 (1800)", technology: "4G"),
        BandOption(band: 7, label: "B7 (2600)", technology: "4G"),
        BandOption(band: 8, label: "B8/n8 (900)", technology: "4G"),
        BandOption(band: 20, label: "B20 (800)", technology: "4G"),
        BandOption(band: 28, label: "B28/n28 (700)", technology: "4G"),
        BandOption(band: 38, label: "B38 (2600 TDD)", technology: "4G"),
        BandOption(band: 78, label: "n78 (3500)", technology: "5G")
    ]

    // MARK: - Partage / mutualisation d'antennes

    /// Option de partage : valeur de filtre, libellé en clair, une ligne d'explication, symbole SF.
    struct SharingOption: Hashable {
        let value: String
        let label: String
        var detail: String? = nil
        let icon: String
    }

    /// Catégories de partage par marché. Seule la métropole expose la
    /// mutualisation (ZB, leaders Crozon, ZTD).
    ///
    /// Les DROM figuraient ici, mais leur dataset ne porte ni `sharingType` ni
    /// `isZTD` — et le backend réserve explicitement ces filtres à `market === 'FR'`.
    /// Cocher n'importe laquelle de ces options en Martinique ou à La Réunion
    /// faisait donc disparaître TOUTES les antennes, sans rien expliquer. Le
    /// Canada a ses propres motifs ISED, non encore portés. Retour vide ⇒ la
    /// section « Partage » est masquée.
    static func sharing(forMarket code: String) -> [SharingOption] {
        switch normalize(code) {
        case "FR":
            return [
                // Des sigles (ZB, ZTD, « Bytel ») que seul un initié lit : en clair (audit du 16/12).
                SharingOption(value: "ZB", label: String(localized: "Zone blanche"),
                              detail: String(localized: "Site partagé du programme zones blanches"),
                              icon: "antenna.radiowaves.left.and.right"),
                SharingOption(value: "CROZON_LEADER_SFR", label: "Crozon · SFR",
                              detail: String(localized: "Réseau partagé avec Bouygues Telecom, site mené par SFR"),
                              icon: "arrow.triangle.branch"),
                SharingOption(value: "CROZON_LEADER_BOUYGUES", label: "Crozon · Bouygues Telecom",
                              detail: String(localized: "Réseau partagé avec SFR, site mené par Bouygues Telecom"),
                              icon: "arrow.triangle.branch"),
                SharingOption(value: "ZTD", label: String(localized: "Zones très denses"),
                              detail: String(localized: "Communes classées très denses par l’Arcep"),
                              icon: "building.2.fill")
            ]
        default:
            return []
        }
    }

    // MARK: - Technologies

    /// Option de technologie : valeur canonique (filtre) + libellé adapté.
    struct TechOption: Hashable {
        /// Valeur canonique du filtre : "2G" | "3G" | "4G" | "5G".
        let value: String
        /// Libellé affiché, adapté au marché (Canada, États-Unis, Corée : 4G → « LTE »).
        let label: String
    }

    /// Générations proposées (ordre croissant, comme historiquement sur iOS).
    /// Les libellés suivent le pays de la carte : au Canada, aux États-Unis et en
    /// Corée, la 4G s'affiche « LTE » ; valeur de filtre inchangée.
    static func technologies(forMarket code: String) -> [TechOption] {
        let vocabulary = NetworkVocabulary(marketCode: code)
        return ["2G", "3G", "4G", "5G"].map { TechOption(value: $0, label: vocabulary.label($0)) }
    }

    // MARK: - Helpers

    private static func normalize(_ code: String) -> String {
        code.trimmingCharacters(in: .whitespaces).uppercased()
    }
}
