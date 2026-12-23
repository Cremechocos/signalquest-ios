import Foundation

// MARK: - Type de signalement

/// Types de problème signalables sur une antenne (parité Android/web). Les
/// `rawValue` correspondent EXACTEMENT à l'enum accepté par le backend
/// `POST /api/antennas/reports` — ne pas renommer sans coordonner le serveur.
enum AntennaReportType: String, CaseIterable, Identifiable, Codable {
    case incorrectEnb = "incorrect_enb"
    case incorrectGnb = "incorrect_gnb"
    case incorrectCellId = "incorrect_cellid"
    case incorrectPci = "incorrect_pci"
    case incorrectSector = "incorrect_sector"
    case incorrectLeader = "incorrect_leader"
    case wrongLocation = "wrong_location"
    case duplicate = "duplicate"
    case incorrectLocation = "incorrect_location"
    case incorrectOperator = "incorrect_operator"
    case incorrectTech = "incorrect_tech"
    case other = "other"

    var id: String { rawValue }

    /// Libellé court affiché (chips de statut, en-têtes de fil).
    var label: String {
        switch self {
        case .incorrectEnb: return String(localized: "eNB incorrect")
        case .incorrectGnb: return String(localized: "gNB incorrect")
        case .incorrectCellId: return String(localized: "Cell ID incorrect")
        case .incorrectPci: return String(localized: "PCI incorrect")
        case .incorrectSector: return String(localized: "Secteur incorrect")
        case .incorrectLeader: return String(localized: "Opérateur porteur incorrect")
        case .wrongLocation: return String(localized: "Mauvais emplacement")
        case .duplicate: return String(localized: "Doublon")
        case .incorrectLocation: return String(localized: "Coordonnées incorrectes")
        case .incorrectOperator: return String(localized: "Opérateur incorrect")
        case .incorrectTech: return String(localized: "Technologie incorrecte")
        case .other: return String(localized: "Autre problème")
        }
    }

    /// Icône SF Symbol posée dans la pastille teintée du type.
    var systemImage: String {
        switch self {
        case .incorrectEnb, .incorrectGnb, .incorrectCellId, .incorrectPci: return "number"
        case .incorrectSector: return "safari"
        case .incorrectLeader, .incorrectOperator: return "building.2"
        case .wrongLocation, .incorrectLocation: return "mappin.slash"
        case .duplicate: return "square.on.square"
        case .incorrectTech: return "antenna.radiowaves.left.and.right"
        case .other: return "exclamationmark.bubble"
        }
    }

    /// Champs « valeur » pertinents pour ce type (pilote l'affichage du bloc
    /// « valeur actuelle / valeur correcte » du formulaire). `other` et les types
    /// de localisation n'appellent pas de couple de valeurs discrètes.
    var suggestsValues: Bool {
        switch self {
        // Le leader se choisit dans une liste (`AntennaLeaderReport`), jamais au clavier.
        case .other, .wrongLocation, .incorrectLocation, .duplicate, .incorrectLeader: return false
        default: return true
        }
    }
}

/// Signalement d'un « leader » erroné sur un site partagé : l'opérateur qui
/// porte le site pour les autres. Il n'a de sens que sur un site Crozon (SFR ou
/// Bouygues) ou en zone blanche (un des opérateurs présents) ; ailleurs, l'option
/// n'est pas proposée. Le serveur attend l'une des clés SFR, BOUYGUES, ORANGE, FREE.
struct AntennaLeaderReport: Equatable {
    /// `crozon` ou `zb`.
    let sharingKind: String
    /// Leader affiché aujourd'hui, s'il est connu.
    let currentLeader: String?
    /// Leaders proposables, hors celui déjà affiché.
    let choices: [String]

    static let operatorKeys = ["SFR", "BOUYGUES", "ORANGE", "FREE"]

    init?(sharingKind: String?, crozonLeader: String?, zbLeader: String?, operators: [String]) {
        let kind = (sharingKind ?? "").lowercased()
        let candidates: [String]
        let current: String?
        switch kind {
        case "crozon":
            candidates = ["SFR", "BOUYGUES"]
            current = Self.key(crozonLeader)
        case "zb":
            let present = Set(operators.compactMap(Self.key))
            candidates = Self.operatorKeys.filter { present.contains($0) }
            current = Self.key(zbLeader)
        default:
            return nil
        }
        let choices = candidates.filter { $0 != current }
        guard !choices.isEmpty else { return nil }
        self.sharingKind = kind
        self.currentLeader = current
        self.choices = choices
    }

    /// « Bouygues Telecom », « bouygues » ou « BOUYGUES » : une seule clé serveur.
    static func key(_ value: String?) -> String? {
        let upper = (value ?? "").uppercased()
        return operatorKeys.first { upper.contains($0) }
    }

    /// Nom affiché d'une clé serveur.
    static func displayName(_ key: String) -> String {
        switch key {
        case "BOUYGUES": return "Bouygues Telecom"
        case "ORANGE": return "Orange"
        case "FREE": return "Free Mobile"
        default: return key
        }
    }
}

// MARK: - Statut

/// Statut de traitement d'un signalement (renvoyé par le backend).
enum AntennaReportStatus: String, Codable {
    case pending
    case resolved
    case dismissed

    /// Statut inconnu / non renseigné → traité comme « en attente ».
    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "pending"
        self = AntennaReportStatus(rawValue: raw.lowercased()) ?? .pending
    }

    var label: String {
        switch self {
        case .pending: return String(localized: "En attente")
        case .resolved: return String(localized: "Résolu")
        case .dismissed: return String(localized: "Rejeté")
        }
    }

    var systemImage: String {
        switch self {
        case .pending: return "clock"
        case .resolved: return "checkmark.seal.fill"
        case .dismissed: return "xmark.circle"
        }
    }
}

// MARK: - Signalement

/// Un signalement d'antenne tel que renvoyé par `GET /api/antennas/reports`.
struct AntennaReport: Decodable, Identifiable, Equatable {
    let id: String
    let siteId: String
    let reportType: AntennaReportType
    let reason: String?
    let currentValue: String?
    let suggestedValue: String?
    /// Numéro de secteur. Sans `X-SQ-Sector-Base: 1`, le serveur y renvoie à iOS
    /// l'azimut en degrés, comme les builds d'avant l'écrivaient (SECTOR-BASE-1 §3).
    let sector: Int?
    /// Azimut du secteur en degrés, à part du numéro (SECTOR-BASE-1).
    let sectorAzimuth: Int?
    let status: AntennaReportStatus
    let createdAt: Date?
    let reviewedAt: Date?
    let reviewComment: String?
    let confirmCount: Int?
    let disputeCount: Int?
    let communityConfirmed: Bool?

    enum CodingKeys: String, CodingKey {
        case id, siteId, reportType, reason, currentValue, suggestedValue, sector, sectorAzimuth
        case status, createdAt, reviewedAt, reviewComment
        case confirmCount, disputeCount, communityConfirmed
    }

    /// Le motif tel que saisi : le serveur ajoute à la suite un bloc « --- Contexte Radio
    /// (auto-capturé) --- », utile à la modération et retiré à l'affichage, comme sur le Web.
    static func typedReason(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let typed = raw.components(separatedBy: "--- Contexte Radio")[0].trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? nil : typed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        siteId = (try? c.decodeIfPresent(String.self, forKey: .siteId)) ?? ""
        // Un `reportType` inconnu ne doit pas casser toute la liste : repli sur `.other`.
        reportType = (try? c.decodeIfPresent(AntennaReportType.self, forKey: .reportType)) ?? .other
        reason = Self.typedReason(try? c.decodeIfPresent(String.self, forKey: .reason))
        currentValue = try? c.decodeIfPresent(String.self, forKey: .currentValue)
        suggestedValue = try? c.decodeIfPresent(String.self, forKey: .suggestedValue)
        sector = try? c.decodeIfPresent(Int.self, forKey: .sector)
        sectorAzimuth = try? c.decodeIfPresent(Int.self, forKey: .sectorAzimuth)
        status = (try? c.decodeIfPresent(AntennaReportStatus.self, forKey: .status)) ?? .pending
        // `try?` : la stratégie de date jette sur une chaîne non parsable — on ne
        // veut pas qu'une date invalide vide toute la liste (cf. AppNotification/ROB-03).
        createdAt = try? c.decodeIfPresent(Date.self, forKey: .createdAt)
        reviewedAt = try? c.decodeIfPresent(Date.self, forKey: .reviewedAt)
        reviewComment = try? c.decodeIfPresent(String.self, forKey: .reviewComment)
        confirmCount = try? c.decodeIfPresent(Int.self, forKey: .confirmCount)
        disputeCount = try? c.decodeIfPresent(Int.self, forKey: .disputeCount)
        communityConfirmed = try? c.decodeIfPresent(Bool.self, forKey: .communityConfirmed)
    }

    /// Init mémoire (aperçus, tests) — n'entre pas dans le chemin de décodage.
    init(
        id: String,
        siteId: String,
        reportType: AntennaReportType,
        reason: String? = nil,
        currentValue: String? = nil,
        suggestedValue: String? = nil,
        sector: Int? = nil,
        sectorAzimuth: Int? = nil,
        status: AntennaReportStatus = .pending,
        createdAt: Date? = nil,
        reviewedAt: Date? = nil,
        reviewComment: String? = nil,
        confirmCount: Int? = nil,
        disputeCount: Int? = nil,
        communityConfirmed: Bool? = nil
    ) {
        self.id = id
        self.siteId = siteId
        self.reportType = reportType
        self.reason = reason
        self.currentValue = currentValue
        self.suggestedValue = suggestedValue
        self.sector = sector
        self.sectorAzimuth = sectorAzimuth
        self.status = status
        self.createdAt = createdAt
        self.reviewedAt = reviewedAt
        self.reviewComment = reviewComment
        self.confirmCount = confirmCount
        self.disputeCount = disputeCount
        self.communityConfirmed = communityConfirmed
    }

    /// « Secteur 2 · 220° », « Secteur 2 » ou « Secteur 220° » ; `nil` sans secteur.
    /// Sans l'en-tête de base 1, `sector` porte l'azimut, comme l'écrivaient les builds d'avant.
    func sectorLabel(sectorBaseOne: Bool = SQFeatures.sectorBaseOne) -> String? {
        guard sectorBaseOne else { return sector.map { String(localized: "Secteur \($0)°") } }
        switch (sector, sectorAzimuth) {
        case let (number?, azimuth?): return String(localized: "Secteur \(number) · \(azimuth)°")
        case let (number?, nil): return String(localized: "Secteur \(number)")
        case let (nil, azimuth?): return String(localized: "Secteur \(azimuth)°")
        case (nil, nil): return nil
        }
    }
}

// MARK: - Corps d'envoi

/// Corps JSON de `POST /api/antennas/reports`. Les champs optionnels à `nil` sont
/// omis (Codable synthétise `encodeIfPresent` pour les optionnels). `radioContext`
/// ne porte que l'opérateur de la fiche : iOS ne lit aucune métrique radio (cf. CLAUDE.md).
struct AntennaReportSubmission: Encodable {
    let siteId: String
    let reportType: String
    let currentValue: String?
    let suggestedValue: String?
    let reason: String?
    let sector: Int?
    let sectorAzimuth: Int?
    var radioContext: OperatorContext?

    /// La seule porte du serveur vers l'opérateur d'un signalement (`radioContext.operator`).
    struct OperatorContext: Encodable, Equatable {
        let `operator`: String
    }

    /// Contexte joint pour l'opérateur de la fiche ; rien pour « ALL » ou une clé vide.
    static func operatorContext(_ operatorName: String?) -> OperatorContext? {
        guard let name = operatorName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name.caseInsensitiveCompare("ALL") != .orderedSame else { return nil }
        return OperatorContext(operator: name)
    }
}

extension AntennaReportSubmission {
    /// Champs envoyés pour le secteur choisi dans la feuille. En base 1 (SECTOR-BASE-1) :
    /// le numéro affiché, s'il est connu, et l'azimut à part. Avant : l'azimut dans `sector`,
    /// que le serveur range dans `sectorAzimuth` pour une build iOS sans l'en-tête.
    static func sectorFields(azimuth: Int?, number: Int?,
                             sectorBaseOne: Bool = SQFeatures.sectorBaseOne) -> (sector: Int?, sectorAzimuth: Int?) {
        guard let azimuth else { return (nil, nil) }
        guard sectorBaseOne else { return (azimuth, nil) }
        return (number, azimuth)
    }
}

/// Réponse de `POST /api/antennas/reports` : `duplicate == true` signale que
/// l'utilisateur avait déjà émis ce type pour ce site (HTTP 200, pas une erreur).
struct AntennaReportSubmissionResult: Decodable {
    let success: Bool?
    let duplicate: Bool?
    let report: AntennaReport?
    let message: String?
}

// MARK: - Discussion

/// Auteur d'un message de discussion (`{ id, name }`), optionnel côté backend.
struct AntennaReportCommentAuthor: Decodable, Equatable {
    let id: String?
    let name: String?
}

/// Un message du fil de discussion d'un signalement
/// (`GET/POST /api/antennas/reports/{id}/comments`).
struct AntennaReportComment: Decodable, Identifiable, Equatable {
    let id: String
    let content: String
    let images: [String]
    let isAdmin: Bool
    let createdAt: Date?
    let author: AntennaReportCommentAuthor?

    enum CodingKeys: String, CodingKey {
        case id, content, images, isAdmin, createdAt, author
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        content = (try? c.decodeIfPresent(String.self, forKey: .content)) ?? ""
        images = (try? c.decodeIfPresent([String].self, forKey: .images)) ?? []
        isAdmin = (try? c.decodeIfPresent(Bool.self, forKey: .isAdmin)) ?? false
        createdAt = try? c.decodeIfPresent(Date.self, forKey: .createdAt)
        author = try? c.decodeIfPresent(AntennaReportCommentAuthor.self, forKey: .author)
    }

    init(
        id: String,
        content: String,
        images: [String] = [],
        isAdmin: Bool = false,
        createdAt: Date? = nil,
        author: AntennaReportCommentAuthor? = nil
    ) {
        self.id = id
        self.content = content
        self.images = images
        self.isAdmin = isAdmin
        self.createdAt = createdAt
        self.author = author
    }
}
