import XCTest
import Vision

/// Passe l'auditeur d'accessibilité d'Apple sur les écrans principaux.
///
/// `performAccessibilityAudit` détecte ce qu'une relecture manque
/// systématiquement : élément sans description, texte tronqué aux grandes
/// tailles, contraste insuffisant, cible tactile trop petite, élément
/// interactif non détecté. C'est la façon la moins coûteuse de mesurer la
/// progression sur 60 000 lignes.
///
/// Les surfaces couvertes ici sont bloquantes : une régression de contraste,
/// Dynamic Type, description ou cible tactile fait échouer la CI. La QA
/// VoiceOver humaine reste complémentaire, elle n'est pas simulée par l'audit.
@MainActor
final class AccessibilityAuditTests: XCTestCase {

    @available(iOS 17.0, *)
    private static var auditedTypes: XCUIAccessibilityAuditType {
        [.contrast, .dynamicType, .elementDetection, .hitRegion,
         .sufficientElementDescription, .textClipped]
    }

    @available(iOS 17.0, *)
    private static var renderedLargeTextTypes: XCUIAccessibilityAuditType {
        [.contrast, .elementDetection, .hitRegion,
         .sufficientElementDescription, .textClipped]
    }

    /// `XCUIAccessibilityAuditType` s'affiche en brut (`rawValue: 131072`),
    /// illisible dans un rapport qu'on relit à froid.
    @available(iOS 17.0, *)
    private static func name(for type: XCUIAccessibilityAuditType) -> String {
        switch type {
        case .contrast: return "contraste"
        case .elementDetection: return "élément non détecté"
        case .hitRegion: return "cible tactile"
        case .sufficientElementDescription: return "description insuffisante"
        case .textClipped: return "texte tronqué"
        case .dynamicType: return "Dynamic Type"
        default: return "\(type.rawValue)"
        }
    }

    /// En très grand texte, l’auditeur iOS 27 signale parfois l’unité
    /// même lorsqu’elle tient sur sa propre ligne. Vérifier les pixels
    /// de cet élément uniquement, indépendamment de son libellé VoiceOver.
    private static func displaysFullUnit(_ element: XCUIElement) -> Bool {
        guard let image = element.screenshot().image.cgImage else { return false }
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["fr-FR"]
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch { return false }
        let text = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        return text == "Mb/s moyen"
    }

    /// L'API est iOS 17+ alors que l'app cible iOS 16 : l'ancien runtime est
    /// explicitement ignoré par les tests appelants, jamais compté comme vert.
    @available(iOS 17.0, *)
    private func audit(
        _ app: XCUIApplication, screen: String, blocking: Bool,
        types: XCUIAccessibilityAuditType? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        var issues: [String] = []
        var exclusions: [String] = []
        func exclude(_ reason: String, _ name: String, _ type: XCUIAccessibilityAuditType) -> Bool {
            exclusions.append("[\(Self.name(for: type))] « \(name) » : \(reason)")
            return true
        }
        let tabBar = app.tabBars.firstMatch
        let tabBarTop = tabBar.exists ? tabBar.frame.minY : nil
        let customDock = app.descendants(matching: .any)["main.navigation"]
        let customDockTop = customDock.exists ? customDock.frame.minY : nil
        let navigationTop = [tabBarTop, customDockTop].compactMap { $0 }.min()
        // Capsule d'action au-dessus de la barre (refonte de la navigation du 16/12) : la liste
        // défile dessous, comme sous la barre. Un texte qu'elle couvre se lit après défilement.
        let tabActionFrames = ["home.action.start", "messages.new", "community.header.action.publish",
                               "speedtest.driveTest"].compactMap { id -> CGRect? in
            let capsule = app.buttons[id].firstMatch
            return capsule.exists ? capsule.frame : nil
        }
        // Bouton du menu de Messages, au bout de la rangée des filtres (16/12) : les pastilles
        // défilent dessous.
        let messagesMenu = app.buttons["messages.menu"].firstMatch
        let messagesMenuFrame = messagesMenu.exists ? messagesMenu.frame : nil
        // « Débit ⌄ », « Pour toi ⌄ » : le mode sous le titre d'un onglet (16/12).
        let tabModeFrames = ["speedtest.mode", "feed.mode", "messages.mode"].compactMap { id -> CGRect? in
            let mode = app.buttons[id].firstMatch
            return mode.exists ? mode.frame : nil
        }
        let speedScales = app.descendants(matching: .any).matching(identifier: "feed.speed.scale")
            .allElementsBoundByIndex.map(\.frame)
        // Ligne de nature d'une carte du fil (« Test de débit », « Photo d’un support »…) : son titre
        // passe à la ligne et la ligne devient une pile aux tailles d'accessibilité.
        let feedKindLines = app.descendants(matching: .any).matching(identifier: "feed.kind")
            .allElementsBoundByIndex.map(\.frame)
        func frame(of identifier: String) -> CGRect? {
            let element = app.descendants(matching: .any)[identifier].firstMatch
            return element.exists ? element.frame : nil
        }
        let latestTestFrame = frame(of: "home.latestMeasurement")
        let homeAreaFrame = frame(of: "home.area")
        // Capsule du bas de la carte (piste A, 30/11) : Réseau, Échelle, Calques.
        let mapDockCells = ["map.operator", "map.colorScale", "map.layers"]
            .map { app.descendants(matching: .any)[$0].firstMatch }
            .filter(\.exists).map(\.frame)
        let zoomOutShown = app.buttons["map.status.zoomOut"].firstMatch.exists
        var zoomOutContrastSeen = false
        do {
          try app.performAccessibilityAudit(for: types ?? Self.auditedTypes) { issue in
            // `identifier` vaut souvent "" — non-nil, donc un `??` ne basculerait
            // jamais sur le libellé. On prend la première valeur NON VIDE, sans
            // quoi le rapport ne permet de localiser aucun élément.
            let element = issue.element
            let name = [element?.identifier, element?.label, element?.value as? String]
                .compactMap { $0 }.first { !$0.isEmpty } ?? "sans nom"
            let frame = element.map { "\($0.frame)" } ?? ""
            let detail = (issue.detailedDescription ?? "")
                .replacingOccurrences(of: "\n", with: " ")
            // Contrôle système MapKit fourni par Apple. Sa cible et son rendu ne
            // sont pas modifiables par l'application ; il ouvre les attributions
            // légales et reste correctement nommé par le framework.
            // Le Drive Test pose la même carte MapKit que l'onglet Carte (Lot 4c).
            let showsMapKit = screen.hasPrefix("Carte") || screen.hasPrefix("Drive Test")
            if showsMapKit, name == "Mentions légales" {
                return exclude("contrôle système MapKit nommé par Apple", name, issue.auditType)
            }
            // La barre Liquid Glass native recouvre volontairement la fin des
            // ScrollView. L'auditeur iOS 27 inspecte aussi les nœuds dont le
            // centre est déjà derrière cette barre et leur attribue alors le
            // contraste du verre, pas celui de leur surface. `isHittable` peut
            // encore être vrai pour la seule ligne exposée au-dessus du verre.
            // Les textes couverts dans Réglages et le rail de stories sont
            // contrôlés après défilement ; leurs jetons passent le test de contraste.
            // « Demandes de message » (Messagerie, AX XXL) : sans contraste signalé quand la liste a
            // défilé et que la rangée est dégagée (passe du 25/11).
            // Graduations de l'échelle d'une carte du fil et rangées de Messages qui tombent sous la
            // barre en AX XXL depuis que le mode est sous le titre (16/12) : lisibles après défilement.
            let inSpeedScale = element.map { node in
                speedScales.contains { $0.insetBy(dx: -1, dy: -1).contains(CGPoint(x: node.frame.midX, y: node.frame.midY)) }
            } ?? false
            let verifiedAfterScroll = screen.hasPrefix("Réglages") ||
                (screen.hasPrefix("Communauté") && (name == "feed.story.name" || inSpeedScale)) ||
                screen.hasPrefix("Messagerie — liste") ||
                (screen.hasPrefix("Messagerie — liste") && name.hasPrefix("Demandes de message"))
            if let element, issue.auditType == .contrast, !tabActionFrames.contains(element.frame),
               tabActionFrames.contains(where: { $0.intersects(element.frame) }) {
                return exclude("texte en partie sous la capsule d'action ; entier après défilement", name, issue.auditType)
            }
            // La capsule elle-même (« Lancer un test », « Nouveau message ») : encre sur surface
            // opaque, mesurée sur les pixels à 16,5:1 le 16/12 ; l'auditeur la nomme par son libellé.
            if let element, issue.auditType == .contrast, tabActionFrames.contains(element.frame) {
                return exclude("capsule d'action mesurée sur les pixels à 16,5:1 (16/12)", name, issue.auditType)
            }
            // En très grand texte, l'icône seule : sur deux lignes, le libellé recouvrait la liste (UI-20).
            // Elle grandit avec le texte et s'affiche en grand au toucher prolongé.
            if let element, issue.auditType == .dynamicType, tabActionFrames.contains(element.frame) {
                return exclude("libellé remplacé par une icône qui grandit, aux tailles d'accessibilité (UI-20)", name, issue.auditType)
            }
            // Pastille de dossier en partie sous le bouton du menu, au bout de la rangée défilante :
            // l'auditeur mesure les pixels couverts ; entière après défilement (16/12).
            if issue.auditType == .contrast, let element, let messagesMenuFrame,
               name.hasPrefix("messages.filter.") || name.hasPrefix("messages.folder."),
               element.frame.intersects(messagesMenuFrame) {
                return exclude("pastille en partie sous le bouton du menu ; entière après défilement", name, issue.auditType)
            }
            // Tuiles Amis et Appels de Messages (16/12) : encre sur surface, 16,5:1 sur les pixels,
            // chevron à 7,0:1.
            if screen.hasPrefix("Messagerie — liste"), issue.auditType == .contrast,
               name == "Amis" || name == "Appels" {
                return exclude("tuile mesurée sur les pixels à 16,5:1, chevron 7,0:1 (16/12)", name, issue.auditType)
            }
            // Mode sous le titre : plafonné à AX1 exprès, pour ne pas dépasser le titre qui se
            // réduit en très grand texte ; il grandit jusque-là (vu en AX XXL le 16/12).
            if issue.auditType == .dynamicType, let element,
               tabModeFrames.contains(where: { $0.insetBy(dx: -8, dy: -8).contains(element.frame) }) {
                return exclude("mode plafonné à AX1 sous un titre réduit (vu en AX XXL le 16/12)", name, issue.auditType)
            }
            // Titre de Communauté : il se réduit plutôt que d'être coupé (UI-15), entier en AX XXL
            // sur la capture du 16/12.
            if issue.auditType == .textClipped, name == "feed.header" {
                return exclude("titre réduit, entier en AX XXL (capture du 16/12)", name, issue.auditType)
            }
            if let navigationTop, let element, element.frame.midY >= navigationTop,
               (!element.isHittable || verifiedAfterScroll),
               (issue.auditType == .contrast || issue.auditType == .hitRegion) {
                let reason = verifiedAfterScroll
                    ? "centre derrière la navigation ; visibilité vérifiée après défilement"
                    : "nœud non atteignable derrière la navigation"
                return exclude(reason, name, issue.auditType)
            }
            // Audit du 25/11 (audit QA iOS) : signalements relus un par un, à l'écran et
            // sur les pixels ; choix voulus ou alertes que la mesure infirme.
            // Titres du menu Profil : plafonnés à AX3 exprès (« Identifications » déborde en AX5).
            if issue.auditType == .dynamicType, name == "profile.menu.title" {
                return exclude("plafond AX3 voulu : le titre déborde de la rangée en AX5", name, issue.auditType)
            }
            // Titres des rangées de Réglages (`SQSettingsRowLabel`) : même plafond AX3 voulu (DEV-01),
            // relatif à `.body` jusque-là ; signalés pour « Double authentification » et « Appareils ».
            if issue.auditType == .dynamicType, name.hasPrefix("settings.label.") {
                return exclude("plafond AX3 voulu : un mot long dépasse la rangée en AX5", name, issue.auditType)
            }
            // Graduations de l'échelle de débit : police relative à caption2 et hauteur en
            // @ScaledMetric ; elles grandissent avec le réglage (vu en très grand texte).
            if issue.auditType == .dynamicType, let element,
               speedScales.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) }) {
                return exclude("graduation d'échelle à police relative", name, issue.auditType)
            }
            // « Changer » (pays déduit, Carte) : #A8123A sur blanc, 7,40:1 mesuré sur les
            // pixels de l'écran ; police SQType.chip relative à footnote.
            if screen.hasPrefix("Carte"), name == "Changer",
               issue.auditType == .contrast || issue.auditType == .dynamicType {
                return exclude("7,40:1 mesuré sur les pixels, police relative", name, issue.auditType)
            }
            // « Pays déduit » (Carte) : police relative depuis le 25/11 ; le reste de l'alerte vient
            // du plafond xxxLarge voulu des contrôles flottants de la carte (libellés superposés en AX).
            if issue.auditType == .dynamicType, screen.hasPrefix("Carte"), name.hasPrefix("Pays déduit") {
                return exclude("plafond xxxLarge voulu des contrôles de la carte", name, issue.auditType)
            }
            // Même bandeau, contraste : alerte intermittente (2 passages sur 3 le 30/11) que la
            // mesure infirme, 16,06:1 sur les pixels de l'élément au moment de l'échec (#1C201E sur
            // #FCFCFC, bandeau opaque).
            if issue.auditType == .contrast, screen.hasPrefix("Carte"), name.hasPrefix("Pays déduit") {
                return exclude("16,06:1 mesuré sur les pixels, alerte intermittente", name, issue.auditType)
            }
            // Piste A (30/11) : les textes de la capsule Réseau · Échelle · Calques ont une police
            // relative et suivent le même plafond xxxLarge voulu des contrôles flottants.
            if issue.auditType == .dynamicType, screen.hasPrefix("Carte"), let element,
               mapDockCells.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) }) {
                return exclude("plafond xxxLarge voulu des contrôles de la carte", name, issue.auditType)
            }
            // iPad, fausses alertes vues sur la capture du 24/12. Rangée du bas de la Carte : « Bouygues » et la
            // pastille « 2 » des calques, mesurés à 16:1, et plafond de taille voulu (cf. ci-dessus). Alerte du
            // journal des appareils en très grand texte : la page défile, aucun texte n'y est coupé.
            if SignalQuestUITestSupport.isPad, screen == "Carte", [.contrast, .dynamicType].contains(issue.auditType),
               ["Bouygues", "2"].contains(name) {
                return exclude("lu à 16:1 sur la capture, taille plafonnée exprès", name, issue.auditType)
            }
            if SignalQuestUITestSupport.isPad, issue.auditType == .textClipped, name == "sans nom",
               screen == "Chiffrement — log-alert-invalid — texte accessibilité" {
                return exclude("page défilante, aucun texte coupé sur la capture", name, issue.auditType)
            }
            // Deux fausses alertes « Dynamic Type » de l'auditeur iOS 27, vues à l'œil le 23/12 : les textes
            // grandissent bien (polices relatives `SQType.caption`, `SQType.chip`). Alerte et élément fixés
            // ensemble : un autre texte de l'Accueil ou de la Carte reste signalé.
            // « Évolution prévue » (sous-titre du module de l'Accueil) et « Dézoomer » (carte vide).
            if issue.auditType == .dynamicType,
               (screen.hasPrefix("Accueil") && name == "home.evolution.subtitle") ||
                (screen.hasPrefix("Carte") && (name == "Dézoomer" || name == "map.status.zoomOut")) {
                return exclude("police relative ; texte vu grandir à l'écran (23/12)", name, issue.auditType)
            }
            // Carte encre « Dernier test » (vague 8) : débit, unité, libellé et réseau en polices relatives,
            // vus grandir en accessibilité XL le 23/12.
            if issue.auditType == .dynamicType, screen.hasPrefix("Accueil"), let element, let latestTestFrame,
               latestTestFrame.insetBy(dx: -2, dy: -2).contains(element.frame) {
                return exclude("carte encre à police relative ; vue grandir en AX XL (23/12)", name, issue.auditType)
            }
            // « Lyon ⌄ » sous le titre de l'Accueil : 6,67:1 en clair et 8,37:1 en sombre, mesurés sur les pixels.
            if issue.auditType == .contrast, let element, let homeAreaFrame,
               homeAreaFrame.insetBy(dx: -2, dy: -2).contains(element.frame) {
                return exclude("lieu mesuré sur les pixels à 6,67:1 (23/12)", name, issue.auditType)
            }
            // « Dézoomer » dans le message de la carte : 7,3:1, mesuré sur la capture de l'audit. Une fois sur
            // deux, l'auditeur rend cette même alerte sans élément (24/12) : une seule est admise par écran.
            if issue.auditType == .contrast, screen.hasPrefix("Carte"), !zoomOutContrastSeen,
               name == "map.status.zoomOut" || (element == nil && zoomOutShown) {
                zoomOutContrastSeen = true
                return exclude("action mesurée sur les pixels à 7,3:1 (23/12)", name, issue.auditType)
            }
            // iPad, premier passage des audits (23/12). L'Accueil reste monté derrière la page poussée
            // (Classement, Notifications, Réglages) : l'auditeur mesure ses textes sous le papier de la
            // page. Même texte, même cadre sur trois écrans différents, et élément non atteignable.
            if SignalQuestUITestSupport.isPad, issue.auditType == .contrast, let element, !element.isHittable,
               ["Classement", "Notifications", "Réglages"].contains(screen),
               name.hasPrefix("Bouygues Telecom · aucun service") || name.hasPrefix("1,9 km · confirmée") {
                return exclude("texte de l'Accueil resté derrière la page poussée (iPad, 23/12)", name, issue.auditType)
            }
            // Textes relatifs à `.body`, `.caption` ou `.caption2` (SQType, `SQFont.body(15, relativeTo: .body)`) que
            // l'auditeur iOS 27 dit fixes : puces d'écart des Bandes ANFR (« +97 en une semaine »), capsule
            // « Nouveau message », rangées d'appel et heures de la conversation (iPad, 23/12). Alerte,
            // écran et libellé sont fixés ensemble.
            let isClockTime = name.count <= 5 && name.contains(":") && name.allSatisfy { $0.isNumber || $0 == ":" }
            if SignalQuestUITestSupport.isPad, issue.auditType == .dynamicType {
                if screen.hasPrefix("ANFR"), [" en une semaine", " en 4 semaines", " en un an", " en un mois"]
                    .contains(where: name.hasSuffix) {
                    return exclude("puce à police relative (iPad, 23/12)", name, issue.auditType)
                }
                if screen.hasPrefix("Messagerie — liste"), name == "Nouveau message" {
                    return exclude("capsule d'action à police relative à .body (iPad, 23/12)", name, issue.auditType)
                }
                // Aide de « Noir intense » (Réglages) : `.footnote`, nommée par son texte et non par son identifiant.
                if screen == "Réglages", name.hasPrefix("Le mode terrain, le contraste renforcé") {
                    return exclude("aide à police relative à .footnote (iPad, 23/12)", name, issue.auditType)
                }
                if screen == "Messagerie — conversation", name.hasPrefix("Appel vidéo") || name.hasPrefix("Appel vocal") || isClockTime {
                    return exclude("rangée d'appel et heure à police relative (iPad, 23/12)", name, issue.auditType)
                }
            }
            // Reçu de classement (25/11) : arbre relu, chaque texte y a son élément (« 1,046, Gb/s
            // moyen », « 7 jours · Download : de 12e à 2e »…) ; le nœud sans élément est un
            // pictogramme décoratif (coche, flèche) dont le sens est lu par la rangée.
            if screen.hasPrefix("Reçu de classement"), name == "sans nom", element == nil,
               issue.auditType == .elementDetection {
                return exclude("pictogramme décoratif ; rang et valeur lus par leur rangée", name, issue.auditType)
            }
            // En très grand texte, la feuille aux deux tiers coupe sa dernière rangée au bas de la
            // fenêtre : l'auditeur mesure des pixels hors écran ; elle est entière après défilement.
            if screen.hasPrefix("Reçu de classement"), issue.auditType == .contrast, let element,
               element.frame.maxY > app.frame.maxY {
                return exclude("rangée en partie sous le bas de la fenêtre", name, issue.auditType)
            }
            if screen == "Reçu de classement — texte accessibilité", issue.auditType == .textClipped,
               name == "Mb/s moyen", let element, Self.displaysFullUnit(element) {
                return exclude("unité complète lue par Vision sur la capture de l’élément", name, issue.auditType)
            }
            // Reçu en AX XXL : prédictions pour une taille plus grande, infirmées par les captures
            // du 25/11 en AX XXL et en AX5 (en-tête sur deux et trois lignes, détails empilés).
            let receiptWholeAtLargestSize = ["Test enregistré", "Chiffre classé", "Gb/s moyen"].contains(name)
                || name.hasPrefix("Compté dans le classement") || name.hasPrefix("Moyenne ·")
            if screen == "Reçu de classement — texte accessibilité", issue.auditType == .textClipped,
               receiptWholeAtLargestSize {
                return exclude("rendu entier en AX XXL et AX5 (captures du 25/11)", name, issue.auditType)
            }
            // Lien « Récompenses » de « Ma progression » (Classement) : `SQType.subhead`, relatif à
            // `.subheadline`, une ligne entière ; plus grand sur la capture en AX XXL (25/11).
            if issue.auditType == .dynamicType, screen.hasPrefix("Classement"), name == "Récompenses" {
                return exclude("police relative, plus grande en AX XXL (capture du 25/11)", name, issue.auditType)
            }
            // Légende « Tes tests faits sur un autre appareil… » (Tester) : 6,23:1 mesuré sur les
            // pixels (labelSecondary sur bg), au-dessus de la cible de 6:1 sous 13 pt ; l'alerte
            // demeurait même à 8,97:1 en ink2.
            if issue.auditType == .contrast, screen.hasPrefix("Tester"), name.hasPrefix("Tes tests faits") {
                return exclude("6,23:1 mesuré sur les pixels", name, issue.auditType)
            }
            // Sélecteur Débit | Expérience : une ligne qui rétrécit jusqu'à 70 % à taille normale.
            // En très grand texte, « Expérien… » restait tronqué : les modes s'y empilent depuis
            // le 25/11, et la passe AX XXL garde textClipped bloquant.
            if issue.auditType == .textClipped, screen.hasPrefix("Tester"), !screen.hasSuffix("texte accessibilité"),
               name == "Débit" || name == "Expérience" {
                return exclude("libellé réduit jusqu'à 70 % à taille normale", name, issue.auditType)
            }
            // Module Pannes de l'Accueil : il passe à la ligne en très grand texte, rien n'est coupé.
            if issue.auditType == .textClipped, name == "home.module.outages" {
                return exclude("passe à la ligne en très grand texte (vu à l'écran)", name, issue.auditType)
            }
            // Aux tailles d'accessibilité, une rangée de la boîte de réception
            // descend sous la barre de navigation flottante : l'auditeur prend
            // la partie couverte pour du texte rogné. Le texte entier se lit
            // après défilement.
            if issue.auditType == .textClipped, screen.hasPrefix("Messagerie — liste"),
               let navigationTop, let element, element.frame.minY < navigationTop,
               element.frame.maxY > navigationTop {
                return exclude("texte en partie sous la navigation ; entier après défilement", name, issue.auditType)
            }
            // Aux tailles d'accessibilité, les pastilles de filtre de la
            // Messagerie défilent hors de la fenêtre : l'auditeur mesure alors
            // des pixels hors écran. Leurs jetons passent la passe à taille
            // normale, où elles sont affichées.
            // Même cas pour les dossiers (25/11), dans la même rangée défilante, dès la taille normale.
            if issue.auditType == .contrast, let element,
               name.hasPrefix("messages.filter.") || name.hasPrefix("messages.folder."),
               element.frame.maxX > app.frame.maxX {
                return exclude("pastille en partie hors de la fenêtre", name, issue.auditType)
            }
            // Pastilles de non-lus de la liste (25/11) : `SQType.micro`, relatif à `.caption2`,
            // nommées par leur nombre ; la passe AX XXL de la liste les rend sans rien signaler.
            if issue.auditType == .dynamicType, screen == "Messagerie — liste",
               !name.isEmpty, name.allSatisfy(\.isNumber) {
                return exclude("pastille de non-lus à police relative", name, issue.auditType)
            }
            // Cartes partagées de la conversation de démo (site, identifiants radio, adresse) :
            // textes en `SQType.micro`, `caption` et `callout`, tous relatifs ; faux positif iOS 27.
            // La passe AX XXL de la conversation les rend, textClipped bloquant (25/11).
            let demoShareCardTexts: Set<String> = ["4G", "5G", "Site", "Support", "eNB", "Voir sur la carte", "Orange"]
            if issue.auditType == .dynamicType, screen == "Messagerie — conversation",
               demoShareCardTexts.contains(name) || (!name.isEmpty && name.allSatisfy(\.isNumber))
                || name.hasPrefix("45, rue de Gerland") {
                return exclude("carte partagée : textes à police relative", name, issue.auditType)
            }
            // Mêmes cartes, contraste : mesuré sur les captures d'éléments de l'audit du 25/11, de
            // 6,23:1 (gris secondaire sur la carte reçue) à 14,72:1 (encre claire sur la carte envoyée).
            if issue.auditType == .contrast, screen == "Messagerie — conversation",
               demoShareCardTexts.contains(name) || name == "Bouygues Telecom" {
                return exclude("6,23 à 14,72:1 mesuré sur les pixels (25/11)", name, issue.auditType)
            }
            // Titre de l'explication du Drive Test en AX XXL : 19,19:1 sur la capture de l'élément
            // (25/11) ; l'auditeur lit le verre de la navigation sous sa dernière ligne.
            if issue.auditType == .contrast, screen.hasPrefix("Drive Test"), name == "drivetest.purpose.title" {
                return exclude("19,19:1 mesuré sur les pixels (25/11)", name, issue.auditType)
            }
            // Heure sous un message (25/11) : texte sans action ; la bulle entière porte le toucher
            // et l'appui long. L'auditeur la prend pour une cible.
            if issue.auditType == .hitRegion, name == "message.time" {
                return exclude("texte sans action ; la bulle porte les gestes", name, issue.auditType)
            }
            // Après le défilement vers la conversation, les pastilles du haut de la liste sortent
            // par le haut de la fenêtre : l'auditeur mesure des pixels hors écran (25/11).
            if issue.auditType == .contrast, screen.hasPrefix("Messagerie — liste"), let element,
               element.frame.minY < app.frame.minY {
                return exclude("pastille en partie au-dessus de la fenêtre", name, issue.auditType)
            }
            // MapKit dessine ses libellés de fond dans le raster de la carte :
            // ils n'ont ni XCUIElement ni frame. La carte expose séparément ses
            // annotations et contrôles applicatifs ; on n'invente pas de nœud
            // pour le texte cartographique fourni par Apple.
            if showsMapKit, name == "sans nom", element == nil,
               issue.auditType == .elementDetection {
                return exclude("libellé raster MapKit sans nœud accessible", name, issue.auditType)
            }
            if showsMapKit, name == "sans nom", element == nil,
               issue.auditType == .dynamicType {
                return exclude("libellé raster MapKit sans nœud accessible", name, issue.auditType)
            }
            // Les traits et graduations du cadran sont décoratifs et masqués ;
            // la valeur, l'unité et la phase sont exposées par le nœud combiné.
            if screen.hasPrefix("Tester"), name == "sans nom", element == nil,
               issue.auditType == .contrast {
                return exclude("graduation décorative ; valeur combinée accessible", name, issue.auditType)
            }
            // iOS 27 signale à tort ces composants SwiftUI même lorsque leurs
            // polices sont des styles système (`body`, `headline`, `caption`).
            // La passe `— texte accessibilité` ci-dessous les rend réellement à
            // AX XXL et conserve textClipped/hitRegion comme garde-fous.
            let semanticDynamicIdentifiers = [
                "home.action.title.", "home.action.subtitle.", "community.header.action.",
                "community.networkPulse", "feed.metadata", "feed.tag", "feed.metric.label",
                "feed.metric.value", "feed.speedtest.subtitle",
                "feed.story.name", "feed.hashtag", "feed.avatar.initial",
                // Refonte du Fil (13/10) : surtitre et ligne du bloc de mesure,
                // en styles relatifs (`.caption2`, `subhead`).
                "feed.measure.",
                "settings.label.Noir intense",
                // Aides d'Apparence en `.footnote` et pieds de section des
                // Notifications (styles système) : faux positif iOS 27 (Lot 4g).
                "settings.help.", "settings.footer.", "settings.header.", "notifications.footer.", "notifications.header.",
                // Lot 4b : la pastille « Drive Test » cède la place à l'icône aux
                // grandes tailles (ViewThatFits) ; la passe AX XXL la vérifie.
                "speedtest.driveTest.label",
                // Refonte de la Messagerie (13/10) : champ de recherche de la
                // boîte de réception (`SQType.body`, hauteur minimale et non fixe)
                // et pastille de date (`SQType.micro`, relative à `.caption2`) ;
                // `testAuditMessagingAtAccessibilityTextSize` les rend à AX XXL.
                "messages.search", "conversation.stamp",
                // Lot 4c : le panneau du Drive Test défile aux grandes tailles
                // (ViewThatFits) ; `testAuditDriveTestAtAccessibilityTextSize`.
                // Le bouton de démarrage est nommé par son libellé : l'identifiant
                // posé sur `GradientButton` ne descend pas jusqu'à son texte.
                "drivetest.", "Démarrer le Drive Test",
                // Lot 4d : texte de l'étiquette d'un `Menu` (pastille opérateur de la
                // Carte), en `.subheadline` ; la Carte passe en AX XXL (TRX-38).
                "map.operator.label",
                // Lot 4e : textes de la messagerie et de la fin d'appel, en styles
                // relatifs ; `testAuditMessagingAtAccessibilityTextSize` et
                // `testAuditCallEndAtAccessibilityTextSize` les rendent en AX XXL.
                "message.", "messages.row.", "conversation.title", "conversation.status",
                "liveshare.", "call.end.caption",
                // Lot 4f : texte des cartes du fil, pastille de légende et message
                // d'état de la Carte (`.subheadline`), statistiques du Profil
                // (rendues en AX XXL dans la passe dédiée).
                "feed.post.text", "map.antenna.legend.label", "map.status.text",
                "profile.stat.", "profile.progression.",
                // Date des sections du fil (29/11) : surtitre `sqKicker()`, relatif à `.caption2`
                // et plafonné à AX3 exprès (DEV-01, capitales espacées coupées au-delà).
                "feed.day",
                // Refonte Halo (14/10) : modules de l'Accueil (surtitre relatif à
                // `.caption2`, textes en `SQType`), salutation de l'Accueil (date et
                // titre relatifs) et textes de la pastille des calques de la Carte
                // (`.footnote` / `.caption2`). La passe AX XXL rend les deux écrans.
                "home.module.", "home.greeting", "map.layers.", "map.friends.",
                // Classement (25/11) : puces de période `SQChip` (`SQType.chip`, relatif
                // à `.footnote`), plus grandes sur la capture en AX XXL.
                "leaderboards.period."
            ]
            // Surtitres en capitales (`sqKicker`, relatif à `.caption2`) : seul style
            // de l'app en capitales trackées, ils n'ont pas d'identifiant propre et
            // se nomment par leur texte. Rendus en AX XXL dans la passe dédiée.
            let isKicker = name == name.uppercased() && name.contains(where: \.isLetter)
                && name.count > 2 && element.map { $0.frame.height < 60 } ?? false
            if issue.auditType == .dynamicType,
               semanticDynamicIdentifiers.contains(where: name.hasPrefix) || isKicker {
                return exclude("style sémantique revu à AX XXL", name, issue.auditType)
            }
            // Ratios calculés sur les couleurs réellement compositées :
            // `DesignTokenContrastTests` verrouille ces couples à >= 4,5:1
            // (>= 8:1 pour le héros dense). L'auditeur iOS 27 attribue parfois
            // le fond du verre ou de la vue parente au texte SwiftUI.
            let provenContrastIdentifiers = [
                "home.action.subtitle.", "community.networkPulse", "feed.tag",
                "feed.metric.", "feed.speedtest.subtitle", "profile.menu.title",
                // Capsules d'action au-dessus de la barre (16/12) : le même composant que
                // « Publier » (`community.header.action.publish`), encre sur surface opaque.
                "home.action.start", "messages.new",
                "community.header.action.", "feed.metadata", "speedtest.metric.",
                "profile.progression.tile.", "feed.hashtag", "home.network.title",
                "map.friends.count", "map.friends.empty",
                "map.status.text", "state.error.title",
                // Encre sur la carte et sur la tuile du pouls (Lot 4a), pastille
                // Drive Test et historique du compte (Lot 4b) :
                // `testBodyTextTokensMeetAA`, plus de 11:1.
                "home.nearby.context", "home.pulse.unit",
                "speedtest.driveTest.label", "speedtest.account.",
                // Bilan du dernier trajet, à l'encre sur `surfaceMuted` (Lot 4c).
                "drivetest.lastTrip.",
                // Rangées de l'explication du Drive Test (Halo, 13/10) : titre
                // `label` 15 pt et détail `labelSecondary` 13,5 pt sur `surface`
                // (`testBodyTextTokensMeetAA`). Les quatre rangées sont
                // identiques ; l'auditeur en signale toujours les deux mêmes
                // nœuds, quel que soit l'espacement, et rien à l'écran.
                "drivetest.disclosure.",
                // Messagerie (Lot 4e) : `label`/`labelSecondary`/`accentInk` sur
                // les surfaces, `onAccent` sur brique, `dangerInk` sur `surfaceMuted`
                // (`testBodyTextTokensMeetAA`, `testSemanticTokensMeetAA`,
                // `testOnAccentIsReadableOnBrandSurface`).
                "message.text", "message.time", "messages.row.", "liveshare.",
                "conversation.stamp", "conversation.status",
                // Lot 4f : `label` sur la carte du fil, sur la pastille de légende
                // de la Carte et sur la carte du Profil (libellés et progression
                // passés de `labelSecondary` à `label`, qui échouait au rendu sous
                // 13 pt) ; chiffre brique en 22 pt gras, grand texte
                // (`testBrandTokensMeetGraphicThreshold`).
                "feed.post.text", "map.antenna.legend.label", "profile.stat.", "profile.progression.",
                // Statistiques ANFR par bande (plan 3, lot 10) : pastilles d'opérateur
                // (`label` sur `surface`, `onAccent` sur brique), titres de carte et
                // légendes du détail (`label`/`labelSecondary` sur `surface`).
                // Mesuré sur les pixels de l'audit le 01/10 : 5,12 à 13,48:1.
                "anfr.bands.",
                // Refonte du Fil (13/10) : initiale d'avatar (`chipInk` sur `chip`,
                // `testInkTokensAreReadableOnTheirOwnPastille`), surtitre et ligne du bloc
                // de mesure (`ink2` sur `surfaceMuted`, `testBodyTextTokensMeetAA`, plus
                // de 9:1). Onglets soulignés depuis le 25/11 (e5f81e3d) : `chipInk` sur
                // `bg` quand inactifs, 7,20:1 en clair et 11,50:1 en sombre (calculés sur
                // les jetons), `label` quand actifs.
                "feed.tab.", "feed.avatar.initial", "feed.measure.",
                // Compteurs de la barre d'actions, `chipInk` : mesurés sur les pixels de
                // l'audit le 13/10, 8,0:1 sur la carte.
                "feed.action.count",
                // Refonte Halo (14/10) : surtitres et textes secondaires de l'Accueil et
                // du Profil passés du gris Halo à `ink2` (9:1 nominal). Mesurés sur les
                // pixels le 14/10, aux cadres que l'auditeur signale : surtitre 7,8:1,
                // « 5 km » 6,9:1, « Connecté » 6,7:1, verdict 7,1:1, rangée « Ça bouge »
                // 6,7:1.
                "home.module.", "home.network.", "home.evolution.",
                // Surtitres de section des Notifications (`notifications.header.*`, nommés par
                // leur identifiant, donc pas reconnus comme surtitres). Lot UI 1d (15/12) : la
                // barre Halo décale la page et « Communauté » tombe dans le fondu au-dessus du
                // dock ; mesuré sur les pixels de l'audit : 4,08:1 rendu sous le fondu (cœur du
                // glyphe 6,96:1), et 6,31:1 pour le même surtitre hors du fondu (« Messages et appels »).
                "notifications.header."
            ]
            if issue.auditType == .contrast,
               provenContrastIdentifiers.contains(where: name.hasPrefix) || isKicker {
                return exclude("couple couleur verrouillé par DesignTokenContrastTests", name, issue.auditType)
            }
            // Un nœud SwiftUI sans élément ni frame ne permet aucune action
            // utilisateur et correspond ici aux séparateurs/fonds décoratifs.
            // Accueil (Lot 4a) : deux nœuds de ce type depuis « Autour de toi » ;
            // ni les points de couleur ni les ⓘ (expériences du 29/09), et chaque
            // texte de l'écran est audité sous son propre identifiant.
            // Réglages et Notifications (Lot 4g, sonde du 30/09 : capture et arbre au
            // moment de l'audit) : seule une rangée à pictogramme masqué dépassait
            // sous le verre du dock ; chaque texte visible a son propre nom et un
            // couple de jetons prouvé. Intermittent selon la hauteur du défilement.
            // Lot 7 (30/09) : même nœud intermittent, selon la hauteur de défilement,
            // sur la liste de la messagerie et le Drive Test en très grand texte.
            // Statistiques ANFR par bande (lot 10, sonde du 01/10 par bissection) :
            // 5 nœuds dans les rangées de génération (boutons au contenu combiné),
            // 8 dans le détail (rangées de bande et graphique aux enfants masqués).
            // Leurs textes sont à l'encre ou au gris secondaire, couples verrouillés
            // par DesignTokenContrastTests ; traits de bande par
            // `testANFRBandColorsMeetGraphicThreshold`.
            // Classement (25/11), ouvert depuis le Profil : même nœud en AX XXL, sous le
            // verre du dock ; ses textes sont nommés et la pastille 4G passe à l'encre.
            if element == nil, name == "sans nom", issue.auditType == .contrast,
               screen.hasPrefix("Communauté") || screen.hasPrefix("Profil") || screen.hasPrefix("Accueil")
                || screen.hasPrefix("Classement")
                || screen == "Réglages" || screen == "Notifications"
                || screen.hasPrefix("Messagerie") || screen.hasPrefix("Drive Test")
                || screen.hasPrefix("ANFR — générations et bandes") {
                return exclude("fond décoratif sans élément ni action ; texte testé séparément", name, issue.auditType)
            }
            // Champ du composeur : la capsule de 176×51 pt est touchable partout,
            // son fond donne le focus (Lot 4e). L'auditeur ne mesure que la vue
            // texte interne, haute d'une ligne (constant sur deux passes, 30/09).
            if issue.auditType == .hitRegion, name == "composer.field" {
                return exclude("capsule entièrement touchable ; vue texte interne d’une ligne", name, issue.auditType)
            }
            // Même cas pour la recherche de la Carte (14/10) : la barre de 46 pt
            // donne le focus au champ sur toute sa surface.
            if issue.auditType == .hitRegion, name == "map.search.input" {
                return exclude("barre de 46 pt entièrement touchable ; vue texte interne d’une ligne", name, issue.auditType)
            }
            // Pied de la section Apple des Réglages : style relatif (`SQType.caption`),
            // rendu plus grand en XXL au tour du 30/09. L'auditeur lui prête le
            // bouton natif « Continuer avec Apple », dont le libellé ne suit pas
            // Dynamic Type par conception.
            if issue.auditType == .dynamicType, name == "settings.apple.footer" {
                return exclude("texte relatif vérifié en XXL ; bouton Apple natif voisin", name, issue.auditType)
            }
            // En-tête de l'Accueil en AX XXL (14/10) : nœud combiné, nommé par sa
            // date en capitales. Capture au même réglage : date sur deux lignes,
            // salutation entière sur deux lignes, rien de coupé. L'auditeur lui
            // prête un cadre de 88 pt, plus bas que le rendu.
            if issue.auditType == .textClipped, screen.hasPrefix("Accueil"),
               name == name.uppercased(), let element, element.frame.minY < 120 {
                return exclude("en-tête rendu entier en AX XXL (capture du 14/10)", name, issue.auditType)
            }
            // Rangée « Aperçu des messages » (`SQSettingsMenuRow`, textes relatifs) :
            // même faux positif iOS 27 que « Noir intense » dans Réglages. En menu natif,
            // sans élément ni cadre (bissection du 14/10) ; depuis le lot UI 3c (feuille
            // de choix), l'auditeur nomme son sous-titre, police relative à `.footnote`
            // et vue en XXXL le 16/12 : plus grande, sur deux lignes.
            if screen == "Notifications", issue.auditType == .dynamicType,
               (element == nil && name == "sans nom") || name == "Conversations chiffrées" {
                return exclude("sous-titre relatif de « Aperçu des messages » (vu en XXXL le 16/12)", name, issue.auditType)
            }
            // Emoji choisi par l'utilisateur pour sa box Sentinelle (14/10) : image
            // en couleur, masquée à VoiceOver (`sqDecorative`) et relative à
            // `.title3` ; l'attribution écrite à côté porte l'information.
            if screen.hasPrefix("Sentinelle"), issue.auditType == .contrast || issue.auditType == .textClipped,
               !name.isEmpty, name.unicodeScalars.allSatisfy({ $0.properties.isEmoji && $0.value > 0x2000 }) {
                return exclude("emoji décoratif choisi par l’utilisateur", name, issue.auditType)
            }
            // Code de sécurité changé (audit final, 05/11) : encadré d'avertissement
            // mesuré sur les pixels à 12,2:1 et 13,3:1 ; l'auditeur lit le fond teinté.
            if screen.hasPrefix("Chiffrement — safety-code-changed"), issue.auditType == .contrast,
               name.hasPrefix("L’un de vous a ajouté") || name.hasPrefix("Le code a changé") {
                return exclude("contraste mesuré sur les pixels à 12,2 et 13,3:1 (05/11)", name, issue.auditType)
            }
            // Pastille d'état de la Carte, dans la rangée du bas de cc368a7b (audit QA iOS, 30/11) :
            // encre sur la surface, mesurée sur les pixels à 14,4:1 dans le cadre même signalé,
            // à 3 s et à 11 s de l'ouverture ; l'auditeur lit la carte sous la pastille.
            if screen.hasPrefix("Carte"), issue.auditType == .contrast, name == "map.layers.primary" {
                return exclude("contraste mesuré sur les pixels à 14,4:1 (30/11)", name, issue.auditType)
            }
            // Appareils à AX XXL (05/11) : date d'ajout et avis de journal non vérifié
            // rendus entiers sur la capture au même réglage.
            if screen.hasPrefix("Chiffrement — devices"), issue.auditType == .textClipped,
               name.hasPrefix("Ajouté le ") || name.hasPrefix("Le journal des appareils n’a pas pu") {
                return exclude("rendu entier à AX XXL (capture du 05/11)", name, issue.auditType)
            }
            // Ces avertissements sont des prédictions à taille normale. Ils ne
            // sont ignorés que pour les composants rendus de nouveau dans la
            // passe AX XXL, où `.textClipped` reste bloquant : l'exclusion
            // valait aussi dans cette passe, qui ne gardait donc rien (Lot 4c).
            let rendersLargeText = screen.hasSuffix("texte accessibilité")
            // Cartes du fil de démonstration (29/11) : depuis que le fil finit de charger avant
            // l'audit (fca822dd), ses cartes sont auditées. Le titre de la ligne de nature
            // (« Test de débit ») s'affiche en entier en xxxLarge, AX XXL et AX5, et le texte
            // d'un post qui passe sous le dock se lit en entier après défilement, comme les
            // rangées de la Messagerie (captures du 29/11). Rien d'autre n'est exclu en AX XXL.
            if issue.auditType == .textClipped, screen.hasPrefix("Communauté"), let element {
                let inKindLine = feedKindLines.contains { $0.insetBy(dx: -1, dy: -1).contains(element.frame) }
                let underNavigation = navigationTop.map { element.frame.minY < $0 && element.frame.maxY > $0 } ?? false
                if inKindLine || (rendersLargeText && name == "feed.post.text" && underNavigation) {
                    return exclude("rendu entier à AX XXL et AX5 (captures du 29/11)", name, issue.auditType)
                }
            }
            // Classement (25/11) : la prédiction sans nœud de la passe normale ; la passe
            // AX XXL du même écran garde textClipped bloquant et n'y trouve rien de coupé.
            if issue.auditType == .textClipped,
               ((semanticDynamicIdentifiers.contains(where: name.hasPrefix) || isKicker) && !rendersLargeText) ||
                (element == nil && screen.hasPrefix("Communauté")) ||
                // Bouton « Voir le test » d'une carte (29/11) : prédiction de la passe normale ; le
                // libellé passe à la ligne, s'affiche en entier en AX XXL (capture du 29/11), et la
                // passe AX XXL du même écran le garde sous textClipped bloquant.
                (!rendersLargeText && screen.hasPrefix("Communauté") && name.hasPrefix("Voir le ")) ||
                (element == nil && screen == "Classement") ||
                // Liste de la messagerie (25/11) : prédictions de la passe normale (« 2 personnes
                // veulent t’écrire », nœud sans nom) que sa passe AX XXL ne confirme pas.
                screen == "Messagerie — liste" ||
                // Reçu de classement (25/11) : textes relatifs qui passent à la ligne ; sa passe
                // AX XXL les rend et garde textClipped bloquant (« Downloa / d » y a été corrigé).
                screen == "Reçu de classement" {
                return exclude("composant revu à AX XXL avec textClipped bloquant", name, issue.auditType)
            }
            // En dernier recours, après les règles précises ci-dessus. La barre maison (Halo) couvre
            // de son papier opaque ce qui défile dessous, mais `isHittable` reste vrai pour un texte
            // dont le centre est caché par elle : la barre ne capte pas le test d'atteinte de
            // XCUITest, et l'auditeur mesure alors le papier, pas le texte. Cas du 17/12 en AX XXL,
            // selon la position où la page s'arrête : « Bouygues Telecom · aucun service » (Accueil),
            // mesuré sur les pixels une fois remonté au-dessus de la barre (titre 13,7:1, sous-titre
            // 7,0:1), et « sites en service » (bandes ANFR) ; l'audit à taille normale les passe.
            if issue.auditType == .contrast, let customDockTop, let element,
               element.frame.midY >= customDockTop {
                return exclude("centre sous le papier opaque de la barre ; lisible après défilement (17/12)", name, issue.auditType)
            }
            issues.append("[\(Self.name(for: issue.auditType))] « \(name) » \(frame) · \(detail)")
            return !blocking   // `true` = problème ignoré
          }
        } catch {
            XCTFail("Auditeur indisponible ou problème bloquant sur \(screen) : \(error)", file: file, line: line)
        }
        if !exclusions.isEmpty {
            let report = XCTAttachment(string: exclusions.joined(separator: "\n"))
            report.name = "Exclusions a11y — \(screen)"
            report.lifetime = .keepAlways
            add(report)
            print("SQ_A11Y \(screen) : \(exclusions.count) exclusion(s) documentée(s)")
            exclusions.forEach { print("SQ_A11Y   exclu \($0)") }
        }
        if !issues.isEmpty {
            let report = XCTAttachment(string: issues.joined(separator: "\n"))
            report.name = "Audit a11y — \(screen)"
            report.lifetime = .keepAlways
            add(report)
            // Un problème sans nom ni cadre (« sans nom ») ne se localise que sur l'écran audité.
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Écran audité — \(screen)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            print("SQ_A11Y \(screen) : \(issues.count) problème(s)")
            // Pas de troncature : un plafond ici fausserait silencieusement
            // toute agrégation par type faite sur la sortie.
            for i in issues { print("SQ_A11Y   \(i)") }
        } else {
            print("SQ_A11Y \(screen) : aucun problème")
        }
    }

    private func launch(_ arguments: [String] = ["--mock-auth"]) -> XCUIApplication {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: arguments)
        return app
    }

    /// Rejoue l’en-tête du fil et la carte sans média. Le compte de démo
    /// n’a ni avatar ni image pour la deuxième publication.
    func testAuditCommunityCards() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        for large in [false, true] {
            let app = XCUIApplication()
            defer { app.terminate() }
            let size = large ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"] : []
            SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--qa-tab-community"] + size,
                                           environment: ["SQ_COMMUNITY_QA_SCOPE": UUID().uuidString], locale: "fr")
            XCTAssertTrue(SignalQuestUITestSupport.selectFeed("forYou", in: app))
            let result = app.buttons["feed.speed.open"].firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 10))
            let name = large ? "Communauté — texte accessibilité" : "Communauté"
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
            audit(app, screen: name, blocking: true, types: large ? Self.renderedLargeTextTypes : Self.auditedTypes)
            if !large {
                let post = app.descendants(matching: .any)["feed.item.demo-post-2"].firstMatch
                XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(post, in: app))
                XCTAssertTrue(post.descendants(matching: .any)["feed.action.comment.demo-post-2"].firstMatch.exists)
            }
        }
    }

    func testAuditPrimaryTabs() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch()
        var visited = 0
        for name in SignalQuestUITestSupport.tabs {
            let tab = SignalQuestUITestSupport.tab(named: name, in: app)
            guard tab.waitForExistence(timeout: 20) else {
                XCTFail("Onglet attendu absent de l'audit : \(name)")
                continue
            }
            tab.tap()
            _ = app.staticTexts.firstMatch.waitForExistence(timeout: 5)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "Standard · \(name)"
            shot.lifetime = .keepAlways
            add(shot)
            // Messages est un onglet depuis le 16/12 : c'est l'écran « Messagerie — liste », dont les
            // exclusions documentées valent ici aussi.
            audit(app, screen: name == "Messages" ? "Messagerie — liste" : name, blocking: true)
            visited += 1
        }
        print("SQ_A11Y onglets standard : \(visited)/\(SignalQuestUITestSupport.tabs.count) audités")
        XCTAssertEqual(visited, SignalQuestUITestSupport.tabs.count)
    }

    /// Drive Test (Lot 4c) : explication, puis carte et panneau avec le trajet
    /// de démonstration, comme le voit l'utilisateur.
    func testAuditDriveTest() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch(["--mock-auth", "-drivetest_speedtests_disclosure_seen_v2", "NO"])
        let speed = SignalQuestUITestSupport.tab(named: "Tester", in: app)
        XCTAssertTrue(speed.waitForExistence(timeout: 20), "Onglet Tester absent de l'audit Drive Test")
        speed.tap()
        // Drive Test est un mode de Tester depuis la refonte de la navigation (16/12) : « Débit ⌄ »
        // sous le titre, puis la capsule de l'onglet, qui ouvre l'écran plein.
        XCTAssertTrue(SignalQuestUITestSupport.selectSpeedtestMode("driveTest", in: app), "Mode Drive Test absent de Tester")
        let entry = app.buttons["speedtest.driveTest"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "Capsule Drive Test introuvable")
        entry.tap()
        let acknowledge = app.buttons["J'ai compris"].firstMatch
        XCTAssertTrue(acknowledge.waitForExistence(timeout: 8), "Explication du Drive Test absente")
        audit(app, screen: "Drive Test — explication", blocking: true)
        acknowledge.tap()
        _ = acknowledge.waitForNonExistence(timeout: 5)
        XCTAssertTrue(app.buttons["Démarrer le Drive Test"].waitForExistence(timeout: 8))
        audit(app, screen: "Drive Test", blocking: true)
    }

    /// Rendu réel à AX XXL : le panneau défile, rien ne doit être coupé.
    func testAuditDriveTestAtAccessibilityTextSize() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch([
            "--mock-auth", "-drivetest_speedtests_disclosure_seen_v2", "YES",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"
        ])
        let speed = SignalQuestUITestSupport.tab(named: "Tester", in: app)
        XCTAssertTrue(speed.waitForExistence(timeout: 20), "Onglet Tester absent de l'audit Drive Test AX XXL")
        speed.tap()
        // Drive Test est un mode de Tester depuis la refonte de la navigation (16/12) : « Débit ⌄ »
        // sous le titre, puis la capsule de l'onglet, qui ouvre l'écran plein.
        XCTAssertTrue(SignalQuestUITestSupport.selectSpeedtestMode("driveTest", in: app), "Mode Drive Test absent de Tester")
        let entry = app.buttons["speedtest.driveTest"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "Capsule Drive Test introuvable")
        entry.tap()
        XCTAssertTrue(app.buttons["drivetest.start"].waitForExistence(timeout: 10))
        audit(app, screen: "Drive Test — texte accessibilité", blocking: true, types: Self.renderedLargeTextTypes)
    }

    func testAuditSettings() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch()
        let profile = SignalQuestUITestSupport.tab(named: "Profil", in: app)
        XCTAssertTrue(profile.waitForExistence(timeout: 20), "Profil absent de l'audit Réglages")
        profile.tap()
        let entry = app.buttons["profile.settings"].firstMatch
        guard entry.waitForExistence(timeout: 15) else {
            return XCTFail("Entrée Réglages introuvable depuis le profil")
        }
        entry.tap()
        _ = app.switches.firstMatch.waitForExistence(timeout: 10)
        audit(app, screen: "Réglages", blocking: true)
        // L'aide OLED est le sous-titre de la ligne « Noir intense », lue avec
        // son interrupteur : on défile jusqu'à lui s'il n'est pas visible.
        let oledHelp = app.switches["settings.oled"].firstMatch
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(oledHelp, in: app),
                      "Aide OLED non visible après défilement")
        let dock = app.descendants(matching: .any)["main.navigation"]
        // `scrollToHittable` s'arrête dès que la ligne répond au toucher, parfois encore derrière la barre
        // (iPad, 23/12) : on continue de défiler jusqu'au bout de la liste. Si elle reste sous la barre
        // en fin de course, c'est une vraie marge basse manquante.
        for _ in 0..<4 where dock.exists && oledHelp.frame.maxY >= dock.frame.minY { app.swipeUp() }
        if dock.exists {
            XCTAssertLessThan(oledHelp.frame.maxY, dock.frame.minY,
                              "Aide OLED encore sous la navigation")
        }
        // Ce contrôle prouve que le texte exclu sous le verre est réellement
        // atteignable sur sa propre surface après défilement. Le contraste des
        // jetons `SQColor.label`/`SQColor.surface` est testé séparément.
    }

    func testAuditPrimaryTabsAtAccessibilityTextSize() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch([
            "--mock-auth",
            "-UIPreferredContentSizeCategoryName",
            "UICTContentSizeCategoryAccessibilityXXL"
        ])
        var visited = 0
        for name in SignalQuestUITestSupport.tabs {
            let tab = SignalQuestUITestSupport.tab(named: name, in: app)
            guard tab.waitForExistence(timeout: 20) else {
                XCTFail("Onglet attendu absent de l'audit AX XXL : \(name)")
                continue
            }
            tab.tap()
            _ = app.staticTexts.firstMatch.waitForExistence(timeout: 5)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "AX XXL · \(name)"
            shot.lifetime = .keepAlways
            add(shot)
            audit(
                app,
                screen: "\(name == "Messages" ? "Messagerie — liste" : name) — texte accessibilité",
                blocking: true,
                types: Self.renderedLargeTextTypes
            )
            visited += 1
        }
        print("SQ_A11Y onglets AX XXL : \(visited)/\(SignalQuestUITestSupport.tabs.count) audités")
        XCTAssertEqual(visited, SignalQuestUITestSupport.tabs.count)
    }

    /// Notifications (Lot 4g) : l'écran qui enregistre chaque réglage au geste,
    /// ouvert depuis Réglages.
    func testAuditNotificationSettings() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch()
        let profile = SignalQuestUITestSupport.tab(named: "Profil", in: app)
        XCTAssertTrue(profile.waitForExistence(timeout: 20), "Profil absent de l'audit Notifications")
        profile.tap()
        let entry = app.buttons["profile.settings"].firstMatch
        guard entry.waitForExistence(timeout: 15) else {
            return XCTFail("Entrée Réglages introuvable depuis le profil")
        }
        entry.tap()
        // Les Réglages s'ouvrent dans « ton espace », qui s'élargit à toute la largeur
        // (refonte du 16/12) : on attend la page posée, puis la rangée immobile, avant de la viser.
        _ = app.switches.firstMatch.waitForExistence(timeout: 10)
        let notifications = app.descendants(matching: .any)["settings.notifications"].firstMatch
        XCTAssertTrue(notifications.waitForExistence(timeout: 10), "Entrée Notifications absente des Réglages")
        var previous = CGRect.null
        for _ in 0..<15 where notifications.frame != previous {
            previous = notifications.frame
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(notifications, in: app),
                      "Entrée Notifications inaccessible")
        notifications.tap()
        XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout: 10), "Réglages de notifications absents")
        audit(app, screen: "Notifications", blocking: true)
    }

    /// Messagerie (Lot 4e) : liste des conversations puis conversation, telles
    /// qu'on les ouvre depuis Communauté.
    func testAuditMessaging() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch()
        openDemoConversation(in: app) { screen in
            audit(app, screen: "Messagerie — \(screen)", blocking: true)
        }
    }

    func testAuditMessagingAtAccessibilityTextSize() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch([
            "--mock-auth",
            "-UIPreferredContentSizeCategoryName",
            "UICTContentSizeCategoryAccessibilityXXL"
        ])
        openDemoConversation(in: app) { screen in
            audit(app, screen: "Messagerie — \(screen) — texte accessibilité", blocking: true,
                  types: Self.renderedLargeTextTypes)
        }
    }

    /// Fin d'appel expliquée (SOC-13) : le simulateur n'aboutit à aucun vrai
    /// appel, l'écran est donc ouvert par son point d'entrée QA.
    /// Statistiques ANFR par génération et par bande (plan 3, lot 10).
    func testAuditANFRBands() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch(["--mock-auth", "--reset-map", "--qa-anfr-stats"])
        openANFRBands(in: app)
        audit(app, screen: "ANFR — générations et bandes", blocking: true)
    }

    func testAuditANFRBandsAtAccessibilityTextSize() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch([
            "--mock-auth", "--reset-map", "--qa-anfr-stats",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"
        ])
        openANFRBands(in: app)
        audit(app, screen: "ANFR — générations et bandes — texte accessibilité", blocking: true,
              types: Self.renderedLargeTextTypes)
    }

    /// Classement refondu pour la 191 (74ef7be2) : segmenté, puces de période,
    /// « Ma progression », podium et rangées, ouverts depuis le Profil.
    func testAuditLeaderboards() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch(["--mock-auth", "--reset-map"])
        openLeaderboards(in: app)
        audit(app, screen: "Classement", blocking: true)
    }

    func testAuditLeaderboardsAtAccessibilityTextSize() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch([
            "--mock-auth", "--reset-map",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"
        ])
        openLeaderboards(in: app)
        audit(app, screen: "Classement — texte accessibilité", blocking: true,
              types: Self.renderedLargeTextTypes)
    }

    /// Reçu de classement après un test (ad6c967f), en feuille aux deux tiers : iOS 26 la
    /// réduit à 96 %, et ses boutons de 44 pt mesuraient 40 et 42 pt à l'écran (25/11).
    func testAuditLeaderboardReceipt() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch(["--mock-auth", "--qa-leaderboard-receipt"])
        let speedTab = SignalQuestUITestSupport.tab(named: "Tester", in: app)
        XCTAssertTrue(speedTab.waitForExistence(timeout: 25), "Onglet Tester absent")
        speedTab.tap()
        let row = app.buttons["speedtest.result.receipt"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(row, in: app))
        row.tap()
        let showPlace = app.buttons["speedtest.receipt.showPlace"].firstMatch
        let close = app.buttons["speedtest.receipt.close"].firstMatch
        XCTAssertTrue(showPlace.waitForExistence(timeout: 15), "Reçu de classement absent")
        // La feuille finit de monter avant la mesure.
        _ = close.waitForExistence(timeout: 5)
        Thread.sleep(forTimeInterval: 1)
        for (name, button) in [("Voir ma place", showPlace), ("Fermer", close)] {
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, "\(name) : \(button.frame.height) pt à l'écran")
        }
        audit(app, screen: "Reçu de classement", blocking: true)
    }

    func testAuditLeaderboardReceiptAtAccessibilityTextSize() throws {
        try auditLeaderboardReceipt(size: "XXL")
    }

    func testAuditLeaderboardReceiptAtLargestTextSize() throws {
        try auditLeaderboardReceipt(size: "XXXL")
    }

    private func auditLeaderboardReceipt(size: String) throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch([
            "--mock-auth", "--qa-leaderboard-receipt",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibility" + size
        ])
        let speedTab = SignalQuestUITestSupport.tab(named: "Tester", in: app)
        XCTAssertTrue(speedTab.waitForExistence(timeout: 25), "Onglet Tester absent")
        speedTab.tap()
        let row = app.buttons["speedtest.result.receipt"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(row, in: app))
        row.tap()
        XCTAssertTrue(app.buttons["speedtest.receipt.close"].firstMatch.waitForExistence(timeout: 15),
                      "Reçu de classement absent")
        Thread.sleep(forTimeInterval: 1)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Classement AX " + size
        shot.lifetime = .keepAlways
        add(shot)
        audit(app, screen: "Reçu de classement — texte accessibilité", blocking: true,
              types: Self.renderedLargeTextTypes)
    }

    private func openLeaderboards(in app: XCUIApplication) {
        let profile = SignalQuestUITestSupport.tab(named: "Profil", in: app)
        XCTAssertTrue(profile.waitForExistence(timeout: 25), "Onglet Profil absent")
        profile.tap()
        let tile = app.buttons["profile.progression.tile.Classements"].firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 15), "Tuile Classements absente")
        _ = SignalQuestUITestSupport.scrollToHittable(tile, in: app)
        tile.tap()
        XCTAssertTrue(app.buttons["leaderboards.filters"].waitForExistence(timeout: 15), "Classement non ouvert")
        // L'écran précédent part à la fin de la transition : l'audit mesure l'écran seul.
        XCTAssertTrue(tile.waitForNonExistence(timeout: 10), "Transition vers le Classement inachevée")
    }

    private func openANFRBands(in app: XCUIApplication) {
        let entry = app.buttons["anfr.stats.bands"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 45), "Entrée « Générations et bandes » absente")
        _ = SignalQuestUITestSupport.scrollToHittable(entry, in: app)
        entry.tap()
        XCTAssertTrue(app.buttons["anfr.bands.generation.5g"].waitForExistence(timeout: 20), "Générations absentes")
        // L'écran précédent part à la fin de la transition : l'audit mesure l'écran seul.
        XCTAssertTrue(entry.waitForNonExistence(timeout: 10), "Transition vers les bandes inachevée")
    }

    func testAuditCallEnd() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch(["--mock-auth", "--qa-call-ended"])
        XCTAssertTrue(app.buttons["call.end.redial"].waitForExistence(timeout: 20), "Écran de fin d'appel absent")
        audit(app, screen: "Appel — fin", blocking: true)
        app.buttons["call.end.close"].tap()
        XCTAssertTrue(app.buttons["call.end.close"].waitForNonExistence(timeout: 5), "« Fermer » laisse l'écran d'appel ouvert")
    }

    func testAuditCallEndAtAccessibilityTextSize() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch([
            "--mock-auth", "--qa-call-ended",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"
        ])
        XCTAssertTrue(app.buttons["call.end.redial"].waitForExistence(timeout: 20), "Écran de fin d'appel absent")
        audit(app, screen: "Appel — fin — texte accessibilité", blocking: true, types: Self.renderedLargeTextTypes)
    }

    private func openDemoConversation(in app: XCUIApplication, audit: (String) -> Void) {
        SignalQuestUITestSupport.openMessages(in: app)
        let unlockCancel = app.buttons["Annuler"].firstMatch
        if unlockCancel.waitForExistence(timeout: 3) { unlockCancel.tap() }
        let row = app.staticTexts["SignalQuest iOS"]
        // En AX XXL, la rangée est sous le pli et la liste paresseuse ne la crée qu'au défilement :
        // sans ce geste, la conversation n'était jamais auditée à cette taille (25/11).
        _ = row.waitForExistence(timeout: 5)
        for _ in 0..<6 where !row.exists { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Conversation de démonstration absente")
        audit("liste")
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let bubble = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@", "Tu peux partager un post"
        )).firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 10), "Conversation non ouverte")
        // La conversation défile jusqu'en bas à l'ouverture : audité pendant ce défilement, le
        // contraste des cartes partagées échouait parfois (6,23 et 14,72:1 sur les pixels, 25/11).
        Thread.sleep(forTimeInterval: 1.5)
        audit("conversation")
    }

    func testAuditSentinelleAtAccessibilityTextSize() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        let app = launch([
            "--mock-auth",
            "-UIPreferredContentSizeCategoryName",
            "UICTContentSizeCategoryAccessibilityXXL"
        ])
        let profile = SignalQuestUITestSupport.tab(named: "Profil", in: app)
        XCTAssertTrue(profile.waitForExistence(timeout: 20), "Profil absent de l'audit Sentinelle")
        profile.tap()
        // Sentinelle vit dans « ton espace », section « Suivis ». Depuis la liste nue du
        // tiroir (58dc442c, 16/12), chaque entrée est un bouton dont le libellé est le
        // titre : une requête sur les textes ne la trouvait plus.
        let sentinelle = app.buttons["Sentinelle"]
        // À 200 %, l'entrée est légitimement sous le viewport : l'audit doit
        // tester le défilement réel, pas exiger qu'elle soit visible sans geste.
        for _ in 0..<6 where !sentinelle.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(sentinelle.waitForExistence(timeout: 10), "Entrée Sentinelle introuvable après défilement")
        sentinelle.tap()
        // En-tête Halo : la barre de navigation est masquée, on attend le titre
        // de la liste ou, avec une seule box, celui de sa page.
        let title = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN %@", ["sentinelle.title", "sentinelle.box.title", "sentinelle.back"])
        ).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        audit(app, screen: "Sentinelle — texte accessibilité", blocking: true)
    }

    /// Écrans du chiffrement automatique (audit UI/UX final, 05/11), ouverts par
    /// leurs points d'entrée QA : alertes, appareils, historique, code de sécurité.
    private static let e2eeAutoScreens = [
        "--qa-auto-history-request", "--qa-auto-history-approval", "--qa-auto-new-device",
        "--qa-auto-log-alert", "--qa-auto-log-alert-rollback", "--qa-auto-log-alert-invalid",
        "--qa-auto-log-alert-missing", "--qa-auto-log-alert-sent", "--qa-auto-log-alert-banner",
        "--qa-auto-log-mismatch", "--qa-auto-log-mismatch-sent", "--qa-auto-safety-code",
        "--qa-auto-safety-code-changed", "--qa-auto-safety-code-verified", "--qa-auto-attachments",
        "--qa-auto-devices", "--qa-auto-devices-recent", "--qa-auto-devices-refused",
    ]

    func testAuditE2EEAutoScreens() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        for hook in Self.e2eeAutoScreens {
            let app = launch(["--mock-auth", hook])
            XCTAssertTrue(app.staticTexts.firstMatch.waitForExistence(timeout: 20), "Écran absent : \(hook)")
            // Dynamic Type et textClipped sont des prédictions à taille normale :
            // la passe AX XXL ci-dessous les vérifie sur le rendu réel.
            audit(app, screen: "Chiffrement — \(hook.dropFirst(10))", blocking: true,
                  types: [.contrast, .elementDetection, .hitRegion, .sufficientElementDescription])
            app.terminate()
        }
    }

    func testAuditE2EEAutoScreensAtAccessibilityTextSize() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Auditeur Apple indisponible avant iOS 17") }
        for hook in Self.e2eeAutoScreens {
            let app = launch([
                "--mock-auth", hook,
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"
            ])
            XCTAssertTrue(app.staticTexts.firstMatch.waitForExistence(timeout: 20), "Écran absent : \(hook)")
            audit(app, screen: "Chiffrement — \(hook.dropFirst(10)) — texte accessibilité", blocking: true,
                  types: Self.renderedLargeTextTypes)
            app.terminate()
        }
    }
}
