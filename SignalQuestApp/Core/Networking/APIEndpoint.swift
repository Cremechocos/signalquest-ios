import Foundation

enum HTTPMethod: String, Sendable {
    case get = "GET"
    case post = "POST"
    case patch = "PATCH"
    case put = "PUT"
    case delete = "DELETE"
}

struct APIEndpoint: Sendable {
    var path: String
    var method: HTTPMethod = .get
    var query: [URLQueryItem] = []
    var headers: [String: String] = [:]
    var body: Data?
    var authenticated: Bool = true
    var baseURL: URL?
    /// When true, the client will NOT attempt an automatic refresh + retry on
    /// 401 responses. Used by the refresh endpoint itself to avoid loops.
    var skipsAutoRefresh: Bool = false
    /// Clé d'idempotence envoyée en en-tête `Idempotency-Key`. Auto-générée pour
    /// les POST (créations) afin qu'un rejeu automatique (retry après refresh 401
    /// ou backoff 429) ne crée pas de doublon côté serveur. Comme elle est portée
    /// par la valeur de l'endpoint, elle reste identique sur tous les rejeux d'une
    /// même requête logique.
    var idempotencyKey: String?
    /// Admission locale réévaluée avant chaque émission, y compris les rejeux.
    var validateBeforeSend: (@Sendable () async throws -> Void)?
    /// Overall deadline for one response, distinct from the inactivity timeout.
    var responseDeadline: Duration?
    /// Requête déjà encodée, envoyée telle quelle (requêtes signées E2EE, A.2) ;
    /// prime sur `query`.
    var percentEncodedQuery: String?
    /// Reçoit le statut et le corps d'une réponse hors 2xx, juste avant l'`APIError.http`
    /// qu'elle produit : pour lire les champs qu'un refus ajoute à `code` et `message`
    /// (OP-DECL-1 : `declarable`, `reason`). N'en change ni l'erreur, ni les rejeux.
    var onErrorResponse: (@Sendable (_ status: Int, _ body: Data) -> Void)?

    init(
        path: String,
        method: HTTPMethod = .get,
        query: [URLQueryItem] = [],
        headers: [String: String] = [:],
        body: Data? = nil,
        authenticated: Bool = true,
        baseURL: URL? = nil,
        skipsAutoRefresh: Bool = false,
        idempotencyKey: String? = nil,
        validateBeforeSend: (@Sendable () async throws -> Void)? = nil,
        responseDeadline: Duration? = nil
    ) {
        self.path = path
        self.method = method
        self.query = query
        self.headers = headers
        self.body = body
        self.authenticated = authenticated
        self.baseURL = baseURL
        self.skipsAutoRefresh = skipsAutoRefresh
        self.idempotencyKey = idempotencyKey ?? (method == .post ? UUID().uuidString : nil)
        self.validateBeforeSend = validateBeforeSend
        self.responseDeadline = responseDeadline
    }
}
