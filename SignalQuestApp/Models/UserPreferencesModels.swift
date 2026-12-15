import Foundation

/// Préférences de compte (`GET/PATCH /api/user/preferences`).
///
/// Elles existaient côté serveur depuis longtemps — le web et Android les
/// réglaient, iOS ne les lisait même pas. Décodage tolérant : le serveur ne
/// renvoie pas toujours `showHypothesisSystem` selon la version déployée.
/// Tutoiement ou vouvoiement (`addressForm`, contrat ADDR-1). Le serveur parle de
/// « forme » et non de « tu/vous » : la même valeur sert aux langues qui
/// distinguent les deux (du/Sie, tu/Lei…).
enum SQAddressForm: String, Codable, CaseIterable, Sendable {
    case informal
    case formal
}

struct UserPreferences: Codable, Equatable, Sendable {
    var unitsSystem: SQUnitsSystem
    /// Marché par défaut de la carte (« FR », « CA »…). `nil` = déduit.
    var defaultMarket: String?
    /// Afficher son identifiant `@` à la place de son nom dans les classements.
    var showHandleOnLeaderboard: Bool
    /// Afficher le système d'hypothèses d'identification.
    var showHypothesisSystem: Bool
    /// Ton choisi. `nil` = rien choisi, clé absente (route pas encore déployée)
    /// ou valeur inconnue : les trois cas donnent le tutoiement.
    var addressForm: SQAddressForm?
    /// `nil` = le serveur ne l'expose pas : la question du ton n'est alors jamais
    /// posée. `false` = compte qui n'a encore rien choisi.
    var addressFormChosen: Bool?

    enum CodingKeys: String, CodingKey {
        case unitsSystem, defaultMarket, showHandleOnLeaderboard, showHypothesisSystem
        case addressForm, addressFormChosen
    }

    init(
        unitsSystem: SQUnitsSystem = .metric,
        defaultMarket: String? = nil,
        showHandleOnLeaderboard: Bool = false,
        showHypothesisSystem: Bool = true,
        addressForm: SQAddressForm? = nil,
        addressFormChosen: Bool? = nil
    ) {
        self.unitsSystem = unitsSystem
        self.defaultMarket = defaultMarket
        self.showHandleOnLeaderboard = showHandleOnLeaderboard
        self.showHypothesisSystem = showHypothesisSystem
        self.addressForm = addressForm
        self.addressFormChosen = addressFormChosen
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Les champs du contrat courant sont requis : une réponse malformée
        // ne doit pas autoriser des écritures à partir de valeurs inventées.
        unitsSystem = try c.decode(SQUnitsSystem.self, forKey: .unitsSystem)
        defaultMarket = try c.decodeIfPresent(String.self, forKey: .defaultMarket)
        showHandleOnLeaderboard = try c.decode(Bool.self, forKey: .showHandleOnLeaderboard)
        // Facultatif dans les anciennes réponses, mais strict si présent.
        showHypothesisSystem = try c.decodeIfPresent(Bool.self, forKey: .showHypothesisSystem) ?? true
        // ADDR-1 : décodage tolérant. Une clé absente, `null`, ou d'un type ou d'une
        // valeur inattendus ne doit ni faire échouer les préférences ni changer le ton.
        addressForm = (try? c.decodeIfPresent(String.self, forKey: .addressForm)).flatMap(SQAddressForm.init(rawValue:))
        addressFormChosen = try? c.decodeIfPresent(Bool.self, forKey: .addressFormChosen)
    }
}

/// Une zone privée (`GET/POST/PATCH /api/user/zones`).
///
/// C'est un réglage de VIE PRIVÉE : autour d'une zone déclarée, les speedtests
/// peuvent être masqués de la carte publique. Le compte de test en avait une
/// (« Domicile ») réglée depuis le web, qu'iOS n'affichait nulle part.
struct PrivacyZone: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    /// `home`, `work`, `custom`… — libre côté serveur.
    var type: String?
    var latitude: Double?
    var longitude: Double?
    /// Rayon en mètres.
    var radius: Double?
    var isActive: Bool
    /// Masquer les speedtests réalisés dans cette zone sur la carte publique.
    var hideSpeedtestsOnMap: Bool
    var visitCount: Int?
    var isAutoDetected: Bool
    /// Le serveur dit si ce lieu prévient des pannes (règle L33 : lieu confirmé, assez sûr).
    /// `nil` sur un serveur antérieur au champ : on ne le propose alors pas comme filtre.
    var servesAlerts: Bool?

    init(id: String, name: String, type: String? = "custom", latitude: Double? = nil,
         longitude: Double? = nil, radius: Double? = nil, isActive: Bool = true,
         hideSpeedtestsOnMap: Bool = true, visitCount: Int? = nil, isAutoDetected: Bool = false,
         servesAlerts: Bool? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.latitude = latitude
        self.longitude = longitude
        self.radius = radius
        self.isActive = isActive
        self.hideSpeedtestsOnMap = hideSpeedtestsOnMap
        self.visitCount = visitCount
        self.isAutoDetected = isAutoDetected
        self.servesAlerts = servesAlerts
    }

    enum CodingKeys: String, CodingKey {
        case id, name, type, latitude, longitude, radius, isActive
        case hideSpeedtestsOnMap, visitCount, isAutoDetected, servesAlerts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "Missing private zone identifier")
        }
        name = try c.decode(String.self, forKey: .name)
        type = c.decodeFlexibleString(forKey: .type)
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude)
        radius = try c.decodeIfPresent(Double.self, forKey: .radius)
        isActive = try c.decode(Bool.self, forKey: .isActive)
        hideSpeedtestsOnMap = try c.decode(Bool.self, forKey: .hideSpeedtestsOnMap)
        visitCount = try? c.decodeIfPresent(Int.self, forKey: .visitCount)
        isAutoDetected = (try? c.decodeIfPresent(Bool.self, forKey: .isAutoDetected)) ?? false
        servesAlerts = (try? c.decodeIfPresent(Bool.self, forKey: .servesAlerts)) ?? nil
    }

    /// `Domicile · 121 m · 344 visites` — la ligne de résumé.
    var summary: String {
        var parts: [String] = []
        if let radius { parts.append(SQUnits.radius(meters: radius)) }
        if let visitCount, visitCount > 0 {
            parts.append(String(localized: "\(visitCount) visite"))
        }
        if isAutoDetected { parts.append(String(localized: "détectée")) }
        return parts.joined(separator: " · ")
    }

    var typeLabel: String {
        switch (type ?? "").lowercased() {
        case "home": return String(localized: "Domicile")
        case "work": return String(localized: "Travail")
        case "school": return String(localized: "École")
        case "frequent": return String(localized: "Lieu fréquent")
        default: return String(localized: "Personnalisée")
        }
    }

    var typeIcon: String {
        switch (type ?? "").lowercased() {
        case "home": return "house.fill"
        case "work": return "briefcase.fill"
        case "school": return "building.2.fill"
        case "frequent": return "mappin.and.ellipse"
        default: return "mappin.circle.fill"
        }
    }
}

struct PrivacyZonesResponse: Decodable {
    let zones: [PrivacyZone]

    enum CodingKeys: String, CodingKey { case zones }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Une réponse illisible n'est pas une liste vide : conserver le dernier
        // état valide de l'écran au lieu d'annoncer une absence de protection.
        zones = try c.decode([PrivacyZone].self, forKey: .zones)
        guard Set(zones.map(\.id)).count == zones.count else {
            throw DecodingError.dataCorruptedError(forKey: .zones, in: c, debugDescription: "Duplicate private zone identifiers")
        }
    }
}

struct PrivacyZoneResponse: Decodable, Sendable {
    let zone: PrivacyZone
    /// `created` ou `updated` sur un POST (une suggestion proche confirmée) ; absent ailleurs.
    let action: String?
}

struct CreatePrivacyZoneRequest: Encodable, Sendable {
    let name: String
    let type: String
    let latitude: Double
    let longitude: Double
    let radius: Double
    let hideSpeedtestsOnMap: Bool
}

struct UpdatePrivacyZoneRequest: Encodable, Sendable {
    let id: String
    var name: String? = nil
    var type: String? = nil
    var latitude: Double? = nil
    var longitude: Double? = nil
    var radius: Double? = nil
    var isActive: Bool? = nil
    var hideSpeedtestsOnMap: Bool? = nil
}
