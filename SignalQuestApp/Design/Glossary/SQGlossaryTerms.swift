import SwiftUI

// Contenu généré depuis la liste relue des termes (Lot 3c) : une phrase simple,
// un exemple et, quand elle aide, une échelle bon / moyen / faible. Les textes
// sont des littéraux, donc extraits dans le catalogue comme le reste de l’app.

/// Familles de termes, dans l’ordre de l’écran « Aide et glossaire ».
enum SQGlossaryGroup: String, CaseIterable, Identifiable {
    case network, measurement, antennas, contributions, security

    var id: String { rawValue }

    var title: String {
        switch self {
        case .network: return String(localized: "Réseau et radio")
        case .measurement: return String(localized: "Mesures")
        case .antennas: return String(localized: "Antennes et carte")
        case .contributions: return String(localized: "Contributions et jeu")
        case .security: return String(localized: "Sécurité et Sentinelle")
        }
    }
}

/// Un terme technique expliqué par un ⓘ et dans le glossaire du Profil.
enum SQTerm: String, CaseIterable, Identifiable {
    // Réseau et radio
    case rsrp
    case rsrq
    case snr
    case cellIdentifiers
    case plmn
    case band
    case fiveGModes
    case channelNumber
    case carrierAggregation
    case timingAdvance
    // Mesures
    case download
    case upload
    case latency
    case jitter
    case packetLoss
    case loadedLatency
    case testServer
    case ipOperator
    // Antennes et carte
    case sector
    case azimuth
    case tilt
    case siteSharing
    case anfr
    case whiteZone
    // Contributions et jeu
    case driveTest
    case coverageSession
    case identification
    case validation
    case points
    case quests
    case territories
    case networkPulse
    // Sécurité et Sentinelle
    case endToEndEncryption
    case encryptionKey
    case twoFactor
    case sentinelle
    case webhook

    var id: String { rawValue }

    var group: SQGlossaryGroup {
        switch self {
        case .rsrp, .rsrq, .snr, .cellIdentifiers, .plmn, .band, .fiveGModes, .channelNumber, .carrierAggregation,
             .timingAdvance: return .network
        case .download, .upload, .latency, .jitter, .packetLoss, .loadedLatency, .testServer, .ipOperator: return .measurement
        case .sector, .azimuth, .tilt, .siteSharing, .anfr, .whiteZone: return .antennas
        case .driveTest, .coverageSession, .identification, .validation, .points, .quests, .territories, .networkPulse: return .contributions
        case .endToEndEncryption, .encryptionKey, .twoFactor, .sentinelle, .webhook: return .security
        }
    }

    /// Termes proposés en fin d’explication, pour aller plus loin.
    var related: [SQTerm] {
        switch self {
        case .rsrp: return [.rsrq, .snr, .band]
        case .rsrq: return [.rsrp, .snr]
        case .snr: return [.rsrp, .rsrq]
        case .cellIdentifiers: return [.identification, .sector]
        case .plmn: return [.ipOperator]
        case .band: return [.channelNumber, .carrierAggregation, .fiveGModes]
        case .fiveGModes: return [.band]
        case .channelNumber: return [.band, .carrierAggregation]
        case .carrierAggregation: return [.band, .channelNumber]
        case .timingAdvance: return [.sector, .cellIdentifiers]
        case .download: return [.upload, .latency, .testServer]
        case .upload: return [.download, .latency]
        case .latency: return [.jitter, .loadedLatency, .packetLoss]
        case .jitter: return [.latency, .packetLoss]
        case .packetLoss: return [.latency, .jitter]
        case .loadedLatency: return [.latency, .jitter]
        case .testServer: return [.download, .latency]
        case .ipOperator: return [.plmn]
        case .sector: return [.azimuth, .tilt]
        case .azimuth: return [.sector, .tilt]
        case .tilt: return [.sector, .azimuth]
        case .siteSharing: return [.whiteZone, .anfr]
        case .anfr: return [.siteSharing]
        case .whiteZone: return [.siteSharing]
        case .driveTest: return [.download, .coverageSession]
        case .coverageSession: return [.driveTest, .rsrp]
        case .identification: return [.validation, .cellIdentifiers]
        case .validation: return [.identification, .points]
        case .points: return [.quests, .territories]
        case .quests: return [.points]
        case .territories: return [.points]
        case .networkPulse: return [.download, .rsrp]
        case .endToEndEncryption: return [.encryptionKey]
        case .encryptionKey: return [.endToEndEncryption]
        case .twoFactor: return []
        case .sentinelle: return [.webhook, .latency]
        case .webhook: return [.sentinelle]
        }
    }

    var entry: SQGlossaryEntry {
        switch self {
        case .rsrp:
            return SQGlossaryEntry(
                title: String(localized: "Puissance du signal (RSRP)"),
                definition: String(localized: "La force du signal 4G ou 5G reçu de l’antenne, en dBm. Plus le chiffre est proche de zéro, plus le signal est fort : −80 dBm vaut mieux que −110 dBm."),
                example: String(localized: "À −95 dBm, la navigation reste fluide ; sous −110 dBm, les pages peinent à charger."),
                scale: [
                    (String(localized: "−80 dBm et plus"), String(localized: "excellent, même à l’intérieur")),
                    (String(localized: "−80 à −90 dBm"), String(localized: "bon, fluide dans la plupart des lieux")),
                    (String(localized: "−90 à −100 dBm"), String(localized: "correct, parfois fragile à l’intérieur")),
                    (String(localized: "−100 à −110 dBm"), String(localized: "faible, le débit baisse")),
                    (String(localized: "sous −110 dBm"), String(localized: "très faible, coupures probables")),
                ],
                related: related
            )
        case .rsrq:
            return SQGlossaryEntry(
                title: String(localized: "Qualité du signal (RSRQ)"),
                definition: String(localized: "La propreté du signal reçu, en dB : elle baisse quand la cellule est chargée ou brouillée par ses voisines. Proche de zéro, c’est bon."),
                example: String(localized: "Un signal fort mais un RSRQ bas, c’est souvent une antenne saturée à l’heure de pointe."),
                // Seuils du contrat commun quality-scale-v3, ceux des couleurs de la carte (choix du 15/12).
                scale: [
                    (String(localized: "−9 dB et plus"), String(localized: "excellent")),
                    (String(localized: "−9 à −12 dB"), String(localized: "bon")),
                    (String(localized: "−12 à −15 dB"), String(localized: "moyen")),
                    (String(localized: "−15 à −19 dB"), String(localized: "faible, la cellule est chargée")),
                    (String(localized: "sous −19 dB"), String(localized: "critique, saturée ou brouillée")),
                ],
                related: related
            )
        case .snr:
            return SQGlossaryEntry(
                title: String(localized: "Signal sur bruit (SINR)"),
                definition: String(localized: "L’écart entre le signal utile et le bruit plus les interférences des cellules voisines, en dB. Plus il est élevé, plus le téléphone peut monter en débit."),
                // Seuils du contrat commun quality-scale-v3, ceux des couleurs de la carte (choix du 15/12).
                scale: [
                    (String(localized: "20 dB et plus"), String(localized: "excellent")),
                    (String(localized: "13 à 20 dB"), String(localized: "bon")),
                    (String(localized: "5 à 13 dB"), String(localized: "moyen")),
                    (String(localized: "0 à 5 dB"), String(localized: "faible")),
                    (String(localized: "sous 0 dB"), String(localized: "critique, le bruit domine")),
                ],
                related: related
            )
        case .cellIdentifiers:
            return SQGlossaryEntry(
                title: String(localized: "Identifiants de cellule"),
                definition: String(localized: "Les numéros qui désignent une antenne : l’eNB (4G) ou le gNB (5G) repère le site, le CI une cellule précise, le PCI la distingue de ses voisines, le TAC indique sa zone de rattachement."),
                example: String(localized: "iOS ne donne pas ces numéros aux apps : ils viennent de l’app Android ou de la communauté."),
                related: related
            )
        case .plmn:
            return SQGlossaryEntry(
                title: String(localized: "Code opérateur (MCC-MNC)"),
                definition: String(localized: "Le code d’un réseau mobile : le pays (MCC, 208 pour la France) suivi de l’opérateur (MNC)."),
                example: String(localized: "208-01 Orange, 208-10 SFR, 208-15 Free Mobile, 208-20 Bouygues Telecom."),
                related: related
            )
        case .band:
            return SQGlossaryEntry(
                title: String(localized: "Bande de fréquences"),
                definition: String(localized: "La plage de fréquences utilisée par une cellule, notée B en 4G et n en 5G. Les basses fréquences portent loin et traversent les murs ; les hautes offrent plus de débit sur une zone plus petite."),
                example: String(localized: "B20 = 800 MHz, idéale à la campagne ; n78 = 3 500 MHz, la 5G rapide des villes."),
                related: related
            )
        case .fiveGModes:
            return SQGlossaryEntry(
                title: String(localized: "5G NSA et 5G SA"),
                definition: String(localized: "En 5G NSA, la 5G s’appuie sur une connexion 4G qui reste active : le téléphone affiche 5G, mais l’ancre est en 4G. En 5G SA (autonome), tout passe par la 5G."),
                example: String(localized: "Une mesure 5G NSA contient souvent deux cellules : l’ancre 4G et la cellule 5G."),
                related: related
            )
        case .channelNumber:
            return SQGlossaryEntry(
                title: String(localized: "Numéro de canal (EARFCN, NR-ARFCN)"),
                definition: String(localized: "Le numéro qui désigne la fréquence exacte d’une cellule : l’EARFCN en 4G, le NR-ARFCN en 5G. On en déduit sa bande."),
                example: String(localized: "EARFCN 6300 : bande B20, 800 MHz."),
                related: related
            )
        case .carrierAggregation:
            return SQGlossaryEntry(
                title: String(localized: "Agrégation de porteuses"),
                definition: String(localized: "Le téléphone utilise plusieurs fréquences d’une même antenne à la fois pour additionner leurs débits. La porteuse principale (PCell) tient la connexion, les secondaires (SCell) ajoutent du débit."),
                example: String(localized: "En 4G+, B3, B7 et B20 peuvent être agrégées."),
                related: related
            )
        case .timingAdvance:
            return SQGlossaryEntry(
                title: String(localized: "Timing Advance (TA)"),
                definition: String(localized: "Le décalage que l’antenne impose au téléphone pour compenser le temps de trajet du signal. Il donne la distance à l’antenne, environ 78 m par pas en 4G."),
                example: String(localized: "TA 5 : environ 390 m de l’antenne. iOS ne le lit pas : il vient des mesures Android."),
                related: related
            )
        case .download:
            return SQGlossaryEntry(
                title: String(localized: "Réception"),
                definition: String(localized: "Le débit descendant : la vitesse à laquelle ton téléphone reçoit des données (vidéos, pages web, mises à jour)."),
                scale: [
                    (String(localized: "100 Mb/s et plus"), String(localized: "tout est fluide, même la 4K")),
                    (String(localized: "10 à 30 Mb/s"), String(localized: "vidéo HD correcte")),
                    (String(localized: "moins de 3 Mb/s"), String(localized: "navigation lente")),
                ],
                related: related
            )
        case .upload:
            return SQGlossaryEntry(
                title: String(localized: "Envoi"),
                definition: String(localized: "Le débit montant : la vitesse à laquelle ton téléphone envoie des données (photos, appels vidéo, sauvegardes)."),
                scale: [
                    (String(localized: "20 Mb/s et plus"), String(localized: "envois rapides")),
                    (String(localized: "3 à 10 Mb/s"), String(localized: "appel vidéo correct")),
                    (String(localized: "moins de 1 Mb/s"), String(localized: "envois très lents")),
                ],
                related: related
            )
        case .latency:
            return SQGlossaryEntry(
                title: String(localized: "Latence (ping)"),
                definition: String(localized: "Le temps d’un aller-retour entre ton téléphone et le serveur, en millisecondes. Elle compte pour les appels, la visio et les jeux."),
                scale: [
                    (String(localized: "moins de 30 ms"), String(localized: "réactif")),
                    (String(localized: "30 à 100 ms"), String(localized: "correct")),
                    (String(localized: "plus de 100 ms"), String(localized: "décalage perceptible")),
                ],
                related: related
            )
        case .jitter:
            return SQGlossaryEntry(
                title: String(localized: "Gigue"),
                definition: String(localized: "La variation de la latence d’un paquet à l’autre. Une gigue élevée hache la voix et la vidéo en direct."),
                scale: [
                    (String(localized: "moins de 10 ms"), String(localized: "stable")),
                    (String(localized: "10 à 30 ms"), String(localized: "acceptable")),
                    (String(localized: "plus de 30 ms"), String(localized: "appels hachés")),
                ],
                related: related
            )
        case .packetLoss:
            return SQGlossaryEntry(
                title: String(localized: "Perte de paquets"),
                definition: String(localized: "La part des données qui n’arrivent jamais et doivent être renvoyées. Au-delà de 1 pour cent, les appels coupent et les pages se bloquent."),
                scale: [
                    (String(localized: "aucune"), String(localized: "parfait")),
                    (String(localized: "moins de 1 pour cent"), String(localized: "à peine sensible")),
                    (String(localized: "plus de 2 pour cent"), String(localized: "coupures fréquentes")),
                ],
                related: related
            )
        case .loadedLatency:
            return SQGlossaryEntry(
                title: String(localized: "Latence sous charge (bufferbloat)"),
                definition: String(localized: "La latence mesurée pendant qu’un téléchargement ou un envoi sature la connexion. Si elle grimpe bien au-dessus de la latence au repos, les files d’attente du réseau gonflent : c’est le bufferbloat."),
                example: String(localized: "20 ms au repos, 250 ms pendant un téléchargement : la visio hachera dès qu’un fichier arrive."),
                related: related
            )
        case .testServer:
            return SQGlossaryEntry(
                title: String(localized: "Serveur de mesure"),
                definition: String(localized: "Le serveur avec lequel le speedtest échange des données. Un serveur proche et bien raccordé mesure ton réseau mobile, pas le chemin vers un serveur lointain."),
                related: related
            )
        case .ipOperator:
            return SQGlossaryEntry(
                title: String(localized: "Opérateur deviné par l’adresse IP"),
                definition: String(localized: "iOS ne dit pas aux apps quel réseau sert le téléphone : SignalQuest reconnaît l’opérateur à l’adresse Internet utilisée. En itinérance ou sous VPN, cette estimation peut se tromper."),
                related: related
            )
        case .sector:
            return SQGlossaryEntry(
                title: String(localized: "Secteur"),
                definition: String(localized: "La partie d’un site qui arrose une direction. Un pylône porte souvent trois secteurs, un tous les 120°."),
                related: related
            )
        case .azimuth:
            return SQGlossaryEntry(
                title: String(localized: "Azimut"),
                definition: String(localized: "La direction vers laquelle pointe un secteur, en degrés depuis le nord : 0° au nord, 90° à l’est, 180° au sud, 270° à l’ouest."),
                related: related
            )
        case .tilt:
            return SQGlossaryEntry(
                title: String(localized: "Tilt"),
                definition: String(localized: "L’inclinaison d’une antenne vers le bas. Elle concentre le signal sur la zone à couvrir au lieu de l’envoyer vers l’horizon."),
                related: related
            )
        case .siteSharing:
            return SQGlossaryEntry(
                title: String(localized: "Mutualisation"),
                definition: String(localized: "Plusieurs opérateurs partagent le même support, voire les mêmes antennes. Sur un site partagé, l’opérateur qui l’exploite peut différer du tien."),
                example: String(localized: "Si l’opérateur affiché pour un site partagé te semble faux, tu peux le signaler depuis sa fiche."),
                related: related
            )
        case .anfr:
            return SQGlossaryEntry(
                title: String(localized: "Registre officiel des antennes (ANFR)"),
                definition: String(localized: "Chaque pays publie le registre de ses antennes autorisées : l’ANFR en France, ISED au Canada, l’OFCOM en Suisse… SignalQuest y lit leurs technologies et leurs dates de mise en service."),
                example: String(localized: "Sans registre public, comme au Luxembourg, la carte montre les sites ajoutés par la communauté."),
                related: related
            )
        case .whiteZone:
            return SQGlossaryEntry(
                title: String(localized: "Zone blanche"),
                definition: String(localized: "Un endroit sans couverture mobile correcte. Les sites du programme « zones blanches » y sont construits par un opérateur, qui les partage avec les autres."),
                related: related
            )
        case .driveTest:
            return SQGlossaryEntry(
                title: String(localized: "Drive Test"),
                definition: String(localized: "Des speedtests enchaînés automatiquement pendant un trajet, espacés selon la distance, jusqu’au plafond de données que tu choisis."),
                example: String(localized: "Tous les 500 m sur l’autoroute : la carte montre où ton opérateur tient la route."),
                related: related
            )
        case .coverageSession:
            return SQGlossaryEntry(
                title: String(localized: "Session de couverture"),
                definition: String(localized: "Un relevé continu du signal radio pendant un déplacement, enregistré avec l’app Android : iOS ne donne pas accès au signal radio."),
                related: related
            )
        case .identification:
            return SQGlossaryEntry(
                title: String(localized: "Identification"),
                definition: String(localized: "Relier une cellule captée par un téléphone à l’antenne réelle sur la carte. Elle devient publique et rapporte des points."),
                related: related
            )
        case .validation:
            return SQGlossaryEntry(
                title: String(localized: "Validation"),
                definition: String(localized: "Confirmer qu’une identification faite par un autre membre est juste. Plus une identification reçoit de validations, plus elle est fiable."),
                related: related
            )
        case .points:
            return SQGlossaryEntry(
                title: String(localized: "Points"),
                definition: String(localized: "Ce que rapportent tes contributions : mesures, identifications, validations et quêtes. Ils font monter ton niveau et ton rang dans les classements."),
                related: related
            )
        case .quests:
            return SQGlossaryEntry(
                title: String(localized: "Quêtes"),
                definition: String(localized: "Des défis à accomplir, comme mesurer un nouveau lieu ou valider des antennes, qui rapportent des points ; certaines durent une saison."),
                related: related
            )
        case .territories:
            return SQGlossaryEntry(
                title: String(localized: "Conquête"),
                definition: String(localized: "La carte découpée en carrés que les mesures de la communauté font passer de vierge à observé, fiable puis complet."),
                related: related
            )
        case .networkPulse:
            return SQGlossaryEntry(
                title: String(localized: "Pouls réseau"),
                definition: String(localized: "Le résumé des mesures récentes de la communauté autour de toi : débit médian, signal moyen et meilleur opérateur de la zone."),
                related: related
            )
        case .endToEndEncryption:
            return SQGlossaryEntry(
                title: String(localized: "Chiffrement de bout en bout"),
                definition: String(localized: "Tes messages sont chiffrés sur ton appareil et déchiffrés sur celui de tes correspondants : nos serveurs ne stockent que du contenu illisible. Dans une conversation au chiffrement actuel, cela couvre aussi les photos, les vocaux et les fichiers, et les clés sont créées sur ton appareil, pas sur nos serveurs."),
                related: related
            )
        case .encryptionKey:
            return SQGlossaryEntry(
                title: String(localized: "Clé de chiffrement"),
                definition: String(localized: "La clé qui ouvre tes conversations chiffrées. Elle est créée sur ton appareil. Sans elle, les messages chiffrés ne peuvent pas être lus : l’historique se retrouve avec ton trousseau iCloud ou en confirmant « C’est moi » depuis un autre de tes appareils. Seul l’ancien chiffrement demande encore un mot de passe distinct de celui de ton compte."),
                related: related
            )
        case .twoFactor:
            return SQGlossaryEntry(
                title: String(localized: "Double authentification (2FA)"),
                definition: String(localized: "En plus du mot de passe, un code à usage unique généré par une application d’authentification. Un mot de passe volé ne suffit plus pour entrer dans ton compte."),
                related: related
            )
        case .sentinelle:
            return SQGlossaryEntry(
                title: String(localized: "Sentinelle"),
                definition: String(localized: "Surveille en continu une connexion, comme ta box, depuis nos serveurs : chaque minute, même téléphone éteint. Coupures, latence et incidents te sont signalés."),
                related: related
            )
        case .webhook:
            return SQGlossaryEntry(
                title: String(localized: "Webhook"),
                definition: String(localized: "Une adresse web, par exemple un salon Discord, où Sentinelle envoie ses alertes automatiquement."),
                related: related
            )
        }
    }
}
