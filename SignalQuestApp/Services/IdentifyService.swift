import Foundation

/// Charge d'une identification directe (`POST /api/android/map/identify/direct`).
///
/// ⚠️ Le PLMN voyage sous les noms `mobileCountryCode` / `mobileNetworkCode`, PAS
/// `mcc` / `mnc`. Le contrat serveur (`DirectIdentifyBody`) ne déclare que les
/// premiers, et seuls ceux-là sont lus — `mcc`/`mnc` n'apparaissent nulle part
/// dans la route. Envoyer les seconds revient donc à n'envoyer AUCUN PLMN, et le
/// serveur ne peut plus rattacher l'identification au bon opérateur : selon les
/// droits du compte, il refuse (`MISSING_PLMN`, `OPERATOR_NOT_ALLOWED`) ou se
/// rabat sur le champ hérité `operator`. C'était le cas de tous les appels iOS
/// jusqu'ici.
struct IdentifyDirectRequest: Sendable {
    /// Site cible. Obligatoire côté serveur (`MISSING_SITE_ID` sinon).
    var siteId: String
    var enb: String?
    var gnb: String?
    /// Au moins un de `enb`, `gnb`, `pci` doit être présent
    /// (`MISSING_CELL_IDENTIFIERS` sinon).
    var pci: Int?
    var cellId: String?
    /// Identité cellule complète (ECI/NCI). En CHAÎNE : le serveur la relit en
    /// `BigInt`, et un NCI 5G dépasse la précision d'un `Double` JSON.
    var ci: String?
    /// `4G` / `5G`. Le serveur en dérive la canonicalisation NR et le secteur.
    var tech: String?
    var band: Int?
    var earfcn: Int?
    /// Secteur imposé. Laissé nil, le serveur le dérive lui-même (règle PCI/PSS),
    /// ce qui est préférable : sa règle fait autorité sur le calcul client.
    var sectorIndex: Int?
    var operatorName: String?
    /// Clé canonique du réseau servant. `operatorName` reste le champ hérité :
    /// il ne doit jamais être la seule preuve d'identité réseau.
    var operatorKey: String?
    var marketCode: String?
    var rawOperatorName: String?
    /// PLMN servant complet, conservé en chaîne pour préserver les MNC comme
    /// `001`. MCC/MNC restent envoyés séparément pour les anciens serveurs.
    var observedPlmn: String?
    var mcc: String?
    var mnc: String?
    var simPlmn: String?
    var isRoaming: Bool?
    var networkIdentitySource: String?
    var latitude: Double?
    var longitude: Double?

    init(
        siteId: String,
        enb: String? = nil,
        gnb: String? = nil,
        pci: Int? = nil,
        cellId: String? = nil,
        ci: String? = nil,
        tech: String? = nil,
        band: Int? = nil,
        earfcn: Int? = nil,
        sectorIndex: Int? = nil,
        operatorName: String? = nil,
        operatorKey: String? = nil,
        marketCode: String? = nil,
        rawOperatorName: String? = nil,
        observedPlmn: String? = nil,
        mcc: String? = nil,
        mnc: String? = nil,
        simPlmn: String? = nil,
        isRoaming: Bool? = nil,
        networkIdentitySource: String? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil
    ) {
        self.siteId = siteId
        self.enb = enb
        self.gnb = gnb
        self.pci = pci
        self.cellId = cellId
        self.ci = ci
        self.tech = tech
        self.band = band
        self.earfcn = earfcn
        self.sectorIndex = sectorIndex
        self.operatorName = operatorName
        self.operatorKey = operatorKey
        self.marketCode = marketCode
        self.rawOperatorName = rawOperatorName
        self.observedPlmn = observedPlmn
        self.mcc = mcc
        self.mnc = mnc
        self.simPlmn = simPlmn
        self.isRoaming = isRoaming
        self.networkIdentitySource = networkIdentitySource
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Le PLMN explicite prime. Le couple structuré est un repli sûr car ses
    /// deux composantes ont déjà conservé leur largeur d'origine.
    var resolvedObservedPlmn: String? {
        if let observedPlmn = Self.normalizedPlmn(observedPlmn) { return observedPlmn }
        guard let mcc = Self.normalizedDigits(mcc, allowedLengths: [3]),
              let mnc = Self.normalizedDigits(mnc, allowedLengths: [2, 3]) else {
            return nil
        }
        return mcc + mnc
    }

    private static func normalizedPlmn(_ value: String?) -> String? {
        normalizedDigits(value, allowedLengths: [5, 6])
    }

    private static func normalizedDigits(_ value: String?, allowedLengths: Set<Int>) -> String? {
        guard let normalized = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              allowedLengths.contains(normalized.count),
              normalized.allSatisfy(\.isNumber) else {
            return nil
        }
        return normalized
    }
}

/// Corps d'`identify/direct`, repris tel quel par la déclaration d'un opérateur (OP-DECL-1 §3 :
/// « même mesure »). Seul `operator` change : l'opérateur déclaré au lieu de celui du relevé.
struct IdentifyDirectBody: Encodable {
    let siteId: String
    let enb: String?
    let gnb: String?
    let pci: Int?
    let cellId: String?
    let ci: String?
    let tech: String?
    let band: Int?
    let earfcn: Int?
    let sectorIndex: Int?
    let `operator`: String?
    let operatorKey: String?
    let marketCode: String?
    let rawOperatorName: String?
    let observedPlmn: String?
    let simPlmn: String?
    let isRoaming: Bool?
    let mobileCountryCode: String?
    let mobileNetworkCode: String?
    let networkIdentitySource: String?
    let userLat: Double?
    let userLng: Double?

    init(_ request: IdentifyDirectRequest, declaring declaredOperator: String? = nil) {
        siteId = request.siteId
        enb = request.enb
        gnb = request.gnb
        pci = request.pci
        cellId = request.cellId
        ci = request.ci
        tech = request.tech
        band = request.band
        earfcn = request.earfcn
        sectorIndex = request.sectorIndex
        `operator` = declaredOperator ?? request.operatorName
        operatorKey = request.operatorKey
        marketCode = request.marketCode
        rawOperatorName = request.rawOperatorName
        observedPlmn = request.resolvedObservedPlmn
        simPlmn = request.simPlmn
        isRoaming = request.isRoaming
        mobileCountryCode = request.mcc
        mobileNetworkCode = request.mnc
        networkIdentitySource = request.networkIdentitySource
        userLat = request.latitude
        userLng = request.longitude
    }
}

/// OP-DECL-1 §3 : le 409 `IDENTIFY_OPERATOR_MISMATCH` porte `declarable: true` quand le relevé
/// pourrait prouver l'opérateur sur ce support, et `declarableOperator` (clé canonique).
struct OperatorDeclarationOffer: Equatable, Sendable {
    let operatorKey: String

    init(operatorKey: String) { self.operatorKey = operatorKey }

    /// Nil si le refus ne propose rien : `declarable` absent ou faux, ou opérateur manquant.
    init?(refusalBody: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: refusalBody) as? [String: Any],
              object["declarable"] as? Bool == true,
              let key = (object["declarableOperator"] as? String)?.trimmingCharacters(in: .whitespaces),
              !key.isEmpty else { return nil }
        operatorKey = key.uppercased()
    }
}

/// Une identification en direct : réussie, ou refusée avec « Le déclarer ? » à proposer.
enum IdentifyDirectOutcome: Equatable {
    case identified(IdentifyResult)
    case declarable(OperatorDeclarationOffer)
}

/// Refus de `POST /api/sites/{supId}/operator-declarations` que l'app sait nommer.
enum OperatorDeclarationRefusal: String, Equatable, Sendable {
    case plmnMismatch = "PLMN_MISMATCH"
    case roaming = "ROAMING"
    case nodeNotOnSite = "NODE_NOT_ON_SITE"
    case tooFar = "TOO_FAR"
    case positionMissing = "POSITION_MISSING"
    case siteUnavailable = "SITE_UNAVAILABLE"
    /// 409 `OPERATOR_ALREADY_ON_SITE` : l'opérateur est déjà officiel sur ce support.
    case alreadyOnSite = "OPERATOR_ALREADY_ON_SITE"
    /// `reason` absent ou nouveau : le titre seul.
    case unknown = ""

    /// `reason` du 409 `DECLARATION_PROOF_INVALID`.
    init?(proofRefusalBody: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: proofRefusalBody) as? [String: Any],
              let reason = object["reason"] as? String else { return nil }
        self = OperatorDeclarationRefusal(rawValue: reason) ?? .unknown
    }
}

/// Réponse d'une déclaration, hors erreurs de transport et refus génériques (400, 401, 429).
enum OperatorDeclarationOutcome: Equatable {
    /// 201 : la déclaration est faite et l'identification écrite.
    case declared(siteId: String)
    /// 409 `ALREADY_DECLARED` : quelqu'un l'a déclaré entre-temps ; l'app retente identify/direct.
    case alreadyDeclared
    case refused(OperatorDeclarationRefusal)
}

/// Une ligne de « Mes déclarations » (`GET /api/me/operator-declarations`, OP-DECL-1 §2).
struct MyOperatorDeclaration: Decodable, Equatable, Identifiable, Sendable {
    enum Status: Equatable, Sendable {
        case active, rejected, withdrawn, supersededOfficial, unknown
    }

    let id: String
    let siteId: String
    let commune: String?
    /// Clé canonique en majuscules.
    let operatorKey: String
    let status: Status
    let declaredAt: Date?
    let reviewedAt: Date?
    let nodes: [OperatorDeclarationNode]

    enum CodingKeys: String, CodingKey { case id, siteId, commune, `operator`, status, declaredAt, reviewedAt, nodes }

    init(id: String, siteId: String, commune: String? = nil, operatorKey: String, status: Status,
         declaredAt: Date? = nil, reviewedAt: Date? = nil, nodes: [OperatorDeclarationNode] = []) {
        self.id = id
        self.siteId = siteId
        self.commune = commune
        self.operatorKey = operatorKey
        self.status = status
        self.declaredAt = declaredAt
        self.reviewedAt = reviewedAt
        self.nodes = nodes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.decodeFlexibleString(forKey: .id), !id.isEmpty,
              let siteId = c.decodeFlexibleString(forKey: .siteId), !siteId.isEmpty,
              let key = c.decodeFlexibleString(forKey: .operator)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "déclaration incomplète")
        }
        self.id = id
        self.siteId = siteId
        commune = c.decodeFlexibleString(forKey: .commune).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        operatorKey = key.uppercased()
        switch c.decodeFlexibleString(forKey: .status) {
        case "active": status = .active
        case "rejected": status = .rejected
        case "withdrawn": status = .withdrawn
        case "superseded_official": status = .supersededOfficial
        default: status = .unknown
        }
        declaredAt = c.decodeFlexibleString(forKey: .declaredAt).flatMap(SQDateParsing.parse)
        reviewedAt = c.decodeFlexibleString(forKey: .reviewedAt).flatMap(SQDateParsing.parse)
        nodes = c.decodeLossyArray([OperatorDeclarationNode].self, forKey: .nodes).filter { $0.identifier != nil }
    }
}

/// `{ declarations: [...] }` ; une ligne illisible est ignorée, pas toute la liste.
struct MyOperatorDeclarationsResponse: Decodable {
    let declarations: [MyOperatorDeclaration]
    enum CodingKeys: String, CodingKey { case declarations }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        declarations = c.decodeLossyArray([MyOperatorDeclaration].self, forKey: .declarations)
    }
}

/// Garde le corps d'un refus le temps de la requête (lu par `APIEndpoint.onErrorResponse`).
final class RefusalBody: @unchecked Sendable {
    private let lock = NSLock()
    private var status: Int?
    private var data: Data?

    func keep(status: Int, body: Data) {
        lock.lock(); defer { lock.unlock() }
        self.status = status
        data = body
    }

    /// Le dernier corps reçu, s'il vient bien d'une réponse `status`.
    func body(for status: Int) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return self.status == status ? data : nil
    }
}

/// Identification d'une cellule observée → site ANFR/ISED
/// (`POST /api/android/map/identify/direct`). Le serveur croise les
/// identifiants radio + position et confirme l'antenne.
protocol IdentifyServicing: Sendable {
    func identify(_ request: IdentifyDirectRequest) async throws -> IdentifyResult

    /// identify/direct au geste en direct (OP-DECL-1 §3) : un refus `declarable` revient en
    /// `.declarable` au lieu d'une erreur. Jamais depuis la file hors ligne.
    func identifyOfferingDeclaration(_ request: IdentifyDirectRequest) async throws -> IdentifyDirectOutcome

    /// Déclare `operatorKey` sur le support de `request`, avec la même mesure
    /// (`POST /api/sites/{supId}/operator-declarations`). Une clé par geste.
    func declareOperator(_ operatorKey: String, request: IdentifyDirectRequest, idempotencyKey: String) async throws -> OperatorDeclarationOutcome

    /// « Mes déclarations » : toutes, la plus récente d'abord (`GET /api/me/operator-declarations`).
    func myOperatorDeclarations() async throws -> [MyOperatorDeclaration]

    /// Retrait d'une déclaration active par son auteur. `false` sur 404 : elle n'est plus active.
    func withdrawOperatorDeclaration(siteId: String, id: String) async throws -> Bool

    /// Liste des identifications de l'utilisateur (compte partagé Android/iOS).
    /// `includeRelated` ajoute les lignes PCI/Cell ID en plus des nœuds eNB/gNB.
    func mine(includeRelated: Bool) async throws -> [MyIdentification]

    /// Une page de « Mes identifications » v2 (`?v=2`) : nœuds du plus récent au plus
    /// ancien, puis cellules orphelines. `cursor` est le `nextCursor` de la page
    /// précédente, renvoyé avec les mêmes filtres ; `conflictOnly` filtre côté serveur
    /// les nœuds en conflit (`conflict=only`).
    func minePage(cursor: String?, conflictOnly: Bool, includeRelated: Bool, limit: Int?) async throws -> MyIdentificationsPage

    /// Les lignes d'un nœud sur un support (`siteId=` par égalité exacte, sans alias ANFR,
    /// et `enb=`/`gnb=`), cellules comprises. Le curseur est lié aux filtres. Une ligne
    /// absente tant que `nextCursor` n'est pas épuisé n'est pas une ligne qui n'existe pas.
    func minePage(cursor: String?, siteId: String, enb: String?, gnb: String?) async throws -> MyIdentificationsPage

    /// Déplace un nœud vers le support du consensus, recalculé par le serveur.
    /// `toSiteId` est le support AFFICHÉ au membre : s'il ne correspond plus,
    /// `409 CONSENSUS_TARGET_CHANGED` plutôt qu'un déplacement vers un support non vu.
    func adoptConsensus(fromSiteId: String, toSiteId: String, enb: String?, gnb: String?) async throws -> EditSiteResult

    /// Même chose pour le dossier d'UN opérateur : le numéro de nœud peut être porté par deux
    /// opérateurs sur le même support (deux dossiers), le serveur ne traite alors que celui nommé.
    func adoptConsensus(fromSiteId: String, toSiteId: String, enb: String?, gnb: String?, operatorName: String?) async throws -> EditSiteResult

    /// Retrait (soft) d'une identification de l'utilisateur. Idempotent.
    func withdraw(
        siteId: String,
        enb: String?,
        gnb: String?,
        pci: String?,
        cellId: String?,
        ci: String?,
        tech: String?,
        reason: String?
    ) async throws -> WithdrawResult

    /// Suppression DÉFINITIVE (hard delete) des contributions SOLO de l'utilisateur pour un
    /// nœud/cellule. Les lignes confirmées par autrui sont seulement retirées (soft) — jamais
    /// effacées. Owner-scoped, irréversible pour les lignes solo. Idempotent.
    func delete(
        siteId: String,
        enb: String?,
        gnb: String?,
        pci: String?,
        cellId: String?,
        ci: String?,
        tech: String?,
        reason: String?
    ) async throws -> DeleteResult

    /// Ré-attribue un nœud eNB/gNB de l'utilisateur vers un AUTRE site (cascade
    /// toutes ses cellules). Owner-scoped, idempotent.
    func editSite(
        fromSiteId: String,
        toSiteId: String,
        enb: String?,
        gnb: String?,
        reason: String?
    ) async throws -> EditSiteResult

    /// Même chose pour le dossier d'UN opérateur (champ `operator` de la route) : sans lui, toutes
    /// les lignes du nœud bougent, celles de l'autre opérateur comprises.
    func editSite(
        fromSiteId: String,
        toSiteId: String,
        enb: String?,
        gnb: String?,
        reason: String?,
        operatorName: String?
    ) async throws -> EditSiteResult

    /// Corrige le(s) secteur(s) d'une cellule (PCI/CellID). Le secteur saisi est écrit ;
    /// la réponse porte, en France, le secteur déduit du PCI comme référence (`derived`).
    func editSectors(
        siteId: String,
        enb: String?,
        gnb: String?,
        pci: String?,
        cellId: String?,
        ci: String?,
        tech: String?,
        operatorName: String,
        marketCode: String?,
        sectors: [Int]
    ) async throws -> EditSectorsResult

    /// « Je confirme ce secteur » (SECTOR-ORIGIN r1) : même ciblage qu'`editSectors`, avec les
    /// secteurs que le membre a sous les yeux. Ne change pas le secteur. `409 SECTOR_CHANGED` si
    /// la ligne porte un autre secteur : rien n'est confirmé.
    func confirmSector(
        siteId: String,
        enb: String?,
        gnb: String?,
        pci: String?,
        cellId: String?,
        ci: String?,
        tech: String?,
        operatorName: String,
        marketCode: String?,
        sectors: [Int]
    ) async throws -> ConfirmSectorResult

    /// Liste à vérifier du membre, déjà triée (contrat identification-review-apps-v1 §1).
    func reviewFlags() async throws -> [IdentificationReviewFlag]

    /// « Tout est correct » : le membre garde tel quel SON nœud actif sur ce support, et ses cellules
    /// (§2). Rien ne change, sauf la date de revue et la fermeture des lignes à vérifier de ce nœud.
    func keepReview(siteId: String, operatorName: String, enb: String?, gnb: String?) async throws -> IdentificationReviewKeep
}

extension IdentifyServicing {
    /// Sans revue (doublures de test, ancien service) : une annulation, jamais « rien à vérifier ».
    func reviewFlags() async throws -> [IdentificationReviewFlag] { throw APIError.cancelled }

    func keepReview(siteId: String, operatorName: String, enb: String?, gnb: String?) async throws -> IdentificationReviewKeep {
        throw APIError.cancelled
    }

    func identifyOfferingDeclaration(_ request: IdentifyDirectRequest) async throws -> IdentifyDirectOutcome {
        .identified(try await identify(request))
    }

    func declareOperator(_ operatorKey: String, request: IdentifyDirectRequest, idempotencyKey: String) async throws -> OperatorDeclarationOutcome {
        throw APIError.cancelled
    }

    func myOperatorDeclarations() async throws -> [MyOperatorDeclaration] { [] }

    func withdrawOperatorDeclaration(siteId: String, id: String) async throws -> Bool {
        throw APIError.cancelled
    }

    func confirmSector(
        siteId: String, enb: String?, gnb: String?, pci: String?, cellId: String?, ci: String?,
        tech: String?, operatorName: String, marketCode: String?, sectors: [Int]
    ) async throws -> ConfirmSectorResult {
        throw APIError.cancelled
    }

    func minePage(cursor: String?, conflictOnly: Bool, includeRelated: Bool, limit: Int?) async throws -> MyIdentificationsPage {
        throw APIError.cancelled
    }

    func minePage(cursor: String?, siteId: String, enb: String?, gnb: String?) async throws -> MyIdentificationsPage {
        throw APIError.http(status: 400, code: "INVALID_FILTER", message: "", requestId: nil, retryAfter: nil)
    }

    func adoptConsensus(fromSiteId: String, toSiteId: String, enb: String?, gnb: String?) async throws -> EditSiteResult {
        throw APIError.cancelled
    }

    /// Doublures sans opérateur : elles gardent leur comportement d'avant.
    func adoptConsensus(fromSiteId: String, toSiteId: String, enb: String?, gnb: String?, operatorName: String?) async throws -> EditSiteResult {
        try await adoptConsensus(fromSiteId: fromSiteId, toSiteId: toSiteId, enb: enb, gnb: gnb)
    }

    func editSite(fromSiteId: String, toSiteId: String, enb: String?, gnb: String?, reason: String?, operatorName: String?) async throws -> EditSiteResult {
        try await editSite(fromSiteId: fromSiteId, toSiteId: toSiteId, enb: enb, gnb: gnb, reason: reason)
    }
}

final class IdentifyService: IdentifyServicing {
    private let api: APIClient
    init(api: APIClient) { self.api = api }

    func identify(_ request: IdentifyDirectRequest) async throws -> IdentifyResult {
        try await api.requestJSON(
            "/api/android/map/identify/direct",
            method: .post,
            body: IdentifyDirectBody(request)
        )
    }

    func identifyOfferingDeclaration(_ request: IdentifyDirectRequest) async throws -> IdentifyDirectOutcome {
        let refusal = RefusalBody()
        var endpoint = APIEndpoint(
            path: "/api/android/map/identify/direct",
            method: .post,
            headers: ["Content-Type": "application/json"],
            body: try JSONEncoder.signalQuest.encode(IdentifyDirectBody(request))
        )
        endpoint.onErrorResponse = { status, body in refusal.keep(status: status, body: body) }
        do {
            return .identified(try await api.request(endpoint, as: IdentifyResult.self))
        } catch let error as APIError {
            if case .http(409, "IDENTIFY_OPERATOR_MISMATCH", _, _, _) = error,
               let body = refusal.body(for: 409),
               let offer = OperatorDeclarationOffer(refusalBody: body) {
                return .declarable(offer)
            }
            throw error
        }
    }

    func declareOperator(
        _ operatorKey: String,
        request: IdentifyDirectRequest,
        idempotencyKey: String
    ) async throws -> OperatorDeclarationOutcome {
        let refusal = RefusalBody()
        let path = "/api/sites/\(request.siteId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? request.siteId)/operator-declarations"
        var endpoint = APIEndpoint(
            path: path,
            method: .post,
            headers: ["Content-Type": "application/json"],
            body: try JSONEncoder.signalQuest.encode(IdentifyDirectBody(request, declaring: operatorKey)),
            idempotencyKey: idempotencyKey
        )
        endpoint.onErrorResponse = { status, body in refusal.keep(status: status, body: body) }
        do {
            let result = try await api.request(endpoint, as: IdentifyResult.self)
            return .declared(siteId: result.siteId ?? request.siteId)
        } catch let error as APIError {
            guard case .http(409, let code, _, _, _) = error else { throw error }
            switch code {
            case "ALREADY_DECLARED": return .alreadyDeclared
            case "OPERATOR_ALREADY_ON_SITE": return .refused(.alreadyOnSite)
            case "DECLARATION_PROOF_INVALID":
                let reason = refusal.body(for: 409).flatMap(OperatorDeclarationRefusal.init(proofRefusalBody:))
                return .refused(reason ?? .unknown)
            default: throw error
            }
        }
    }

    func myOperatorDeclarations() async throws -> [MyOperatorDeclaration] {
        try await api.request(
            APIEndpoint(path: "/api/me/operator-declarations"),
            as: MyOperatorDeclarationsResponse.self
        ).declarations
    }

    func withdrawOperatorDeclaration(siteId: String, id: String) async throws -> Bool {
        let site = siteId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? siteId
        let declaration = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        do {
            try await api.request(APIEndpoint(path: "/api/sites/\(site)/operator-declarations/\(declaration)", method: .delete))
            return true
        } catch let error as APIError {
            if case .http(404, _, _, _, _) = error { return false }
            throw error
        }
    }

    func mine(includeRelated: Bool = false) async throws -> [MyIdentification] {
        var query: [URLQueryItem] = []
        if includeRelated { query.append(URLQueryItem(name: "include", value: "related")) }
        let response = try await api.request(
            APIEndpoint(path: "/api/android/map/identify/mine", query: query),
            as: MyIdentificationsResponse.self
        )
        return response.identifications
    }

    func minePage(cursor: String?, conflictOnly: Bool, includeRelated: Bool, limit: Int?) async throws -> MyIdentificationsPage {
        var query = [URLQueryItem(name: "v", value: "2")]
        if includeRelated { query.append(URLQueryItem(name: "include", value: "related")) }
        if conflictOnly { query.append(URLQueryItem(name: "conflict", value: "only")) }
        if let limit { query.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await api.request(
            APIEndpoint(path: "/api/android/map/identify/mine", query: query),
            as: MyIdentificationsPage.self
        )
    }

    func minePage(cursor: String?, siteId: String, enb: String?, gnb: String?) async throws -> MyIdentificationsPage {
        var query = [URLQueryItem(name: "v", value: "2"), URLQueryItem(name: "include", value: "related"),
                     URLQueryItem(name: "siteId", value: siteId)]
        if let enb { query.append(URLQueryItem(name: "enb", value: enb)) }
        if let gnb { query.append(URLQueryItem(name: "gnb", value: gnb)) }
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await api.request(
            APIEndpoint(path: "/api/android/map/identify/mine", query: query),
            as: MyIdentificationsPage.self
        )
    }

    func reviewFlags() async throws -> [IdentificationReviewFlag] {
        // `reason` suit Accept-Language : la langue de l'app, pas celle de la région.
        let language = APIError.appLanguageIsFrench ? "fr" : "en"
        return try await api.request(
            APIEndpoint(path: "/api/android/map/identify/review", headers: ["Accept-Language": language]),
            as: IdentificationReviewResponse.self
        ).reviews
    }

    func keepReview(siteId: String, operatorName: String, enb: String?, gnb: String?) async throws -> IdentificationReviewKeep {
        // Exactement un des deux nœuds : un nil n'est pas encodé.
        struct Body: Encodable {
            let siteId: String
            let `operator`: String
            let enb: String?
            let gnb: String?
        }
        return try await api.requestJSON(
            "/api/android/map/identify/review/keep",
            method: .post,
            body: Body(siteId: siteId, operator: operatorName, enb: gnb == nil ? enb : nil, gnb: gnb)
        )
    }

    /// Le champ `operator` des déplacements : absent quand on ne sait pas lequel (tout le numéro bouge).
    private static func operatorField(_ name: String?) -> String? {
        let value = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    func adoptConsensus(fromSiteId: String, toSiteId: String, enb: String?, gnb: String?) async throws -> EditSiteResult {
        try await adoptConsensus(fromSiteId: fromSiteId, toSiteId: toSiteId, enb: enb, gnb: gnb, operatorName: nil)
    }

    func adoptConsensus(fromSiteId: String, toSiteId: String, enb: String?, gnb: String?, operatorName: String?) async throws -> EditSiteResult {
        struct Body: Encodable {
            let fromSiteId: String
            let toSiteId: String
            let enb: String?
            let gnb: String?
            let `operator`: String?
            let adoptConsensus = true
        }
        return try await api.requestJSON(
            "/api/android/map/identify/edit-site",
            method: .post,
            body: Body(fromSiteId: fromSiteId, toSiteId: toSiteId, enb: enb, gnb: gnb, operator: Self.operatorField(operatorName))
        )
    }

    func withdraw(
        siteId: String,
        enb: String?,
        gnb: String?,
        pci: String?,
        cellId: String?,
        ci: String?,
        tech: String?,
        reason: String?
    ) async throws -> WithdrawResult {
        struct Body: Encodable {
            let siteId: String
            let enb: String?
            let gnb: String?
            let pci: String?
            let cellId: String?
            let ci: String?
            let tech: String?
            let reason: String?
        }
        return try await api.requestJSON(
            "/api/android/map/identify/withdraw",
            method: .post,
            body: Body(siteId: siteId, enb: enb, gnb: gnb, pci: pci, cellId: cellId, ci: ci, tech: tech, reason: reason)
        )
    }

    func delete(
        siteId: String,
        enb: String?,
        gnb: String?,
        pci: String?,
        cellId: String?,
        ci: String?,
        tech: String?,
        reason: String?
    ) async throws -> DeleteResult {
        struct Body: Encodable {
            let siteId: String
            let enb: String?
            let gnb: String?
            let pci: String?
            let cellId: String?
            let ci: String?
            let tech: String?
            let reason: String?
        }
        return try await api.requestJSON(
            "/api/android/map/identify/delete",
            method: .post,
            body: Body(siteId: siteId, enb: enb, gnb: gnb, pci: pci, cellId: cellId, ci: ci, tech: tech, reason: reason)
        )
    }

    func editSite(
        fromSiteId: String,
        toSiteId: String,
        enb: String?,
        gnb: String?,
        reason: String?
    ) async throws -> EditSiteResult {
        try await editSite(fromSiteId: fromSiteId, toSiteId: toSiteId, enb: enb, gnb: gnb, reason: reason, operatorName: nil)
    }

    func editSite(
        fromSiteId: String,
        toSiteId: String,
        enb: String?,
        gnb: String?,
        reason: String?,
        operatorName: String?
    ) async throws -> EditSiteResult {
        struct Body: Encodable {
            let fromSiteId: String
            let toSiteId: String
            let enb: String?
            let gnb: String?
            let reason: String?
            let `operator`: String?
        }
        return try await api.requestJSON(
            "/api/android/map/identify/edit-site",
            method: .post,
            body: Body(fromSiteId: fromSiteId, toSiteId: toSiteId, enb: enb, gnb: gnb, reason: reason, operator: Self.operatorField(operatorName))
        )
    }

    func editSectors(
        siteId: String,
        enb: String?,
        gnb: String?,
        pci: String?,
        cellId: String?,
        ci: String?,
        tech: String?,
        operatorName: String,
        marketCode: String?,
        sectors: [Int]
    ) async throws -> EditSectorsResult {
        struct Body: Encodable {
            let siteId: String
            let enb: String?
            let gnb: String?
            let pci: String?
            let cellId: String?
            let ci: String?
            let tech: String?
            let `operator`: String
            let marketCode: String?
            let sectors: [Int]
        }
        return try await api.requestJSON(
            "/api/android/map/identify/edit-sectors",
            method: .post,
            body: Body(
                siteId: siteId, enb: enb, gnb: gnb, pci: pci, cellId: cellId, ci: ci,
                tech: tech, operator: operatorName, marketCode: marketCode, sectors: sectors
            )
        )
    }

    func confirmSector(
        siteId: String,
        enb: String?,
        gnb: String?,
        pci: String?,
        cellId: String?,
        ci: String?,
        tech: String?,
        operatorName: String,
        marketCode: String?,
        sectors: [Int]
    ) async throws -> ConfirmSectorResult {
        struct Body: Encodable {
            let siteId: String
            let enb: String?
            let gnb: String?
            let pci: String?
            let cellId: String?
            let ci: String?
            let tech: String?
            let `operator`: String
            let marketCode: String?
            let sectors: [Int]
        }
        return try await api.requestJSON(
            "/api/android/map/identify/confirm-sector",
            method: .post,
            body: Body(
                siteId: siteId, enb: enb, gnb: gnb, pci: pci, cellId: cellId, ci: ci,
                tech: tech, operator: operatorName, marketCode: marketCode, sectors: sectors
            )
        )
    }
}
