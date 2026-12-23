import Foundation

private extension String {
    var nilIfBlank: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

/// Une identification cellule→site faite par l'utilisateur (`GET /api/android/map/identify/mine`).
/// Le compte étant partagé, on retrouve ici les identifications faites sur Android.
/// Décodage tolérant.
struct MyIdentification: Decodable, Identifiable, Equatable {
    let id: String
    let siteId: String
    let type: String          // enb | gnb | pci | cellid
    let enb: String?
    let gnb: String?
    let cellId: String?
    let pciValue: String?
    let pci: Int?
    let ci: String?
    let tech: String?
    let band: Int?
    let operatorName: String?
    let operatorMcc: Int?
    let operatorMnc: Int?
    let marketCode: String?
    let sectors: [Int]
    let validations: Int
    let source: String?
    let createdAt: Date?
    let lastValidated: Date?
    /// Présent seulement sur les nœuds enb/gnb : un AUTRE site domine ce nœud.
    let conflict: Bool
    /// Site « consensus » communautaire qui domine ce nœud en conflit (clés Android
    /// `conflictSite*` de `mine?include=related`). Permet « Adopter le site communautaire ».
    let conflictSiteId: String?
    let conflictSiteAddress: String?
    let conflictSiteValidations: Int?
    let conflictSiteLat: Double?
    let conflictSiteLng: Double?
    /// Nœuds, v1 et v2 : `unavailable` quand le contrôle de conflit a échoué. Lu
    /// avant `conflict`, qui reste `false` en v1 : on ne conclut jamais « aucun conflit ».
    let conflictStatus: IdentificationCheckStatus?
    /// v2, nœuds : porté ailleurs par le même opérateur, sans y être majoritaire. Signal seul.
    let contested: IdentificationContested?
    /// v2, cellules avec ECI/NCI : la même cellule déclarée ailleurs, ou avec un autre PCI.
    let cellConflict: IdentificationCellConflict?
    /// v2, lignes pci et cellid : secteur stocké comparé à la règle de l'opérateur.
    let sectorCheck: IdentificationSectorCheck?
    /// v2, lignes pci et cellid : secteur que la règle de l'opérateur prouve, stocké ou non,
    /// dans la numérotation de `sectors`. Absent quand rien n'est prouvé : jamais deviné ici.
    let derivedSector: Int?
    /// SECTOR-ORIGIN r1, lignes pci et cellid : d'où vient le secteur. `nil` : secteur vide ou
    /// serveur plus ancien, et l'app garde alors l'affichage du `sectorCheck`.
    let sectorStatus: SectorStatus?
    /// SECTOR-ORIGIN r1.3.2 : la confirmation du membre qui regarde, encore valide. Depuis r1.3,
    /// `sectorStatus` est le meilleur état entre l'auteur et les votants : « confirmed » ne dit
    /// plus « toi ». Absent d'un serveur plus ancien : voir `ownConfirmation`.
    let myConfirmation: SectorStatus?
    let servesMyConfirmation: Bool
    /// SECTOR-ORIGIN r1.2 (#1401) : membres distincts qui ont confirmé CE secteur, dont sur place.
    /// Absent sans secteur ou d'un serveur plus ancien.
    let sectorConfirmCounts: SectorConfirmCounts?
    /// v2 : cellule qu'aucune ligne nœud active du membre ne porte (pages finales).
    let orphan: Bool
    /// v2 : nœud dont seules les 4 000 cellules les plus récentes sont servies.
    let cellsTruncated: Bool
    /// REV-OK (contrat identification-review-apps-v1 §2) : dernière revue du membre, ou nil.
    let reviewedAt: Date?
    /// Le champ est servi, même nul. Absent : sa lecture a échoué côté serveur, et l'app masque
    /// alors « Tout est correct » et la progression.
    let servesReviewedAt: Bool

    enum CodingKeys: String, CodingKey {
        case id, siteId, type, enb, gnb, cellId, pci, ci, tech, band
        case `operator`, operatorMcc, operatorMnc, marketCode, sectors, validations, source
        case createdAt, lastValidated, conflict
        case conflictSiteId, conflictSiteAddress, conflictSiteValidations, conflictSiteLat, conflictSiteLng
        case conflictStatus, contested, cellConflict, sectorCheck, derivedSector, sectorStatus, myConfirmation, orphan, cellsTruncated
        case sectorConfirmations, sectorVerifiedConfirmations, reviewedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeFlexibleString(forKey: .id) ?? UUID().uuidString
        siteId = c.decodeFlexibleString(forKey: .siteId) ?? ""
        type = (c.decodeFlexibleString(forKey: .type) ?? "enb").lowercased()
        enb = c.decodeFlexibleString(forKey: .enb)
        gnb = c.decodeFlexibleString(forKey: .gnb)
        cellId = c.decodeFlexibleString(forKey: .cellId)
        pciValue = c.decodeFlexibleString(forKey: .pci)
        pci = pciValue.flatMap(Int.init)
        ci = c.decodeFlexibleString(forKey: .ci)
        tech = c.decodeFlexibleString(forKey: .tech)
        band = try? c.decodeIfPresent(Int.self, forKey: .band)
        operatorName = c.decodeFlexibleString(forKey: .operator)
        operatorMcc = try? c.decodeIfPresent(Int.self, forKey: .operatorMcc)
        operatorMnc = try? c.decodeIfPresent(Int.self, forKey: .operatorMnc)
        marketCode = c.decodeFlexibleString(forKey: .marketCode)
        sectors = c.decodeLossyArray([Int].self, forKey: .sectors)
        validations = (try? c.decodeIfPresent(Int.self, forKey: .validations)) ?? 0
        source = c.decodeFlexibleString(forKey: .source)
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? nil
        lastValidated = (try? c.decodeIfPresent(Date.self, forKey: .lastValidated)) ?? nil
        conflict = (try? c.decodeIfPresent(Bool.self, forKey: .conflict)) ?? false
        conflictSiteId = c.decodeFlexibleString(forKey: .conflictSiteId)
        conflictSiteAddress = c.decodeFlexibleString(forKey: .conflictSiteAddress)
        conflictSiteValidations = try? c.decodeIfPresent(Int.self, forKey: .conflictSiteValidations)
        conflictSiteLat = try? c.decodeIfPresent(Double.self, forKey: .conflictSiteLat)
        conflictSiteLng = try? c.decodeIfPresent(Double.self, forKey: .conflictSiteLng)
        conflictStatus = c.decodeFlexibleString(forKey: .conflictStatus).flatMap(IdentificationCheckStatus.init(rawValue:))
        contested = (try? c.decodeIfPresent(IdentificationContested.self, forKey: .contested)) ?? nil
        cellConflict = (try? c.decodeIfPresent(IdentificationCellConflict.self, forKey: .cellConflict)) ?? nil
        sectorCheck = (try? c.decodeIfPresent(IdentificationSectorCheck.self, forKey: .sectorCheck)) ?? nil
        derivedSector = (try? c.decodeIfPresent(Int.self, forKey: .derivedSector)) ?? nil
        sectorStatus = SectorStatus(raw: c.decodeFlexibleString(forKey: .sectorStatus))
        servesMyConfirmation = c.contains(.myConfirmation)
        myConfirmation = SectorStatus(raw: c.decodeFlexibleString(forKey: .myConfirmation))
        if let members = (try? c.decodeIfPresent(Int.self, forKey: .sectorConfirmations)) ?? nil {
            let verified = (try? c.decodeIfPresent(Int.self, forKey: .sectorVerifiedConfirmations)) ?? nil
            sectorConfirmCounts = SectorConfirmCounts(members: max(members, 0), verified: min(max(verified ?? 0, 0), max(members, 0)))
        } else {
            sectorConfirmCounts = nil
        }
        orphan = (try? c.decodeIfPresent(Bool.self, forKey: .orphan)) ?? false
        cellsTruncated = (try? c.decodeIfPresent(Bool.self, forKey: .cellsTruncated)) ?? false
        servesReviewedAt = c.contains(.reviewedAt)
        reviewedAt = (try? c.decodeIfPresent(Date.self, forKey: .reviewedAt)) ?? nil
    }

    /// Ma confirmation encore valide. Sans `myConfirmation` (serveur d'avant r1.3.2), seul l'auteur
    /// pouvait confirmer sa ligne : `sectorStatus` confirmé y voulait dire « toi ».
    var ownConfirmation: SectorStatus? {
        if servesMyConfirmation { return myConfirmation }
        return sectorStatus == .confirmed || sectorStatus == .verifiedOnSite ? sectorStatus : nil
    }

    /// Le contrôle de conflit de ce nœud n'a pas pu être fait.
    var conflictCheckUnavailable: Bool { conflictStatus == .unavailable }

    /// iOS écrit « 4G »/« 5G », Android et le serveur peuvent renvoyer « LTE »/« NR » :
    /// on ramène les deux vocabulaires à la génération, pour le filtre et le groupement.
    static func normalizedTech(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if value.contains("5G") || value == "NR" || value.hasPrefix("NR ") || value.hasPrefix("NR-") { return "5G" }
        if value.contains("4G") || value.contains("LTE") { return "4G" }
        return value
    }

    /// Catégorie radio normalisée pour le filtrage / affichage.
    enum Kind: String { case enb, gnb, pci, cellid, other }
    var kind: Kind { Kind(rawValue: type) ?? .other }

    /// Identifiant de nœud lisible (« eNB 12345 », « gNB 678 », « PCI 42 »…).
    var nodeLabel: String {
        switch kind {
        case .enb: return "eNB \(enb ?? cellId ?? "—")"
        case .gnb: return "gNB \(gnb ?? cellId ?? "—")"
        case .pci: return "PCI \(pciValue ?? "—")"
        case .cellid: return String(localized: "Cellule \(cellId ?? "—")")
        case .other: return enb ?? gnb ?? cellId ?? siteId
        }
    }

    /// Nom de la ligne dans une liste de cellules : la ligne du nœud qui porte un PCI ou
    /// une cellule s'y nomme par eux, sinon elle répète le titre « eNB 608665 » du bloc.
    var cellLabel: String {
        guard kind == .enb || kind == .gnb else { return nodeLabel }
        if let pci = pciValue?.nilIfBlank { return "PCI \(pci)" }
        if let cellId = cellId?.nilIfBlank { return String(localized: "Cellule \(cellId)") }
        return nodeLabel
    }

    /// Secteur que la règle de l'opérateur prouve à partir du numéro de cellule : `derivedSector`,
    /// sinon le `sectorCheck` d'un serveur plus ancien. Jamais deviné ici.
    var referenceSector: Int? {
        if let derivedSector { return derivedSector }
        switch sectorCheck?.status {
        case .mismatch: return sectorCheck?.expected
        case .match: return sectors.count == 1 ? sectors.first : nil
        default: return nil
        }
    }

    /// « Orange » plutôt que la clé serveur « ORANGE » ; hors France, le nom reçu.
    var operatorDisplayName: String? {
        guard let operatorName, !operatorName.isEmpty else { return nil }
        return AntennaLeaderReport.key(operatorName).map(AntennaLeaderReport.displayName) ?? operatorName
    }

    /// Génération réseau déduite (5G si gNB, sinon le champ `tech`, sinon 4G).
    var techLabel: String {
        if let t = tech, !t.isEmpty { return Self.normalizedTech(t) }
        switch kind {
        case .gnb: return "5G"
        case .enb: return "4G"
        default: return "—"
        }
    }
}

/// SECTOR-PCI r1 (11/11) : une rangée de « Corriger le secteur ». Le secteur se définit par le PCI :
/// la ligne pci, les cellules et la ligne du nœud qui portent le même PCI ne font qu'une rangée,
/// corrigée d'un seul envoi. Une ligne sans PCI garde sa propre rangée et se corrige seule.
struct SectorRow: Identifiable, Equatable {
    /// nil : ligne sans PCI (groupe « Sans PCI »).
    let pci: Int?
    /// Lignes de la rangée, jamais vide : la ligne pci d'abord, puis les cellules, puis le nœud.
    let members: [MyIdentification]

    enum Reference: Equatable {
        case none
        case sector(Int)
        /// Les cellules du PCI ne donnent pas le même secteur : aucune valeur n'est montrée.
        case disagreement
    }

    var id: String { pci.map { "pci:\($0)" } ?? "line:\(primary.id)" }
    var primary: MyIdentification { members[0] }
    var label: String { pci.map { "PCI \($0)" } ?? primary.cellLabel }

    /// Les cellules de la rangée (cellId ou CI), montrées en sous-lignes.
    var cells: [MyIdentification] {
        members.filter { $0.cellId?.nilIfBlank != nil || $0.ci?.nilIfBlank != nil }
    }

    var enb: String? { members.lazy.compactMap { $0.enb?.nilIfBlank }.first }
    var gnb: String? { members.lazy.compactMap { $0.gnb?.nilIfBlank }.first }

    /// `edit-sectors` en portée PCI : un nœud et un PCI, sans cellId ni CI.
    var usesPciScope: Bool { pci != nil && (enb != nil || gnb != nil) }

    private var storedSets: Set<[Int]> {
        Set(members.map { $0.sectors.sorted() }.filter { !$0.isEmpty })
    }

    /// Les lignes du PCI ont des secteurs enregistrés différents : la correction les réalignera.
    var isMisaligned: Bool { storedSets.count > 1 }
    /// Tous les secteurs enregistrés, sans doublon.
    var storedSectors: [Int] { Array(Set(members.flatMap(\.sectors))).sorted() }
    /// Le secteur enregistré commun, vide en désaccord ou sans secteur.
    var commonSectors: [Int] { isMisaligned ? [] : storedSets.first ?? [] }

    /// La référence de la rangée, seulement si toutes les lignes qui en ont une s'accordent.
    var reference: Reference {
        let values = Set(members.compactMap(\.referenceSector))
        switch values.count {
        case 0: return .none
        case 1: return .sector(values.first!)
        default: return .disagreement
        }
    }

    /// Les rangées d'un nœud : PCI croissant, puis les lignes sans PCI.
    static func rows(_ lines: [MyIdentification]) -> [SectorRow] {
        var byPci: [Int: [MyIdentification]] = [:]
        var loose: [MyIdentification] = []
        for line in lines {
            if let pci = line.pci { byPci[pci, default: []].append(line) } else { loose.append(line) }
        }
        func rank(_ line: MyIdentification) -> Int {
            switch line.kind {
            case .pci: return 0
            case .cellid: return 1
            default: return 2
            }
        }
        let pciRows = byPci.keys.sorted().map { pci in
            SectorRow(pci: pci, members: byPci[pci, default: []].sorted {
                (rank($0), $0.cellId ?? $0.ci ?? "") < (rank($1), $1.cellId ?? $1.ci ?? "")
            })
        }
        return pciRows + loose.sorted { $0.cellLabel < $1.cellLabel }.map { SectorRow(pci: nil, members: [$0]) }
    }
}

enum IdentifiedNodeKind: String, Equatable {
    case enb = "eNB"
    case gnb = "gNB"
    /// Lignes sans eNB ni gNB : regroupées à part pour rester visibles et retirables.
    case unassigned = ""
}

struct IdentifiedCell: Identifiable, Equatable {
    let id: String
    let source: MyIdentification
    let pci: String?
    let ci: String?
    let cellId: String?
    let sectors: [Int]

    var label: String {
        if let pci, !pci.isEmpty { return "PCI \(pci)" }
        if let cellId, !cellId.isEmpty { return String(localized: "Cellule \(cellId)") }
        if let ci, !ci.isEmpty { return "CI \(ci)" }
        return String(localized: "Cellule")
    }
}

struct IdentifiedNodeGroup: Identifiable, Equatable {
    let id: String
    let kind: IdentifiedNodeKind
    let nodeValue: String
    let representative: MyIdentification
    let cells: [IdentifiedCell]
    let validations: Int
    let sectorsUnion: [Int]
    let conflict: Bool
    /// Ligne nœud « contestée » (signal seul, jamais avec `conflict`).
    let contested: Bool
    let cellsTruncated: Bool
    /// REV-OK : la revue la plus récente du nœud et de ses cellules ; nil s'il n'a jamais été revu.
    let reviewedAt: Date?
    /// Une de ses lignes sert `reviewedAt` (même nul) : la revue est disponible.
    let reviewServed: Bool

    var title: String {
        kind == .unassigned ? String(localized: "Cellules sans nœud") : "\(kind.rawValue) \(nodeValue)"
    }
    /// Cellules du nœud, comptées comme dans « Tes identifications ici » : une ligne
    /// `pci` ne compte que si aucune cellule de son PCI n'existe (SECTOR-PCI r1, comme
    /// Android 223beb38c). Sans nœud, deux lignes de même PCI peuvent venir de deux sites :
    /// chacune compte.
    var cellCount: Int {
        kind == .unassigned ? cells.count
            : SectorRow.rows(cells.map(\.source)).reduce(0) { $0 + max($1.cells.count, 1) }
    }

    var subtitle: String {
        let count = cellCount
        let cellPart = count == 0 ? String(localized: "aucune cellule") : String(localized: "\(count) cellules")
        return "\(representative.operatorDisplayName ?? String(localized: "Opérateur inconnu")) · \(representative.techLabel) · \(cellPart)"
    }

    /// Dossier d'une ligne : son nœud et sa clé (support, opérateur, eNB/gNB), comme le serveur
    /// rattache ses cellules. La revue y range aussi les lignes d'audit (identification-review-apps-v1).
    static func node(of item: MyIdentification) -> (kind: IdentifiedNodeKind, value: String, key: String) {
        let node: (IdentifiedNodeKind, String)
        if item.orphan {
            // Orpheline (v2) : aucune ligne nœud active ne la porte, même si
            // elle garde son eNB/gNB. Elle rejoint « Cellules sans nœud ».
            node = (.unassigned, "")
        } else if item.techLabel.uppercased().contains("5G"), let gnb = item.gnb?.nilIfBlank {
            node = (.gnb, gnb)
        } else if let enb = item.enb?.nilIfBlank {
            node = (.enb, enb)
        } else if let gnb = item.gnb?.nilIfBlank {
            node = (.gnb, gnb)
        } else {
            node = (.unassigned, "")
        }
        let (kind, nodeValue) = node
        // Le même numéro chez deux opérateurs, ou sur deux supports, fait deux nœuds.
        let key = kind == .unassigned ? "\(kind.rawValue):"
            : "\(kind.rawValue):\(nodeValue)|\(item.siteId)|\(item.operatorName ?? "")"
        return (kind, nodeValue, key)
    }

    /// Identifiant de la cellule d'une ligne dans son dossier. Une cellule (cellId) passe avant
    /// son PCI : plusieurs cellules portent le même PCI (SECTOR-PCI r1). Sans nœud commun, deux
    /// cellules de même PCI peuvent venir de sites différents : la ligne elle-même les distingue.
    static func cellKey(of item: MyIdentification, kind: IdentifiedNodeKind, nodeKey: String) -> String {
        let cellId = kind == .unassigned ? item.id
            : item.ci.map { "ci:\($0)" }
            ?? item.cellId.map { "cell:\($0)" }
            ?? item.pciValue.map { "pci:\($0)" }
            ?? item.id
        return "\(nodeKey):\(cellId)"
    }

    static func group(_ items: [MyIdentification]) -> [IdentifiedNodeGroup] {
        struct Acc {
            let kind: IdentifiedNodeKind
            let nodeValue: String
            var representative: MyIdentification
            var cells: [IdentifiedCell] = []
            var validations = 0
            var sectors = Set<Int>()
            var conflict = false
            var contested = false
            var cellsTruncated = false
            var reviewedAt: Date?
            var reviewServed = false
            var order = 0
        }

        var values: [String: Acc] = [:]
        for item in items {
            // Un nœud est (support, opérateur, eNB/gNB), comme le serveur rattache ses cellules.
            let (kind, nodeValue, key) = node(of: item)
            var acc = values[key] ?? Acc(kind: kind, nodeValue: nodeValue, representative: item, order: values.count)
            // La ligne du NŒUD (eNB/gNB) représente le groupe dès qu'elle existe :
            // la plus récente pouvait être une cellule PCI, et toucher le nœud ouvrait
            // alors cette cellule, que « Retirer » retirait seule (AF-RAD-15).
            let isNodeRow: (MyIdentification) -> Bool = { $0.kind == .enb || $0.kind == .gnb }
            let newer = (item.lastValidated ?? item.createdAt ?? .distantPast)
                > (acc.representative.lastValidated ?? acc.representative.createdAt ?? .distantPast)
            if isNodeRow(item) != isNodeRow(acc.representative) {
                if isNodeRow(item) { acc.representative = item }
            } else if newer {
                acc.representative = item
            }
            acc.validations = max(acc.validations, item.validations)
            acc.sectors.formUnion(item.sectors)
            acc.conflict = acc.conflict || item.conflict
            acc.contested = acc.contested || item.contested != nil
            acc.cellsTruncated = acc.cellsTruncated || item.cellsTruncated
            acc.reviewServed = acc.reviewServed || item.servesReviewedAt
            if let reviewed = item.reviewedAt, reviewed > (acc.reviewedAt ?? .distantPast) { acc.reviewedAt = reviewed }
            if kind == .unassigned || item.kind == .pci || item.kind == .cellid || item.pciValue != nil || item.ci != nil || item.cellId != nil {
                let cell = IdentifiedCell(
                    id: cellKey(of: item, kind: kind, nodeKey: key),
                    source: item,
                    pci: item.pciValue,
                    ci: item.ci,
                    cellId: item.cellId,
                    sectors: item.sectors
                )
                if !acc.cells.contains(where: { $0.id == cell.id }) {
                    acc.cells.append(cell)
                }
            }
            values[key] = acc
        }

        let groups = values.sorted { $0.value.order < $1.value.order }.map { key, acc in
            IdentifiedNodeGroup(
                id: key,
                kind: acc.kind,
                nodeValue: acc.nodeValue,
                representative: acc.representative,
                cells: acc.cells.sorted { $0.label < $1.label },
                validations: acc.validations,
                sectorsUnion: acc.sectors.sorted(),
                conflict: acc.conflict,
                contested: acc.contested,
                cellsTruncated: acc.cellsTruncated,
                reviewedAt: acc.reviewedAt,
                reviewServed: acc.reviewServed
            )
        }
        // Ordre du serveur (createdAt décroissant, stable d'une page à l'autre) :
        // retrier sur `lastValidated` ferait sauter les nœuds pendant le défilement.
        // Les cellules sans nœud ferment la liste.
        return groups.filter { $0.kind != .unassigned } + groups.filter { $0.kind == .unassigned }
    }
}

/// Réponse de `GET /api/android/map/identify/mine`.
struct MyIdentificationsResponse: Decodable {
    let identifications: [MyIdentification]

    enum CodingKeys: String, CodingKey { case identifications }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        identifications = c.decodeLossyArray([MyIdentification].self, forKey: .identifications)
    }
}

/// État explicite d'un contrôle v2 (`checks`, `conflictStatus`).
enum IdentificationCheckStatus: String, Decodable, Equatable, Sendable {
    case ok, unavailable
}

/// `contested` d'un nœud : signal seul, aucune action proposée.
struct IdentificationContested: Decodable, Equatable, Sendable {
    struct OtherSite: Decodable, Equatable, Sendable {
        let siteId: String
        let validations: Int

        enum CodingKeys: String, CodingKey { case siteId, validations }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            siteId = c.decodeFlexibleString(forKey: .siteId) ?? ""
            validations = (try? c.decodeIfPresent(Int.self, forKey: .validations)) ?? 0
        }
    }

    enum Reason: String, Equatable, Sendable { case tie, minorityElsewhere = "minority_elsewhere" }

    let otherSites: [OtherSite]
    /// `nil` pour une raison inconnue : le signal reste, sans phrase précise.
    let reason: Reason?

    enum CodingKeys: String, CodingKey { case otherSites, reason }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        otherSites = c.decodeLossyArray([OtherSite].self, forKey: .otherSites).filter { !$0.siteId.isEmpty }
        reason = c.decodeFlexibleString(forKey: .reason).flatMap(Reason.init(rawValue:))
    }
}

/// `cellConflict` d'une cellule : même opérateur, lignes retirées ignorées.
struct IdentificationCellConflict: Decodable, Equatable, Sendable {
    enum Reason: String, Equatable, Sendable { case otherSite = "other_site", pciMismatch = "pci_mismatch" }

    let reason: Reason
    let siteId: String?
    let pci: String?

    enum CodingKeys: String, CodingKey { case reason, siteId, pci }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let reason = c.decodeFlexibleString(forKey: .reason).flatMap(Reason.init(rawValue:)) else {
            throw DecodingError.dataCorruptedError(forKey: .reason, in: c, debugDescription: "raison inconnue")
        }
        self.reason = reason
        siteId = c.decodeFlexibleString(forKey: .siteId)
        pci = c.decodeFlexibleString(forKey: .pci)
    }
}

/// `sectorCheck` d'une cellule. `expected` n'existe que pour `mismatch`, dans la
/// numérotation que rend le serveur, comme `sectors` : SFR en base 0 sans l'en-tête
/// `X-SQ-Sector-Base: 1`, tout en base 1 avec (SECTOR-BASE-1).
struct IdentificationSectorCheck: Decodable, Equatable, Sendable {
    enum Status: String, Equatable, Sendable {
        case match, mismatch, notApplicable = "not_applicable", unknown
    }

    let status: Status
    let expected: Int?

    enum CodingKeys: String, CodingKey { case status, expected }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let status = c.decodeFlexibleString(forKey: .status).flatMap(Status.init(rawValue:)) else {
            throw DecodingError.dataCorruptedError(forKey: .status, in: c, debugDescription: "statut inconnu")
        }
        // Un écart sans secteur attendu n'a rien à proposer : on le lit comme inconnu.
        let expected = status == .mismatch ? (try? c.decodeIfPresent(Int.self, forKey: .expected)) ?? nil : nil
        self.status = status == .mismatch && expected == nil ? .unknown : status
        self.expected = expected
    }
}

/// `checks` d'une page v2. Absent ou illisible vaut `unavailable` : sans état
/// explicite, l'app ne conclut jamais « rien à signaler ».
struct IdentificationChecks: Decodable, Equatable, Sendable {
    var conflict: IdentificationCheckStatus
    var cellConflict: IdentificationCheckStatus
    var sectorCheck: IdentificationCheckStatus

    static let unavailable = IdentificationChecks(conflict: .unavailable, cellConflict: .unavailable, sectorCheck: .unavailable)

    init(conflict: IdentificationCheckStatus, cellConflict: IdentificationCheckStatus, sectorCheck: IdentificationCheckStatus) {
        self.conflict = conflict
        self.cellConflict = cellConflict
        self.sectorCheck = sectorCheck
    }

    enum CodingKeys: String, CodingKey { case conflict, cellConflict, sectorCheck }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read(_ key: CodingKeys) -> IdentificationCheckStatus {
            c.decodeFlexibleString(forKey: key).flatMap(IdentificationCheckStatus.init(rawValue:)) ?? .unavailable
        }
        conflict = read(.conflict)
        cellConflict = read(.cellConflict)
        sectorCheck = read(.sectorCheck)
    }

    /// Plusieurs pages : un contrôle indisponible sur l'une l'est pour la liste.
    func merged(with other: IdentificationChecks) -> IdentificationChecks {
        func worst(_ a: IdentificationCheckStatus, _ b: IdentificationCheckStatus) -> IdentificationCheckStatus {
            a == .unavailable || b == .unavailable ? .unavailable : .ok
        }
        return IdentificationChecks(
            conflict: worst(conflict, other.conflict),
            cellConflict: worst(cellConflict, other.cellConflict),
            sectorCheck: worst(sectorCheck, other.sectorCheck)
        )
    }
}

/// `totals` de la première page : sur toutes les lignes des filtres operator /
/// marketCode, jamais sur la page, et sans tenir compte de `conflict`.
struct IdentificationTotals: Decodable, Equatable, Sendable {
    let nodes: Int
    let enb: Int
    let gnb: Int
    /// Des LIGNES pci/cellid, pas des cellules distinctes.
    let cellRows: Int
    let orphanRows: Int
    /// `nil` : le consensus n'a pas pu être calculé.
    let conflicts: Int?
    let contested: Int?

    enum CodingKeys: String, CodingKey { case nodes, enb, gnb, cellRows, orphanRows, conflicts, contested }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nodes = try c.decode(Int.self, forKey: .nodes)
        enb = (try? c.decodeIfPresent(Int.self, forKey: .enb)) ?? 0
        gnb = (try? c.decodeIfPresent(Int.self, forKey: .gnb)) ?? 0
        cellRows = (try? c.decodeIfPresent(Int.self, forKey: .cellRows)) ?? 0
        orphanRows = (try? c.decodeIfPresent(Int.self, forKey: .orphanRows)) ?? 0
        conflicts = (try? c.decodeIfPresent(Int.self, forKey: .conflicts)) ?? nil
        contested = (try? c.decodeIfPresent(Int.self, forKey: .contested)) ?? nil
    }
}

/// Une page de `GET /api/android/map/identify/mine?v=2` (contrat « Mes
/// identifications » v2, `docs/my-identifications-v2-contract.md`).
struct MyIdentificationsPage: Decodable {
    let identifications: [MyIdentification]
    /// `nil` en fin de liste.
    let nextCursor: String?
    let truncated: Bool
    /// La liste a changé pendant le parcours : proposer de recharger.
    let restartAdvised: Bool
    let checks: IdentificationChecks
    /// Première page seulement.
    let totals: IdentificationTotals?

    enum CodingKeys: String, CodingKey { case identifications, nextCursor, truncated, restartAdvised, checks, totals }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        identifications = c.decodeLossyArray([MyIdentification].self, forKey: .identifications)
        nextCursor = c.decodeFlexibleString(forKey: .nextCursor)
        truncated = (try? c.decodeIfPresent(Bool.self, forKey: .truncated)) ?? false
        restartAdvised = (try? c.decodeIfPresent(Bool.self, forKey: .restartAdvised)) ?? false
        checks = (try? c.decodeIfPresent(IdentificationChecks.self, forKey: .checks)) ?? .unavailable
        totals = (try? c.decodeIfPresent(IdentificationTotals.self, forKey: .totals)) ?? nil
    }
}

/// Réponse de `POST /api/android/map/identify/edit-site` (re-mappe un nœud
/// eNB/gNB vers un autre site).
struct EditSiteResult: Decodable, Equatable {
    let success: Bool
    let moved: Int
    let toSiteId: String?
    let noop: Bool

    enum CodingKeys: String, CodingKey { case success, moved, toSiteId, noop }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = (try? c.decodeIfPresent(Bool.self, forKey: .success)) ?? false
        moved = (try? c.decodeIfPresent(Int.self, forKey: .moved)) ?? 0
        toSiteId = c.decodeFlexibleString(forKey: .toSiteId)
        noop = (try? c.decodeIfPresent(Bool.self, forKey: .noop)) ?? false
    }

    /// Le serveur répond 200 même quand rien ne correspond (`moved: 0`) ; `noop` (site
    /// déjà le bon) compte comme un changement, comme sur le web.
    var changed: Bool { success && (moved > 0 || noop) }
}

/// Réponse de `POST /api/android/map/identify/edit-sectors`. Le secteur saisi est écrit ;
/// pour les opérateurs français le serveur renvoie en plus le secteur déduit du PCI
/// (`derived`) comme référence.
struct EditSectorsResult: Decodable, Equatable {
    let applied: Bool
    let updated: Int
    let sectors: [Int]
    /// Secteur(s) déduit(s) du PCI, vide quand le serveur n'en déduit pas.
    let derived: [Int]
    let reason: String?
    let message: String?
    /// SECTOR-PCI r1 : « pci » ou « cell ». Une requête en portée PCI qui revient sans `scope`
    /// a touché un serveur plus ancien : seule la ligne pci a changé, on renvoie par cellule.
    let scope: String?

    enum CodingKeys: String, CodingKey { case applied, updated, sectors, derived, reason, message, scope }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        applied = (try? c.decodeIfPresent(Bool.self, forKey: .applied)) ?? false
        updated = (try? c.decodeIfPresent(Int.self, forKey: .updated)) ?? 0
        sectors = c.decodeLossyArray([Int].self, forKey: .sectors)
        derived = c.decodeLossyArray([Int].self, forKey: .derived)
        reason = c.decodeFlexibleString(forKey: .reason)
        message = c.decodeFlexibleString(forKey: .message)
        scope = c.decodeFlexibleString(forKey: .scope)
    }

    init(applied: Bool, updated: Int, sectors: [Int], derived: [Int], reason: String? = nil,
         message: String? = nil, scope: String? = nil) {
        self.applied = applied
        self.updated = updated
        self.sectors = sectors
        self.derived = derived
        self.reason = reason
        self.message = message
        self.scope = scope
    }

    /// `applied` avec `updated: 0` : aucune ligne n'a changé.
    var changed: Bool { applied && updated > 0 }
}

/// Réponse de `POST /api/android/map/identify/withdraw`.
struct WithdrawResult: Decodable, Equatable {
    let success: Bool
    let siteId: String?
    let withdrawn: Int
    let withdrawnAt: Date?

    enum CodingKeys: String, CodingKey { case success, siteId, withdrawn, withdrawnAt }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = (try? c.decodeIfPresent(Bool.self, forKey: .success)) ?? false
        siteId = c.decodeFlexibleString(forKey: .siteId)
        withdrawn = (try? c.decodeIfPresent(Int.self, forKey: .withdrawn)) ?? 0
        withdrawnAt = (try? c.decodeIfPresent(Date.self, forKey: .withdrawnAt)) ?? nil
    }

    /// Le retrait ne touche que les lignes de l'auteur et répond toujours 200 :
    /// `withdrawn: 0` veut dire qu'aucune ne correspondait.
    var changed: Bool { success && withdrawn > 0 }
}

/// Réponse de `POST /api/android/map/identify/delete` (suppression DÉFINITIVE).
/// `deleted` = lignes solo hard-supprimées ; `softWithdrawn` = lignes partagées
/// (confirmées par autrui) simplement retirées en soft — jamais effacées.
struct DeleteResult: Decodable, Equatable {
    let success: Bool
    let siteId: String?
    let deleted: Int
    let softWithdrawn: Int

    enum CodingKeys: String, CodingKey { case success, siteId, deleted, softWithdrawn }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = (try? c.decodeIfPresent(Bool.self, forKey: .success)) ?? false
        siteId = c.decodeFlexibleString(forKey: .siteId)
        deleted = (try? c.decodeIfPresent(Int.self, forKey: .deleted)) ?? 0
        softWithdrawn = (try? c.decodeIfPresent(Int.self, forKey: .softWithdrawn)) ?? 0
    }

    var changed: Bool { success && deleted + softWithdrawn > 0 }
}

// MARK: - Revue des identifications (contrat identification-review-apps-v1, 21/12)

/// Une ligne de la liste à vérifier (`GET /api/android/map/identify/review`). `reason` arrive prêt
/// à afficher dans la langue demandée ; `priority` vaut 1, 2 ou 3, la liste arrive triée.
struct IdentificationReviewFlag: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let validationId: String
    let priority: Int
    let reason: String
    let siteId: String?
    let marketCode: String?
    let operatorName: String?
    let tech: String?
    let type: String?
    let value: String?

    enum CodingKeys: String, CodingKey { case id, validationId, priority, reason, siteId, marketCode, `operator`, tech, type, value }

    init(id: String, validationId: String, priority: Int, reason: String, siteId: String? = nil,
         marketCode: String? = nil, operatorName: String? = nil, tech: String? = nil, type: String? = nil, value: String? = nil) {
        self.id = id; self.validationId = validationId; self.priority = priority; self.reason = reason
        self.siteId = siteId; self.marketCode = marketCode; self.operatorName = operatorName
        self.tech = tech; self.type = type; self.value = value
    }

    /// Une priorité hors 1…3 ne se devine pas : la ligne est écartée plutôt que classée au hasard.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.decodeFlexibleString(forKey: .id), let validationId = c.decodeFlexibleString(forKey: .validationId),
              let priority = (try? c.decodeIfPresent(Int.self, forKey: .priority)) ?? nil, (1...3).contains(priority) else {
            throw DecodingError.dataCorruptedError(forKey: .priority, in: c, debugDescription: "ligne à vérifier illisible")
        }
        self.init(id: id, validationId: validationId, priority: priority,
                  reason: c.decodeFlexibleString(forKey: .reason) ?? "",
                  siteId: c.decodeFlexibleString(forKey: .siteId), marketCode: c.decodeFlexibleString(forKey: .marketCode),
                  operatorName: c.decodeFlexibleString(forKey: .operator), tech: c.decodeFlexibleString(forKey: .tech),
                  type: c.decodeFlexibleString(forKey: .type), value: c.decodeFlexibleString(forKey: .value))
    }
}

/// Réponse de la liste à vérifier. Sans tableau `reviews`, elle n'est pas exploitable : erreur,
/// jamais « plus rien à vérifier ».
struct IdentificationReviewResponse: Decodable {
    let reviews: [IdentificationReviewFlag]

    enum CodingKeys: String, CodingKey { case reviews }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard (try? c.decode([JSONValue].self, forKey: .reviews)) != nil else {
            throw DecodingError.keyNotFound(CodingKeys.reviews, .init(codingPath: c.codingPath, debugDescription: "reviews absent"))
        }
        reviews = c.decodeLossyArray([IdentificationReviewFlag].self, forKey: .reviews)
    }
}

/// Réponse de « Tout est correct » (`POST …/identify/review/keep`).
struct IdentificationReviewKeep: Decodable, Equatable, Sendable {
    let reviewedAt: Date?
    let kept: Int?
    let closedReviews: Int?
}

/// La revue de « Mes identifications », règle PARTAGÉE avec le web et Android : copie de
/// `apps/web/lib/my-identifications-review.ts` (nodeIssues, demandsAttention, nodeState, PR #2096)
/// et d'Android (ef0d5780d).
/// - « À vérifier » : une ligne d'audit de niveau 1 ou 2 encore ouverte, toujours ; ou bien un conflit
///   de support ou un secteur que le PCI contredit, tant que le membre n'a pas revu le dossier.
/// - « Vérifiée » : le membre a revu le dossier et aucune ligne d'audit de niveau 1 ou 2 n'est ouverte,
///   même si un conflit reste vivant : « Je garde mon support » est une réponse.
/// - « Non vérifiée » : le reste. Un niveau 3 seul se lit dans le dossier sans le mettre à vérifier.
enum IdentificationReview {
    enum State: Int, Equatable, Sendable { case priority, unchecked, verified }

    enum Filter: String, CaseIterable, Identifiable, Sendable {
        case priority, all, verified
        var id: String { rawValue }
    }

    /// Ce qu'un dossier demande au membre, dans l'ordre où la fiche le montre.
    enum Issue: Equatable, Sendable {
        /// D'autres membres placent le nœud sur un autre support.
        case conflict(siteId: String?, validations: Int?, address: String?)
        /// La règle de l'opérateur prouve un autre secteur que celui stocké.
        case sector(cellId: String, pci: String?, current: [Int], expected: Int)
        /// Une ligne d'audit ouverte ; `cellId` nil : elle porte sur le nœud.
        case audit(reason: String, priority: Int, cellId: String?)
    }

    struct Reviewed: Equatable, Sendable {
        let state: State
        let issues: [Issue]
    }

    struct Counts: Equatable, Sendable {
        var priority = 0
        var unchecked = 0
        var verified = 0
        var total: Int { priority + unchecked + verified }
    }

    /// Le serveur sert-il la revue (REV-OK) ? Sans elle : ni progression, ni « Tout est correct ».
    static func reviewSupported(_ groups: [IdentifiedNodeGroup]) -> Bool {
        groups.contains { $0.kind != .unassigned && $0.reviewServed }
    }

    /// Un secteur que le PCI contredit, sauf si le membre l'a confirmé ou relevé sur place, ou s'il
    /// est déjà passé au secteur indiqué.
    static func sectorIssue(_ cell: IdentifiedCell) -> Issue? {
        let row = cell.source
        guard let check = row.sectorCheck, check.status == .mismatch, let expected = check.expected else { return nil }
        if row.ownConfirmation != nil || row.sectorStatus == .verifiedOnSite { return nil }
        if row.sectors == [expected] { return nil }
        return .sector(cellId: cell.id, pci: cell.pci, current: row.sectors, expected: expected)
    }

    /// Les problèmes tels que la fiche les montre : un PCI se corrige d'un seul envoi (SECTOR-PCI r1),
    /// donc ses cellules qui portent le même écart ne font qu'une ligne. L'état du dossier, lui, lit tout.
    static func shown(_ issues: [Issue]) -> [Issue] {
        var seen = Set<String>()
        return issues.filter { issue in
            guard case .sector(_, let pci?, let current, let expected) = issue else { return true }
            return seen.insert("\(pci)|\(current)|\(expected)").inserted
        }
    }

    /// Vrai si la correction de cette ligne porte sur `itemId`, seul ou avec le reste de son PCI.
    static func corrects(_ issue: Issue, itemId: String, in cells: [IdentifiedCell]) -> Bool {
        guard case .sector(let cellId, _, _, _) = issue else { return false }
        return sectorCorrection(cellId: cellId, in: cells)?.cells.contains { $0.id == itemId } == true
    }

    /// La fiche ouverte depuis une cellule commence par le problème de cette cellule : le premier
    /// « Corriger le secteur » visible en concernait sinon une autre.
    static func shown(_ issues: [Issue], openedOn itemId: String, in cells: [IdentifiedCell]) -> [Issue] {
        let shown = shown(issues)
        return shown.filter { corrects($0, itemId: itemId, in: cells) }
            + shown.filter { !corrects($0, itemId: itemId, in: cells) }
    }

    /// Ce que corrige une ligne de secteur : la cellule signalée, avec celles du même PCI, comme Android.
    static func sectorCorrection(cellId: String, in cells: [IdentifiedCell]) -> (item: MyIdentification, cells: [MyIdentification])? {
        guard let cell = cells.first(where: { $0.id == cellId }) else { return nil }
        let row = cell.pci?.nilIfBlank.map { pci in cells.filter { $0.pci == pci } } ?? [cell]
        return (cell.source, row.map(\.source))
    }

    /// Les problèmes du dossier : conflit, secteurs contredits, puis lignes d'audit par priorité.
    static func issues(of group: IdentifiedNodeGroup, flags: [(flag: IdentificationReviewFlag, cellId: String?)]) -> [Issue] {
        var issues: [Issue] = []
        if group.conflict {
            let row = group.representative
            issues.append(.conflict(siteId: row.conflictSiteId, validations: row.conflictSiteValidations,
                                    address: row.conflictSiteAddress))
        }
        issues += group.cells.compactMap(sectorIssue)
        let audits = flags.enumerated().sorted { ($0.element.flag.priority, $0.offset) < ($1.element.flag.priority, $1.offset) }
        issues += audits.map { .audit(reason: $0.element.flag.reason, priority: $0.element.flag.priority, cellId: $0.element.cellId) }
        return issues
    }

    /// Un niveau 3 de l'audit se lit dans le dossier, mais ne le met pas « À vérifier ».
    private static func demandsAttention(_ issue: Issue) -> Bool {
        if case .audit(_, let priority, _) = issue { return priority <= 2 }
        return true
    }

    static func state(of group: IdentifiedNodeGroup, issues: [Issue]) -> State {
        // Une ligne d'audit ouverte reste à vérifier même après un geste ailleurs dans le dossier.
        if issues.contains(where: { if case .audit(_, let priority, _) = $0 { return priority <= 2 }; return false }) {
            return .priority
        }
        if group.reviewedAt != nil { return .verified }
        return issues.contains(where: demandsAttention) ? .priority : .unchecked
    }

    /// Les lignes d'audit par dossier, rattachées par l'identifiant EXACT de la ligne signalée (ligne
    /// nœud ou ligne d'une cellule). Une ligne qu'aucun dossier ne porte (liste partielle, ligne retirée
    /// depuis), ou que deux dossiers portent, n'est rattachée à rien : jamais à un numéro semblable.
    static func flagsByGroup(_ flags: [IdentificationReviewFlag], items: [MyIdentification],
                             groups: [IdentifiedNodeGroup]) -> [String: [(flag: IdentificationReviewFlag, cellId: String?)]] {
        guard !flags.isEmpty else { return [:] }
        let groupsById = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var owners: [String: (group: String, cell: String?, siteId: String)] = [:]
        var ambiguous = Set<String>()
        for item in items {
            let node = IdentifiedNodeGroup.node(of: item)
            guard node.kind != .unassigned, let group = groupsById[node.key] else { continue }
            let isNodeRow = item.kind == .enb || item.kind == .gnb
            let cell = isNodeRow ? nil : IdentifiedNodeGroup.cellKey(of: item, kind: node.kind, nodeKey: node.key)
            if let previous = owners[item.id], previous.group != group.id || previous.cell != cell {
                ambiguous.insert(item.id)
            }
            owners[item.id] = (group.id, cell, item.siteId)
        }
        var result: [String: [(flag: IdentificationReviewFlag, cellId: String?)]] = [:]
        for flag in flags where !ambiguous.contains(flag.validationId) {
            guard let owner = owners[flag.validationId] else { continue }
            if let siteId = flag.siteId, siteId != owner.siteId { continue }
            result[owner.group, default: []].append((flag, owner.cell))
        }
        return result
    }

    /// Chaque dossier (hors cellules sans nœud) avec son état, par identifiant de dossier.
    static func review(_ groups: [IdentifiedNodeGroup], items: [MyIdentification],
                       flags: [IdentificationReviewFlag]) -> [String: Reviewed] {
        let byGroup = flagsByGroup(flags, items: items, groups: groups)
        var result: [String: Reviewed] = [:]
        for group in groups where group.kind != .unassigned {
            let issues = issues(of: group, flags: byGroup[group.id] ?? [])
            result[group.id] = Reviewed(state: state(of: group, issues: issues), issues: issues)
        }
        return result
    }

    static func counts(_ reviewed: [Reviewed]) -> Counts {
        var counts = Counts()
        for item in reviewed {
            switch item.state {
            case .priority: counts.priority += 1
            case .unchecked: counts.unchecked += 1
            case .verified: counts.verified += 1
            }
        }
        return counts
    }

    /// Le total de l'e-mail et du résumé : des supports (support et opérateur), pas des lignes.
    static func supportCount(_ groups: [IdentifiedNodeGroup]) -> Int {
        Set(groups.filter { $0.kind != .unassigned }
            .map { "\($0.representative.siteId)|\($0.representative.operatorName ?? "")" }).count
    }

    /// En arrivant, « À vérifier » s'il reste quelque chose, sinon « Toutes » ; « Vérifiées »
    /// n'existe pas sans la revue servie. `defaultFilter` : le choix déjà fait à l'arrivée, qui ne
    /// bouge plus quand d'autres pages changent les comptes.
    static func effectiveFilter(chosen: Filter?, counts: Counts, supported: Bool, defaultFilter: Filter? = nil) -> Filter {
        let filter = chosen ?? defaultFilter ?? (counts.priority > 0 ? .priority : .all)
        return filter == .verified && !supported ? .all : filter
    }

    /// À vérifier d'abord, puis non vérifiés, puis vérifiés ; dans chaque état, l'ordre du serveur
    /// (le plus récent d'abord, stable d'une page à l'autre). Les cellules sans nœud ferment la liste.
    static func ordered(_ groups: [IdentifiedNodeGroup], reviewed: [String: Reviewed], filter: Filter) -> [IdentifiedNodeGroup] {
        let kept = groups.enumerated().filter { _, group in
            switch filter {
            case .all: return true
            case .priority: return reviewed[group.id]?.state == .priority
            case .verified: return reviewed[group.id]?.state == .verified
            }
        }
        return kept.sorted { lhs, rhs in
            let a = reviewed[lhs.element.id]?.state.rawValue ?? Int.max
            let b = reviewed[rhs.element.id]?.state.rawValue ?? Int.max
            return (a, lhs.offset) < (b, rhs.offset)
        }.map(\.element)
    }
}
