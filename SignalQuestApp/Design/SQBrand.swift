import SwiftUI
import UIKit

/// Couleurs de marque non thémées portées de la DA web
/// (map-nextjs/lib/operator-colors.ts et app/globals.css). Ces valeurs sont
/// identiques en light et dark : elles identifient un opérateur ou une
/// technologie, pas une surface.
enum SQBrand {
    // MARK: Technologies (web --color-5g/4g/3g/2g)

    static func techColor(_ tech: String) -> Color {
        // Délègue à l'échelle de génération canonique (SQNetworkColors), la même
        // que la carte (MapAnnotation/DriveTest) : un badge « 3G »/« 2G » d'une
        // fiche a la MÊME couleur que le point correspondant sur la carte (UI-05).
        // Le repli « aucune » est le gris du contrat quality-scale v1 (0x9CA3AF).
        SQNetworkColors.generationColor(tech)
    }

    // MARK: Opérateurs (gradients hero du SidePanel web)

    struct OperatorColors {
        let start: Color
        let end: Color
        let name: String
        /// Secours pour les places étroites (pastilles, puces) : « Bouygues » pour « Bouygues Telecom ».
        let shortName: String
        let badgeForeground: Color

        init(start: Color, end: Color, name: String, shortName: String? = nil, badgeForeground: Color = .white) {
            self.start = start
            self.end = end
            self.name = name
            self.shortName = shortName ?? name
            self.badgeForeground = badgeForeground
        }

        /// Couleur unique (marqueurs carte, pastilles) — le départ du gradient.
        var solid: Color { start }
    }

    static let operators: [String: OperatorColors] = [
        // Départs du contrat quality-scale v1 (teintes officielles, celles du web
        // et d'Android). Bouygues cyan : encre noire, le blanc n'y tient pas 4,5:1.
        "sfr": .init(start: Color(hex: 0xE60012), end: Color(hex: 0xFF5A33), name: "SFR"),
        "bouygues": .init(start: Color(hex: 0x009DDC), end: Color(hex: 0x38BDF8), name: "Bouygues Telecom", shortName: "Bouygues", badgeForeground: .black),
        "orange": .init(start: Color(hex: 0xFF7900), end: Color(hex: 0xFFA44F), name: "Orange", badgeForeground: .black),
        "free": .init(start: Color(hex: 0x6B7280), end: Color(hex: 0x4B5563), name: "Free Mobile", shortName: "Free"),
        // Free Caraïbes : le contrat quality-scale v1 donne aux opérateurs des
        // DOM la teinte métropolitaine de leur marque, comme le registre des
        // marchés. Entrée gardée pour son nom affiché.
        "freecaraibes": .init(start: Color(hex: 0x6B7280), end: Color(hex: 0x4B5563), name: "Free Caraïbes"),
        "digicel": .init(start: Color(hex: 0xB91C1C), end: Color(hex: 0xF97316), name: "Digicel"),
        "outremer": .init(start: Color(hex: 0x8B5CF6), end: Color(hex: 0x22D3EE), name: "Outremer Telecom", badgeForeground: .black),
        "srr": .init(start: Color(hex: 0x0EA5E9), end: Color(hex: 0x38BDF8), name: "SRR", badgeForeground: .black),
        "telcooi": .init(start: Color(hex: 0x22C55E), end: Color(hex: 0x14B8A6), name: "Telco OI", badgeForeground: .black),
        "zeop": .init(start: Color(hex: 0xF59E0B), end: Color(hex: 0xFCD34D), name: "Zeop", badgeForeground: .black),
        "maore": .init(start: Color(hex: 0x0891B2), end: Color(hex: 0x67E8F9), name: "Maore Mobile", badgeForeground: .black),
        "shared": .init(start: Color(hex: 0xE60012), end: Color(hex: 0x009DDC), name: "SFR / Bouygues"),
        "bell": .init(start: Color(hex: 0x0F5BDC), end: Color(hex: 0x3B82F6), name: "Bell"),
        "rogers": .init(start: Color(hex: 0xD62D20), end: Color(hex: 0xEF4444), name: "Rogers"),
        "telus": .init(start: Color(hex: 0x00A67E), end: Color(hex: 0x34D399), name: "TELUS", badgeForeground: .black),
        "videotron": .init(start: Color(hex: 0x7A3DF0), end: Color(hex: 0xA78BFA), name: "Videotron/Freedom"),
        "regional": .init(start: Color(hex: 0xD97706), end: Color(hex: 0xF59E0B), name: "Regional", badgeForeground: .black),
    ]

    /// Repli quand la clé n'est reconnue par aucune règle.
    ///
    /// C'était SFR, ce qui peignait en rouge SFR tout opérateur hors de la
    /// palette : Proximus, Swisscom, Sunrise, Salt, POST, Tango, « Autres » des
    /// DROM… et jusqu'aux amas d'antennes « tous opérateurs », dont le sous-titre
    /// ne contient aucun nom d'opérateur. Le gris ardoise est celui que le
    /// registre donne lui-même à `ALL` / `DROM_OTHER` : neutre, il annonce
    /// « opérateur non identifié » au lieu d'affirmer le mauvais.
    ///
    /// Ce repli ne concerne QUE les écrans sans registre de marché sous la main :
    /// la carte passe par `operatorAccent`, qui lit la couleur du registre.
    static let defaultOperator = OperatorColors(
        start: Color(hex: 0x64748B),
        end: Color(hex: 0x94A3B8),
        name: "Inconnu"
    )

    /// Résolution tolérante, même heuristique que getOperatorColors web.
    static func operatorColors(_ rawName: String?) -> OperatorColors {
        guard let rawName, !rawName.isEmpty else { return defaultOperator }
        let n = rawName.lowercased()
        if n.contains("sfr") && !n.contains("srr") { return operators["sfr"]! }
        if n.contains("bouygues") || n.contains("bytel") { return operators["bouygues"]! }
        if n.contains("orange") { return operators["orange"]! }
        if n.contains("free") && (n.contains("caraib") || n.contains("caraïb")) { return operators["freecaraibes"]! }
        if n.contains("free") && !n.contains("freedom") { return operators["free"]! }
        if n.contains("digicel") { return operators["digicel"]! }
        if n.contains("outremer") || n.contains("only") { return operators["outremer"]! }
        if n == "srr" || n.contains("réunionnaise") || n.contains("reunionnaise") { return operators["srr"]! }
        if n.contains("telco") && n.contains("oi") { return operators["telcooi"]! }
        if n.contains("zeop") { return operators["zeop"]! }
        if n.contains("maore") { return operators["maore"]! }
        if n.contains("bell") || n.contains("aliant") || n.contains("mts") { return operators["bell"]! }
        if n.contains("rogers") || n.contains("fido") { return operators["rogers"]! }
        if n.contains("telus") || n.contains("koodo") || n.contains("public mobile") { return operators["telus"]! }
        if n.contains("videotron") || n.contains("vidéotron") || n.contains("freedom") || n.contains("shaw") { return operators["videotron"]! }
        if n.contains("regional") || n.contains("sogetel") { return operators["regional"]! }
        return defaultOperator
    }

    static func operatorColor(_ rawName: String?) -> Color {
        operatorColors(rawName).solid
    }

    static func operatorBadgeForeground(_ rawName: String?) -> Color {
        operatorColors(rawName).badgeForeground
    }

    /// Le registre de marché peut fournir toute couleur hex, hors de notre palette.
    /// Choisir l'encre sur le fond réellement peint plutôt que sur le thème.
    static func operatorBadgeForeground(for background: Color, colorScheme: ColorScheme) -> Color {
        let style: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        let resolved = UIColor(background).resolvedColor(
            with: UITraitCollection(userInterfaceStyle: style)
        )
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return .black
        }

        func linear(_ channel: CGFloat) -> Double {
            let value = Double(channel)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }

        let luminance = 0.2126 * linear(red)
            + 0.7152 * linear(green)
            + 0.0722 * linear(blue)
        // Seuil où noir et blanc ont le même contraste WCAG (≈ 4,58:1).
        return luminance >= 0.1791287847 ? .black : .white
    }

    /// Les mesures canadiennes peuvent contenir la clé du groupe, son nom ou
    /// le libellé court du registre. Ne transformer que le texte à afficher.
    static func operatorDisplayLabel(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "VIDEOTRON_FREEDOM", "VIDÉOTRON_FREEDOM", "VIDEOTRON/FREEDOM",
             "VIDÉOTRON/FREEDOM", "VIDEO/FREEDOM", "VIDEOTRON", "VIDÉOTRON":
            return "Vidéotron"
        default: return raw
        }
    }

    /// Nom d'affichage de l'opérateur, ou `nil` quand la clé n'est pas reconnue.
    ///
    /// ⚠️ À utiliser plutôt que `operatorColors(_:).name` pour du TEXTE :
    /// `operatorColors` retombe sur `defaultOperator` (gris ardoise, nom
    /// « Inconnu »), donc lire son `name` étiquetterait « Inconnu » un
    /// opérateur absent de la palette. Une couleur approximative est
    /// acceptable ; un faux nom ne l'est pas.
    static func operatorName(_ rawName: String?) -> String? {
        guard let rawName, let brand = knownOperator(rawName) else { return nil }
        // Une teinte commune ne suffit pas à identifier la marque commerciale.
        return brand.name == operators["videotron"]?.name ? operatorDisplayLabel(rawName) : brand.name
    }

    /// Nom complet du fournisseur d'une box (« Bouygues Telecom »). « Free » n'y est pas Free Mobile.
    static func accessProviderName(_ rawName: String) -> String {
        guard let name = operatorName(rawName) else { return rawName }
        return name == operators["free"]?.name ? operators["free"]?.shortName ?? rawName : name
    }

    /// Nom court, pour une pastille ou une puce où le nom complet ne tient pas.
    static func operatorShortName(_ rawName: String?) -> String? {
        guard let rawName, let brand = knownOperator(rawName) else { return nil }
        // Une teinte commune ne suffit pas à identifier la marque commerciale.
        return brand.name == operators["videotron"]?.name ? operatorDisplayLabel(rawName) : brand.shortName
    }

    private static func knownOperator(_ rawName: String?) -> OperatorColors? {
        guard let rawName, !rawName.isEmpty else { return nil }
        let resolved = operatorColors(rawName)
        // Le repli ne porte pas de nom d'opérateur : on renvoie nil plutôt que
        // d'étiqueter une clé inconnue.
        if resolved.name == defaultOperator.name { return nil }
        // Free au Sénégal (FREE_608) partage la teinte de Free, pas le nom de Free Mobile.
        if resolved.name == operators["free"]?.name, rawName.contains("608") { return nil }
        return resolved
    }
}

extension Color {
    /// `Color(hex: 0xF15B00)` — pour les constantes de marque non thémées.
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}
