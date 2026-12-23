import Foundation
import Network
import os

extension Notification.Name {
    /// Émis quand une requête AUTHENTIFIÉE reçoit un 401 que le refresh n'a PAS pu
    /// récupérer (session réellement expirée : cookie JWT périmé, pas de refresh
    /// glissant). `AuthSessionViewModel` l'observe pour re-router globalement vers
    /// l'écran de login au lieu de laisser des écritures échouer en silence (ROB-02).
    static let sqAuthSessionExpired = Notification.Name("fr.signalquest.ios.authSessionExpired")
    /// Émis quand une action sortante reçoit 403 `EMAIL_NOT_VERIFIED`. L'objet est
    /// le `sessionID` des identifiants qui ont reçu le refus. Un serveur qui
    /// n'expose pas `emailVerified` laissait sinon Profil sans lien de confirmation.
    static let sqEmailVerificationRequired = Notification.Name("fr.signalquest.ios.emailVerificationRequired")
}

/// Le contexte est vérifié à l'émission ET lorsque le main actor traite le
/// signal. Une notification déjà en file ne doit jamais déconnecter le compte B.
struct AuthSessionExpiration: Sendable {
    let credentials: CredentialStore
    let snapshot: CredentialStore.Snapshot
    let localSession: LocalAccountSession?
    /// Le serveur a refusé le compte (403 `ACCOUNT_SUSPENDED`), pas seulement le jeton : le message à
    /// montrer, avec la date de fin quand il l'a donnée.
    var suspensionMessage: String?
    var accountSuspended: Bool { suspensionMessage != nil }

    var isCurrent: Bool {
        credentials.isCurrent(snapshot, matchingRevision: true)
            && LocalAccountScope.sessionSnapshot() == localSession
    }
}

protocol APIClientProtocol: Sendable {
    func request<T: Decodable>(_ endpoint: APIEndpoint, as type: T.Type) async throws -> T
    func request(_ endpoint: APIEndpoint) async throws
    func uploadMultipart<T: Decodable>(
        path: String,
        fields: [String: String],
        fileField: String,
        fileName: String,
        mimeType: String,
        data: Data,
        as type: T.Type
    ) async throws -> T
}

/// Reçu local du transport : la génération appartient à la réponse acceptée,
/// même si une autre connexion commence avant que son appelant reprenne.
struct CredentialResponse<Value> {
    let value: Value
    let credentialSessionID: UUID
}

extension CredentialResponse: Sendable where Value: Sendable {}

/// Sait si la requête attend le retour du réseau (`waitsForConnectivity`) : quand
/// son délai maximal tombe, l'erreur dit alors « hors ligne » et non « trop lent ».
private class ConnectivityTaskDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let waiting = OSAllocatedUnfairLock(initialState: false)
    var isWaitingForConnectivity: Bool { waiting.withLock { $0 } }

    func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        waiting.withLock { $0 = true }
    }
}

private final class SingleAttemptTaskDelegate: ConnectivityTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        // nil rend la réponse 3xx initiale, sans réémettre le corps/nonce.
        completionHandler(nil)
    }
}

/// L34 : suit les octets reçus d'un téléchargement sur disque, et l'arrête dès qu'il se met à
/// attendre le réseau (`waitsForConnectivity` le ferait patienter des jours hors couverture).
private final class DownloadTaskDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private struct State {
        var observation: NSKeyValueObservation?
        var waitedForConnectivity = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let progress: (@Sendable (Int64) -> Void)?

    init(progress: (@Sendable (Int64) -> Void)?) { self.progress = progress }

    var waitedForConnectivity: Bool { state.withLock { $0.waitedForConnectivity } }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        guard let progress else { return }
        let observation = task.observe(\.countOfBytesReceived, options: [.new]) { task, _ in
            progress(task.countOfBytesReceived)
        }
        state.withLock { $0.observation = observation }
    }

    func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        state.withLock { $0.waitedForConnectivity = true }
        task.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        state.withLock { $0.observation?.invalidate(); $0.observation = nil }
    }
}

final class APIClient: APIClientProtocol, @unchecked Sendable {
    let config: AppConfig
    let credentials: CredentialStore
    let cookieStore: AuthCookieStore
    private let session: URLSession
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder
    private let logger = Logger(subsystem: "fr.signalquest.ios", category: "APIClient")
    /// Coalesces concurrent refresh attempts so we hit /api/auth/refresh once
    /// even if several requests 401 at the same time.
    private struct RefreshAttempt {
        let sessionID: UUID
        let task: Task<Void, Error>
    }
    private let refreshState = OSAllocatedUnfairLock<RefreshAttempt?>(initialState: nil)
    private struct Response {
        let data: Data
        let context: CredentialStore.Snapshot
        /// Validateur renvoyé par le serveur, rejoué en `If-None-Match` par les caches métier.
        var etag: String?
    }
    private struct SingleAttemptResponse {
        let data: Data
        let response: HTTPURLResponse
        let context: CredentialStore.Snapshot
    }

    /// Réponses écrites par les versions d'avant : vidées une fois, hors du fil principal.
    private static let purgeLegacyResponses: Void = {
        let key = "SignalQuest.LegacyURLCachePurged.v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        DispatchQueue.global(qos: .utility).async {
            URLCache.shared.removeAllCachedResponses()
            UserDefaults.standard.set(true, forKey: key)
        }
    }()

    /// Session propriétaire du client.
    ///
    /// `URLSession.shared` partageait `HTTPCookieStorage.shared` avec tout le
    /// processus : l'authentification dépendait alors d'un cookie ambiant plutôt
    /// que de l'en-tête posé explicitement, ce qui rendait le comportement
    /// difficile à raisonner (un appel marqué non authentifié partait quand même
    /// avec le cookie) et laissait un cookie survivre à un `clearAll()`.
    ///
    /// `httpCookieStorage = nil` supprime structurellement ce risque.
    ///
    /// Aucun `URLCache` : chaque requête du client ignore le cache à la lecture
    /// (`makeURLRequest`), il ne faisait qu'écrire des réponses privées sur le
    /// disque (SEC-6). Les photos et les tuiles ont leur propre session et leur
    /// cache ; la revalidation par `ETag` passe par l'en-tête posé à la main
    /// (`requestDataWithETag`), pas par ce cache.
    static func makeSession() -> URLSession {
        _ = purgeLegacyResponses
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.httpMaximumConnectionsPerHost = 6
        // Une coupure brève (changement de cellule) ne doit pas faire échouer la
        // requête : on attend le retour du réseau. Les lectures sont bornées à
        // part (`readConnectivityBudget`), sinon elles attendaient jusqu'à 7 jours
        // hors couverture (MES-04).
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }

    init(
        config: AppConfig = .current,
        credentials: CredentialStore = CredentialStore(),
        session: URLSession? = nil,
        decoder: JSONDecoder = .signalQuest,
        encoder: JSONEncoder = .signalQuest
    ) {
        let session = session ?? Self.makeSession()
        _ = Self.pathMonitor
        self.config = config
        self.credentials = credentials
        self.cookieStore = AuthCookieStore(credentials: credentials)
        self.session = session
        self.decoder = decoder
        self.encoder = encoder
    }

    /// Legacy initializer used by tests that still pass `AuthCookieStore`.
    convenience init(
        config: AppConfig = .current,
        cookieStore: AuthCookieStore,
        session: URLSession? = nil,
        decoder: JSONDecoder = .signalQuest,
        encoder: JSONEncoder = .signalQuest
    ) {
        self.init(
            config: config,
            credentials: cookieStore.credentials,
            session: session,
            decoder: decoder,
            encoder: encoder
        )
    }

    // MARK: Public surface

    func request<T: Decodable>(_ endpoint: APIEndpoint, as type: T.Type) async throws -> T {
        let expected = credentials.snapshot().sessionID
        return try await request(endpoint, as: type, expectedSessionID: expected)
    }

    func request<T: Decodable>(_ endpoint: APIEndpoint, as type: T.Type, expectedSessionID: UUID?) async throws -> T {
        let context = credentials.snapshot()
        guard expectedSessionID == nil || context.sessionID == expectedSessionID else { throw APIError.cancelled }
        let result = try await performWithRefresh(endpoint, context: context)
        guard credentials.isCurrent(result.context) else { throw APIError.cancelled }
        let decoded: T
        do {
            decoded = try decoder.decode(T.self, from: result.data)
        } catch {
            // Un contrat serveur qui dérive ne se voyait qu'en « Réponse
            // inattendue » chez l'utilisateur (OBS-01).
            SQDiagnostics.record(error, area: .decoding, context: SQDiagnostics.decodingContext(error, type: T.self))
            throw APIError.decoding(error.localizedDescription)
        }
        guard credentials.isCurrent(result.context) else { throw APIError.cancelled }
        return decoded
    }

    func request(_ endpoint: APIEndpoint) async throws {
        let expected = credentials.snapshot().sessionID
        try await request(endpoint, expectedSessionID: expected)
    }

    func request(_ endpoint: APIEndpoint, expectedSessionID: UUID?) async throws {
        let context = credentials.snapshot()
        guard expectedSessionID == nil || context.sessionID == expectedSessionID else { throw APIError.cancelled }
        let result = try await performWithRefresh(endpoint, context: context)
        guard credentials.isCurrent(result.context) else { throw APIError.cancelled }
    }

    /// Variante brute : renvoie le corps de réponse tel quel. Utilisée par les
    /// caches (tuiles) qui stockent les octets et décodent ensuite.
    func requestData(_ endpoint: APIEndpoint, expectedSessionID: UUID? = nil) async throws -> Data {
        let context = credentials.snapshot()
        guard expectedSessionID == nil || context.sessionID == expectedSessionID else { throw APIError.cancelled }
        let result = try await performWithRefresh(endpoint, context: context)
        guard credentials.isCurrent(result.context) else { throw APIError.cancelled }
        return result.data
    }

    /// Comme `requestData`, avec l'`ETag` de la réponse. Un 304 (l'appelant a envoyé
    /// `If-None-Match`) sort en `APIError.http(status: 304, …)` : la copie locale vaut.
    func requestDataWithETag(_ endpoint: APIEndpoint) async throws -> (data: Data, etag: String?) {
        let context = credentials.snapshot()
        let result = try await performWithRefresh(endpoint, context: context)
        guard credentials.isCurrent(result.context) else { throw APIError.cancelled }
        return (result.data, result.etag)
    }

    /// L34 : un export lourd (« Mes données » : l'archive JSON en flux, jusqu'à environ 620 Mo de
    /// points en CSV) écrit directement dans `destination`, sans passer par la mémoire. Une seule
    /// relance après un 401, une fois la session renouvelée ; jamais de rejeu sur 429 (la limite
    /// des exports se compte en heures). Un statut hors 2xx devient l'`APIError.http` habituel, lu
    /// dans les premiers kilo-octets reçus. `progress` reçoit le nombre d'octets reçus.
    func download(_ endpoint: APIEndpoint, to destination: URL, expectedSessionID: UUID? = nil,
                  progress: (@Sendable (Int64) -> Void)? = nil) async throws -> HTTPURLResponse {
        let context = credentials.snapshot()
        guard expectedSessionID == nil || context.sessionID == expectedSessionID else { throw APIError.cancelled }
        do {
            return try await downloadOnce(endpoint, to: destination, context: context, progress: progress)
        } catch APIError.http(let status, _, _, _, _) where status == 401 && endpoint.authenticated && !endpoint.skipsAutoRefresh {
            try await ensureRefreshed(after: context)
            let retry = try credentials.snapshot(forSession: context)
            return try await downloadOnce(endpoint, to: destination, context: retry, progress: progress)
        }
    }

    private func downloadOnce(_ endpoint: APIEndpoint, to destination: URL, context: CredentialStore.Snapshot,
                              progress: (@Sendable (Int64) -> Void)?) async throws -> HTTPURLResponse {
        let sent = try credentials.snapshot(forSession: context)
        if endpoint.authenticated, sent.accessToken == nil, AppEnvironment.usesDemoData { throw Self.demoUnauthorized }
        try await validateTransmissionAdmission(endpoint, context: sent)
        var request = try makeURLRequest(endpoint, credentials: sent)
        // Le serveur prépare l'archive avant le premier octet : quelques minutes pour un gros compte.
        request.timeoutInterval = 300
        let delegate = DownloadTaskDelegate(progress: progress)
        let temporary: URL
        let response: URLResponse
        do {
            (temporary, response) = try await session.download(for: request, delegate: delegate)
        } catch let urlError as URLError where urlError.code == .cancelled {
            if delegate.waitedForConnectivity { throw APIError.transport(from: URLError(.notConnectedToInternet)) }
            throw APIError.cancelled
        } catch is CancellationError {
            throw APIError.cancelled
        } catch {
            throw APIError.transport(from: error)
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard !Task.isCancelled, credentials.isCurrent(sent) else { throw APIError.cancelled }
        guard let http = response as? HTTPURLResponse else { throw APIError.transport("non-http-response") }
        guard (200..<300).contains(http.statusCode) else {
            let head = (try? FileHandle(forReadingFrom: temporary)).flatMap { handle -> Data? in
                defer { try? handle.close() }
                return try? handle.read(upToCount: 64 * 1024)
            } ?? Data()
            endpoint.onErrorResponse?(http.statusCode, head)
            throw decodeHTTPError(data: head, response: http)
        }
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.moveItem(at: temporary, to: destination)
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: destination.path)
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
        return http
    }

    /// Tentative réseau brute et unique. Contrairement à `request`, cette voie
    /// ne rafraîchit pas la session, ne rejoue pas les 429/503 et ne transforme
    /// pas les statuts HTTP non-2xx en erreur. Elle est réservée aux requêtes
    /// signées dont le nonce ne doit jamais être réutilisé par un retry opaque.
    func performSingleAttempt(
        _ endpoint: APIEndpoint,
        fixedAuthToken: String? = nil,
        expectedSession: LocalAccountSession? = nil,
        expectedCredentialSessionID: UUID? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let result = try await singleAttemptResponse(endpoint, fixedAuthToken: fixedAuthToken,
            expectedSession: expectedSession, expectedCredentialSessionID: expectedCredentialSessionID)
        guard expectedSession?.isCurrent != false, credentials.isCurrent(result.context) else { throw APIError.cancelled }
        return (result.data, result.response)
    }

    private func singleAttemptResponse(
        _ endpoint: APIEndpoint,
        fixedAuthToken: String? = nil,
        expectedSession: LocalAccountSession? = nil,
        expectedCredentialSessionID: UUID? = nil
    ) async throws -> SingleAttemptResponse {
        guard expectedSession?.isCurrent != false else { throw APIError.cancelled }
        let context = credentials.snapshot()
        guard expectedCredentialSessionID == nil || context.sessionID == expectedCredentialSessionID else { throw APIError.cancelled }
        try await validateTransmissionAdmission(endpoint, context: context)
        guard expectedSession?.isCurrent != false else { throw APIError.cancelled }
        var request = try makeURLRequest(endpoint, credentials: context)
        if let fixedAuthToken, !fixedAuthToken.isEmpty {
            request.setValue("auth_token=\(fixedAuthToken)", forHTTPHeaderField: "Cookie")
            request.httpShouldHandleCookies = false
        }
        guard expectedSession?.isCurrent != false else { throw APIError.cancelled }
        let deadline = endpoint.responseDeadline ?? Self.defaultDeadline(for: request)
        let result = try await performSingleAttempt(request, context: context,
            captureCredentials: expectedSession == nil, startsNewSession: !endpoint.authenticated) { request in
            try await self.responseData(for: request, deadline: deadline, delegate: SingleAttemptTaskDelegate())
        }
        guard expectedSession?.isCurrent != false else { throw APIError.cancelled }
        guard credentials.isCurrent(result.context) else { throw APIError.cancelled }
        return result
    }

    /// Variante fichier de la tentative unique. Le corps doit être absent de
    /// l'endpoint : URLSession lit le fichier fourni sans le charger intégralement
    /// en mémoire, ce qui convient aux parties média E2EE déjà chiffrées.
    func uploadFileSingleAttempt(
        _ endpoint: APIEndpoint,
        fromFile fileURL: URL
    ) async throws -> (Data, HTTPURLResponse) {
        guard endpoint.body == nil else {
            throw APIError.transport("single-attempt-upload-body-must-be-file")
        }
        let context = credentials.snapshot()
        try await validateTransmissionAdmission(endpoint, context: context)
        let request = try makeURLRequest(endpoint, credentials: context)
        let result = try await performSingleAttempt(request, context: context,
            startsNewSession: !endpoint.authenticated) { request in
            try await self.session.upload(for: request, fromFile: fileURL, delegate: SingleAttemptTaskDelegate())
        }
        guard credentials.isCurrent(result.context) else { throw APIError.cancelled }
        return (result.data, result.response)
    }

    /// Contrat JSON à tentative unique, pour les jetons de challenge/reset qui
    /// ne peuvent pas être rejoués après un résultat serveur incertain.
    func requestJSONSingleAttempt<T: Decodable, Body: Encodable>(
        _ path: String, body: Body, authenticated: Bool = true, responseDeadline: Duration? = nil
    ) async throws -> T {
        let result: CredentialResponse<T> = try await requestJSONSingleAttemptWithCredentials(
            path, body: body, authenticated: authenticated, responseDeadline: responseDeadline)
        guard credentials.snapshot().sessionID == result.credentialSessionID else { throw APIError.cancelled }
        return result.value
    }

    func requestJSONSingleAttemptWithCredentials<T: Decodable, Body: Encodable>(
        _ path: String, body: Body, authenticated: Bool = true, responseDeadline: Duration? = nil
    ) async throws -> CredentialResponse<T> {
        let endpoint = APIEndpoint(path: path, method: .post,
            headers: ["Content-Type": "application/json"], body: try encoder.encode(body),
            authenticated: authenticated, skipsAutoRefresh: true, responseDeadline: responseDeadline)
        let result = try await singleAttemptResponse(endpoint)
        guard (200..<300).contains(result.response.statusCode) else {
            throw decodeHTTPError(data: result.data, response: result.response)
        }
        let value: T
        do { value = try decoder.decode(T.self, from: result.data) }
        catch { throw APIError.decoding("single-attempt-json-response") }
        guard !Task.isCancelled, credentials.isCurrent(result.context) else { throw APIError.cancelled }
        return CredentialResponse(value: value, credentialSessionID: result.context.sessionID)
    }

    func requestJSON<T: Decodable, Body: Encodable>(
        _ path: String,
        method: HTTPMethod = .post,
        body: Body,
        authenticated: Bool = true,
        idempotencyKey: String? = nil,
        responseDeadline: Duration? = nil
    ) async throws -> T {
        let data = try encoder.encode(body)
        return try await request(
            APIEndpoint(
                path: path,
                method: method,
                headers: ["Content-Type": "application/json"],
                body: data,
                authenticated: authenticated,
                idempotencyKey: idempotencyKey,
                responseDeadline: responseDeadline
            ),
            as: T.self
        )
    }

    func requestJSON<Body: Encodable>(
        _ path: String,
        method: HTTPMethod = .post,
        body: Body,
        authenticated: Bool = true,
        responseDeadline: Duration? = nil
    ) async throws {
        let data = try encoder.encode(body)
        try await request(
            APIEndpoint(
                path: path,
                method: method,
                headers: ["Content-Type": "application/json"],
                body: data,
                authenticated: authenticated,
                responseDeadline: responseDeadline
            )
        )
    }

    func uploadMultipart<T: Decodable>(
        path: String,
        fields: [String: String],
        fileField: String,
        fileName: String,
        mimeType: String,
        data: Data,
        as type: T.Type
    ) async throws -> T {
        let boundary = "SignalQuest-\(UUID().uuidString)"
        var body = Data()
        for (name, value) in fields {
            body.appendString("--\(boundary)\r\n")
            body.appendString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            body.appendString("\(value)\r\n")
        }
        body.appendString("--\(boundary)\r\n")
        body.appendString("Content-Disposition: form-data; name=\"\(fileField)\"; filename=\"\(fileName)\"\r\n")
        body.appendString("Content-Type: \(mimeType)\r\n\r\n")
        body.append(data)
        body.appendString("\r\n--\(boundary)--\r\n")

        return try await request(
            APIEndpoint(
                path: path,
                method: .post,
                headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"],
                body: body,
                authenticated: true
            ),
            as: T.self
        )
    }

    // MARK: URL building

    static func appVersionLabel(shortVersion: String?, build: String?) -> String? {
        guard let version = shortVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !version.isEmpty else { return nil }
        guard let build = build?.trimmingCharacters(in: .whitespacesAndNewlines),
              !build.isEmpty else { return version }
        return "\(version) (\(build))"
    }

    /// Contrat d'en-têtes client v1 (serveur, P4-1) : le build entier à part,
    /// dans `X-Client-App-Build`. `X-Client-App-Version` garde « 1.0 (161) » :
    /// le contrôle des écritures du serveur y lit encore le build, jusqu'à ce
    /// qu'il lise ce nouvel en-tête.
    static func appVersionHeaders(shortVersion: String?, build: String?) -> [String: String] {
        var headers: [String: String] = [:]
        if let label = appVersionLabel(shortVersion: shortVersion, build: build) {
            headers["X-Client-App-Version"] = label
        }
        if let build = build?.trimmingCharacters(in: .whitespacesAndNewlines),
           build.range(of: #"^[0-9]{1,9}$"#, options: .regularExpression) != nil, (Int(build) ?? 0) >= 1 {
            headers["X-Client-App-Build"] = build
        }
        return headers
    }

    static let osVersionLabel: String = {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        var label = "\(osVersion.majorVersion).\(osVersion.minorVersion)"
        if osVersion.patchVersion > 0 { label += ".\(osVersion.patchVersion)" }
        return label
    }()

    /// « SignalQuest-iOS/1.0 (160; iOS 27.0) ». Les gardes du serveur
    /// reconnaissent le préfixe « SignalQuest-iOS/ », pas la chaîne exacte
    /// (vérifié avec la session serveur le 30/09).
    static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "SignalQuest-iOS/\(version) (\(build); iOS \(osVersionLabel))"
    }()

    /// Base des numéros de secteur de la requête (contrat SECTOR-BASE-1).
    static let sectorBaseHeader = "X-SQ-Sector-Base"

    /// En-têtes d'identité client (X-Client-*) joints à chaque requête 1re partie,
    /// pour que le registre des sessions affiche « iPhone15,3 · iOS 18 » au lieu de
    /// « Navigateur ». Calculés une seule fois (valeurs constantes). On évite UIKit
    /// (`UIDevice` est `@MainActor`) au profit de `ProcessInfo`/`uname`, sûrs hors
    /// du main actor et compatibles concurrence stricte.
    private static let clientInfoHeaders: [String: String] = {
        var headers = [
            "X-Client-Platform": "ios",
            ClientProtocolContract.protocolVersionHeader: String(ClientProtocolContract.currentProtocolVersion),
            ClientProtocolContract.capabilitiesHeaderName: ClientProtocolContract.capabilitiesHeader,
        ]
        headers["X-Client-Os"] = "iOS \(osVersionLabel)"
        // SECTOR-BASE-1 §2 : les secteurs de toutes nos requêtes sont en base 1. Sans
        // l'en-tête, le serveur traite l'app comme une ancienne build et convertit SFR.
        if SQFeatures.sectorBaseOne {
            headers[sectorBaseHeader] = "1"
        }
        if let model = hardwareModelIdentifier(), !model.isEmpty {
            headers["X-Client-Model"] = model
        }
        headers.merge(appVersionHeaders(
            shortVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        )) { current, _ in current }
        return headers
    }()

    /// Identifiant matériel (ex. « iPhone15,3 »), via `uname` — sûr hors main actor.
    static func hardwareModelIdentifier() -> String? {
        var systemInfo = utsname()
        uname(&systemInfo)
        let identifier = Mirror(reflecting: systemInfo.machine).children.reduce(into: "") { result, element in
            if let value = element.value as? Int8, value != 0 {
                result.append(Character(UnicodeScalar(UInt8(value))))
            }
        }
        return identifier.isEmpty ? nil : identifier
    }

    func makeURLRequest(_ endpoint: APIEndpoint) throws -> URLRequest {
        try makeURLRequest(endpoint, credentials: credentials.snapshot())
    }

    private func makeURLRequest(_ endpoint: APIEndpoint, credentials snapshot: CredentialStore.Snapshot) throws -> URLRequest {
        let base = endpoint.baseURL ?? config.apiBaseURL
        guard var components = URLComponents(
            url: base.appendingPathComponent(endpoint.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))),
            resolvingAgainstBaseURL: false
        ) else {
            throw APIError.invalidURL(endpoint.path)
        }
        if let encoded = endpoint.percentEncodedQuery {
            components.percentEncodedQuery = encoded
        } else if !endpoint.query.isEmpty {
            components.queryItems = endpoint.query
        }
        guard let url = components.url else { throw APIError.invalidURL(endpoint.path) }
        var request = URLRequest(url: url)
        request.httpMethod = endpoint.method.rawValue
        request.httpBody = endpoint.body
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        for (key, value) in Self.clientInfoHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        endpoint.headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        // URLCache n’est pas isolé par compte : même une réponse « private »
        // peut être réutilisée après un changement de cookie ou une déconnexion.
        // La fraîcheur est gérée par les caches métier explicitement cloisonnés.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let idempotencyKey = endpoint.idempotencyKey {
            request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        }
        request.httpShouldHandleCookies = false
        if endpoint.authenticated, let token = snapshot.accessToken {
            // Le backend n'authentifie QUE par le cookie `auth_token`
            // (`extractAuthToken` dans packages/db/auth.ts) ; l'en-tête
            // Authorization n'est lu que par `requireAdmin` et le secret
            // interne. Envoyer le JWT utilisateur en Bearer n'apportait rien et
            // doublait sa surface d'exposition (journaux de proxy, APM, traces).
            request.setValue("auth_token=\(token)", forHTTPHeaderField: "Cookie")
        }
        return request
    }

    /// Code renvoyé (403) pour un compte suspendu, sur toute route authentifiée.
    static let accountSuspendedCode = "ACCOUNT_SUSPENDED"

    // MARK: Throttling (429/503)

    /// Nombre maximal de rejeux automatiques sur rate-limit.
    static let maxThrottleRetries = 1
    /// Plafond de délai qu'on accepte d'attendre automatiquement. Au-delà, on ne
    /// rejoue pas (on remonte l'erreur) pour ne pas bloquer un appel UI plusieurs
    /// dizaines de secondes : c'est au code appelant de décider.
    static let maxAutoRetryDelaySeconds: Double = 3.0

    /// Délai d'attente avant rejeu sur 429/503, ou `nil` si l'on ne doit pas
    /// rejouer automatiquement. Respecte `Retry-After` quand il est raisonnable,
    /// sinon applique un backoff exponentiel borné avec gigue (anti thundering-herd).
    static func throttleDelaySeconds(retryAfter: Int?, attempt: Int) -> Double? {
        if let retryAfter {
            let seconds = Double(max(0, retryAfter))
            return seconds <= maxAutoRetryDelaySeconds ? seconds : nil
        }
        let base = 0.25 * pow(2.0, Double(attempt))
        let jitter = Double.random(in: 0...0.25)
        return min(base + jitter, maxAutoRetryDelaySeconds)
    }

    // MARK: Internals

    private func performWithRefresh(
        _ endpoint: APIEndpoint,
        context: CredentialStore.Snapshot,
        attempt: Int = 0
    ) async throws -> Response {
        let sent = try credentials.snapshot(forSession: context)
        // Mode démo : l'utilisateur fictif n'a pas de jeton, le serveur refuserait
        // l'appel à coup sûr. Le refus est rendu ici, sans réseau, pour ne pas
        // envoyer de requêtes vouées à l'échec ni boucler sur le refresh.
        if endpoint.authenticated, sent.accessToken == nil, AppEnvironment.usesDemoData {
            throw Self.demoUnauthorized
        }
        do {
            return try await perform(endpoint, context: sent)
        } catch APIError.http(let status, _, _, _, _) where status == 401 && endpoint.authenticated && !endpoint.skipsAutoRefresh {
            // Try a refresh once, then retry the original request. The endpoint's
            // idempotency key is unchanged, so a replayed POST won't duplicate.
            do {
                try await ensureRefreshed(after: sent)
            } catch {
                // Seul un refus d'authentification du refresh prouve l'expiration.
                // Réseau coupé, 429, 5xx et annulation gardent leur nature : les
                // appelants ne doivent pas transformer une panne en déconnexion.
                guard credentials.isCurrent(sent) else { throw APIError.cancelled }
                if case APIError.http(let refreshStatus, let refreshCode, _, _, _) = error,
                   refreshStatus == 401 || refreshStatus == 403 {
                    guard credentials.isCurrent(sent, matchingRevision: true) else { throw APIError.cancelled }
                    notifySessionExpired(for: sent, suspension: refreshCode == Self.accountSuspendedCode ? error : nil)
                }
                throw error
            }
            let retryContext = try credentials.snapshot(forSession: sent)
            do {
                return try await perform(endpoint, context: retryContext)
            } catch APIError.http(let retryStatus, let retryCode, let retryMessage, let retryRequestId, let retryRetryAfter) where retryStatus == 401 {
                // Refresh « réussi » mais le token reste rejeté → session morte.
                guard credentials.isCurrent(retryContext, matchingRevision: true) else { throw APIError.cancelled }
                notifySessionExpired(for: retryContext)
                throw APIError.http(status: retryStatus, code: retryCode, message: retryMessage, requestId: retryRequestId, retryAfter: retryRetryAfter)
            }
        } catch APIError.http(let status, let code, let message, let requestId, let retryAfter)
            where status == 403 && code == Self.accountSuspendedCode && endpoint.authenticated {
            // Un compte suspendu est refusé partout : on ramène à la connexion
            // au lieu d'afficher un refus sur chaque écran.
            if credentials.isCurrent(sent, matchingRevision: true) {
                notifySessionExpired(for: sent, suspension: APIError.http(status: status, code: code, message: message,
                                                                          requestId: requestId, retryAfter: retryAfter))
            }
            throw APIError.http(status: status, code: code, message: message, requestId: requestId, retryAfter: retryAfter)
        } catch APIError.http(let status, let code, let message, let requestId, let retryAfter)
            where status == 403 && code == "EMAIL_NOT_VERIFIED" {
            NotificationCenter.default.post(name: .sqEmailVerificationRequired, object: sent.sessionID)
            throw APIError.http(status: status, code: code, message: message, requestId: requestId, retryAfter: retryAfter)
        } catch APIError.http(let status, let code, let message, let requestId, let retryAfter)
            where (status == 429 || status == 503) && attempt < Self.maxThrottleRetries {
            // Rate-limited / unavailable: back off (honoring a reasonable Retry-After)
            // instead of hammering. Long Retry-After → surface the error to the caller.
            guard let delaySeconds = Self.throttleDelaySeconds(retryAfter: retryAfter, attempt: attempt) else {
                throw APIError.http(status: status, code: code, message: message, requestId: requestId, retryAfter: retryAfter)
            }
            try await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            return try await performWithRefresh(endpoint, context: context, attempt: attempt + 1)
        }
    }

    /// Force un rafraîchissement du token d'accès (coalescé avec tout refresh en
    /// cours via `refreshState`). Le flux SSE ne passe pas par
    /// `performWithRefresh` : après un 401 il appelle ceci pour réactualiser le
    /// token avant de rouvrir le flux (SSE-API-07). Silencieux : un échec de
    /// refresh laisse simplement la reconnexion suivante échouer puis reboucler.
    func refreshSession() async {
        let snapshot = credentials.snapshot()
        do {
            try await ensureRefreshed(after: snapshot)
        } catch let error as APIError {
            guard case .http(let status, let code, _, _, _) = error, status == 401 || status == 403 else { return }
            // Un flux temps réel ne doit pas relancer un refresh toutes les 30 s sur
            // une session morte : le refus du refresh annonce l'expiration (CORE-14).
            guard credentials.isCurrent(snapshot, matchingRevision: true) else { return }
            notifySessionExpired(for: snapshot, suspension: code == Self.accountSuspendedCode ? error : nil)
        } catch {}
    }

    /// Diffuse « session expirée » (ROB-02). `NotificationCenter` est thread-safe ;
    /// l'observateur (AuthSessionViewModel) rebascule sur le main actor. Idempotent :
    /// plusieurs posts rapprochés se résolvent en un seul passage `.loggedOut`.
    private func notifySessionExpired(for snapshot: CredentialStore.Snapshot, suspension: Error? = nil) {
        guard snapshot.accessToken != nil else { return }
        let expiration = AuthSessionExpiration(credentials: credentials, snapshot: snapshot,
            localSession: LocalAccountScope.sessionSnapshot(), suspensionMessage: suspension?.userFacingMessage)
        guard expiration.isCurrent else { return }
        NotificationCenter.default.post(name: .sqAuthSessionExpired, object: expiration)
    }

    /// Refus local d'un appel authentifié sans jeton (mode démo, refresh impossible).
    static let demoUnauthorized = APIError.http(status: 401, code: nil, message: "",
                                                requestId: nil, retryAfter: nil)

    private func ensureRefreshed(after rejected: CredentialStore.Snapshot) async throws {
        // Le refresh ne fait que prolonger une session : sans jeton, le serveur le
        // refuse toujours. Inutile de l'appeler.
        guard rejected.accessToken != nil else { throw Self.demoUnauthorized }
        let current = try credentials.snapshot(forSession: rejected)
        // Une autre requête a déjà renouvelé le token rejeté : utiliser ce token
        // pour le rejeu sans lancer un deuxième refresh.
        guard current.revision == rejected.revision else { return }
        let task: Task<Void, Error> = refreshState.withLock { existing in
            if let existing, existing.sessionID == rejected.sessionID { return existing.task }
            let newTask = Task<Void, Error> { [weak self] in
                guard let self else { throw APIError.cancelled }
                let latest = try self.credentials.snapshot(forSession: rejected)
                guard latest.revision == rejected.revision else { return }
                let endpoint = APIEndpoint(
                    path: "/api/auth/refresh",
                    method: .post,
                    authenticated: true,
                    skipsAutoRefresh: true
                )
                _ = try await self.perform(endpoint, context: latest)
            }
            existing = RefreshAttempt(sessionID: rejected.sessionID, task: newTask)
            return newTask
        }
        defer {
            refreshState.withLock { state in
                // Ne purger QUE si le slot contient encore NOTRE tâche.
                //
                // Le `defer` s'exécute pour chaque appelant, y compris ceux qui
                // ont simplement rejoint un refresh déjà en vol. Scénario de
                // casse : A et B rejoignent T1 ; T1 se termine ; A purge ; C
                // arrive et installe T2 ; B exécute alors SON defer et purge T2
                // alors qu'elle est encore en vol ; D lance T3 → deux refresh
                // concurrents. Sur un backend qui fait tourner la session, cela
                // se solde par une déconnexion.
                if state?.task == task { state = nil }
            }
        }
        try await task.value
        guard credentials.isCurrent(rejected) else { throw APIError.cancelled }
    }

    /// La politique peut attendre un autre acteur : contrôler de nouveau la
    /// session et l'annulation avant de construire la requête. Un refus local
    /// n'est jamais un HTTP 503 susceptible de déclencher un retry automatique.
    private func validateTransmissionAdmission(_ endpoint: APIEndpoint,
                                               context: CredentialStore.Snapshot) async throws {
        // Lots cadencés (N1-6) : chaque émission d'une écriture, rejeux compris, prend
        // sa place avant les contrôles qui suivent, pour qu'ils portent sur l'instant d'envoi.
        if endpoint.method != .get, let pacer = APIWritePacer.current {
            do { try await pacer.acquire() } catch { throw APIError.cancelled }
        }
        guard !Task.isCancelled else { throw APIError.cancelled }
        guard credentials.isCurrent(context) else { throw APIError.cancelled }
        if let admission = endpoint.validateBeforeSend {
            do { try await admission() } catch { throw APIError.cancelled }
            guard !Task.isCancelled else { throw APIError.cancelled }
            guard credentials.isCurrent(context) else { throw APIError.cancelled }
        }
    }

    private func perform(_ endpoint: APIEndpoint, context: CredentialStore.Snapshot) async throws -> Response {
        try await validateTransmissionAdmission(endpoint, context: context)
        let request = try makeURLRequest(endpoint, credentials: context)
        if config.debugLogsEnabled {
            logger.debug("\(request.httpMethod ?? "GET", privacy: .public) \(request.url?.absoluteString ?? "-", privacy: .public)")
        }
        let data: Data
        let response: URLResponse
        // Une requête sans délai propre est plafonnée : la session attend le
        // retour du réseau (coupure brève tolérée), mais pas indéfiniment.
        let deadline = endpoint.responseDeadline ?? Self.defaultDeadline(for: request)
        do {
            (data, response) = try await responseData(for: request, deadline: deadline,
                                                      delegate: ConnectivityTaskDelegate())
            try Task.checkCancellation()
            guard credentials.isCurrent(context) else { throw APIError.cancelled }
        } catch is CancellationError {
            throw APIError.cancelled
        } catch let error as APIError {
            throw error
        } catch let urlError as URLError where urlError.code == .cancelled {
            // URLSession lève `URLError(.cancelled)` (et NON `CancellationError`)
            // quand une requête est annulée (pan de carte, changement d'onglet,
            // rechargement). On la normalise en `.cancelled` pour qu'elle soit
            // filtrée par `isCancellation` et JAMAIS affichée comme un échec.
            throw APIError.cancelled
        } catch {
            throw APIError.transport(from: error)
        }
        guard let http = response as? HTTPURLResponse else {
            return Response(data: data, context: context)
        }
        guard (200..<300).contains(http.statusCode) else {
            endpoint.onErrorResponse?(http.statusCode, data)
            throw decodeHTTPError(data: data, response: http)
        }
        // L'échec de persistance du token reste une erreur de stockage, pas un
        // faux succès auth ni une panne réseau (contrat de connexion existant).
        let captured = try credentials.captureFromResponse(response, for: context, startsNewSession: !endpoint.authenticated)
        return Response(data: data, context: captured, etag: http.value(forHTTPHeaderField: "ETag"))
    }

    /// Plafond d'une lecture (GET) sans délai propre. Hors couverture, la session
    /// attendait le retour du réseau jusqu'à 7 jours : spinners sans fin en zone
    /// blanche (MES-04). Large pour ne pas couper une lecture lente mais réelle.
    static let readConnectivityBudget: Duration = .seconds(60)
    /// Plafond d'une écriture (POST, PATCH, PUT, DELETE) sans délai propre : même
    /// raison que pour les lectures, le bouton ne reste pas figé hors couverture.
    static let writeConnectivityBudget: Duration = .seconds(45)
    /// Corps volumineux (photo, média) : l'envoi peut être lent mais réel.
    static let largeWriteConnectivityBudget: Duration = .seconds(180)
    static let largeWriteBodyBytes = 256 * 1024
    /// Attente tolérée, appareil en ligne, avant de conclure à un serveur
    /// injoignable : couvre un changement de cellule ou de Wi-Fi.
    static let serverUnreachableGrace: Duration = .seconds(15)

    /// Chemin réseau de l'appareil, suivi en continu pour trancher entre
    /// « hors ligne » et « serveur injoignable » sans attendre un premier relevé.
    private static let pathMonitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.start(queue: DispatchQueue(label: "fr.signalquest.ios.apiclient.path", qos: .utility))
        return monitor
    }()

    static var deviceHasNetwork: Bool { pathMonitor.currentPath.status == .satisfied }

    static func defaultDeadline(for request: URLRequest) -> Duration {
        if (request.httpMethod ?? "GET") == "GET" { return readConnectivityBudget }
        return (request.httpBody?.count ?? 0) > largeWriteBodyBytes
            ? largeWriteConnectivityBudget : writeConnectivityBudget
    }

    private func responseData(for request: URLRequest, deadline: Duration?,
                              delegate: ConnectivityTaskDelegate? = nil) async throws -> (Data, URLResponse) {
        guard let deadline else { return try await session.data(for: request, delegate: delegate) }
        let session = self.session
        return try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
            group.addTask { try await session.data(for: request, delegate: delegate) }
            group.addTask {
                // `waitsForConnectivity` attend aussi quand le SERVEUR refuse la
                // connexion. Appareil en ligne et requête toujours en attente :
                // c'est le serveur qui manque, inutile d'attendre la minute
                // entière pour accuser le réseau du membre (lot F, F-32).
                let clock = ContinuousClock()
                let end = clock.now.advanced(by: deadline)
                var waitingWhileOnline: Duration = .zero
                while clock.now < end {
                    try await Task.sleep(for: min(.seconds(1), clock.now.duration(to: end)))
                    if delegate?.isWaitingForConnectivity == true, Self.deviceHasNetwork {
                        waitingWhileOnline += .seconds(1)
                        if waitingWhileOnline >= Self.serverUnreachableGrace { throw URLError(.cannotConnectToHost) }
                    } else {
                        waitingWhileOnline = .zero
                    }
                }
                guard delegate?.isWaitingForConnectivity == true else { throw URLError(.timedOut) }
                throw URLError(Self.deviceHasNetwork ? .cannotConnectToHost : .notConnectedToInternet)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    private func performSingleAttempt(
        _ request: URLRequest,
        context: CredentialStore.Snapshot,
        captureCredentials: Bool = true,
        startsNewSession: Bool = false,
        operation: (URLRequest) async throws -> (Data, URLResponse)
    ) async throws -> SingleAttemptResponse {
        if config.debugLogsEnabled {
            logger.debug("single-attempt \(request.httpMethod ?? "GET", privacy: .public) \(request.url?.absoluteString ?? "-", privacy: .public)")
        }
        do {
            try Task.checkCancellation()
            guard credentials.isCurrent(context) else { throw APIError.cancelled }
            let (data, response) = try await operation(request)
            try Task.checkCancellation()
            guard credentials.isCurrent(context) else { throw APIError.cancelled }
            guard let http = response as? HTTPURLResponse else {
                throw APIError.transport("non-http-response")
            }
            let captured = captureCredentials && (200..<300).contains(http.statusCode)
                ? try credentials.captureFromResponse(response, for: context, startsNewSession: startsNewSession)
                : context
            return SingleAttemptResponse(data: data, response: http, context: captured)
        } catch is CancellationError {
            throw APIError.cancelled
        } catch let error as APIError {
            throw error
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw APIError.cancelled
        } catch {
            throw APIError.transport(from: error)
        }
    }

    /// `Retry-After` : un nombre de secondes, ou une date HTTP (RFC 9110) dont on
    /// calcule l'attente restante (CORE-19).
    static func retryAfterSeconds(_ header: String?, now: Date = Date()) -> Int? {
        guard let value = header?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = Int(value) { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: value) else { return nil }
        return max(0, Int(date.timeIntervalSince(now).rounded(.up)))
    }

    private func decodeHTTPError(data: Data, response: HTTPURLResponse) -> APIError {
        let retryAfter = Self.retryAfterSeconds(response.value(forHTTPHeaderField: "Retry-After"))
        let headerRequestId = response.value(forHTTPHeaderField: "X-Request-Id")
        if let decoded = try? decoder.decode(BackendErrorResponse.self, from: data) {
            return .http(
                status: response.statusCode,
                code: decoded.appCode,
                message: decoded.error ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode),
                requestId: decoded.requestId ?? headerRequestId,
                retryAfter: retryAfter
            )
        }
        // SEC-ERR-03 : la réponse n'est pas un BackendErrorResponse structuré
        // (ex. page HTML d'un proxy, 502 brut). On NE propage PAS le corps brut —
        // `message` vide → APIError.userFacingMessage repliera sur un libellé FR par
        // statut (statusFallback) au lieu d'exposer du contenu serveur arbitraire.
        return .http(status: response.statusCode, code: nil, message: "", requestId: headerRequestId, retryAfter: retryAfter)
    }
}

private extension Data {
    mutating func appendString(_ value: String) {
        append(Data(value.utf8))
    }
}

/// Cadence des écritures d'un lot (N1-6, décision d'Alexandre du 13/11) : dès le 20/11, le
/// serveur refuse en 429 un compte qui écrit plus de 300 fois par minute. L'import des
/// messages v1 et la sauvegarde des époques vers HK partagent un plafond client de
/// 240 écritures par minute, tout compris (messages, blobs, dépôts, rejeux) : une émission
/// toutes les 250 ms au plus. Le lot active la cadence pour ses tâches par `$current`.
actor APIWritePacer {
    static let shared = APIWritePacer()
    static let writesPerMinute = 240
    @TaskLocal static var current: APIWritePacer?

    private let interval: Duration
    private let clock = ContinuousClock()
    private var next: ContinuousClock.Instant?

    init(writesPerMinute: Int = APIWritePacer.writesPerMinute) {
        interval = .seconds(60) / max(1, writesPerMinute)
    }

    /// Réserve la prochaine place libre, puis l'attend. La réservation précède toute
    /// suspension : deux appels concurrents ne prennent jamais la même place.
    func acquire() async throws {
        let now = clock.now
        let slot = max(now, next ?? now)
        next = slot.advanced(by: interval)
        if slot > now { try await Task.sleep(until: slot, clock: clock) }
    }
}
