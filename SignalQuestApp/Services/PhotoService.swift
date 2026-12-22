import Foundation

protocol PhotoServicing: Sendable {
    func listPhotos(filter: String, sortBy: String, page: Int, limit: Int) async throws -> PhotoListResponse
    func photo(id: String) async throws -> Photo
    func comments(photoId: String) async throws -> [PhotoComment]
    func addComment(photoId: String, content: String) async throws -> PhotoComment?
    /// Comme `addComment`, avec la clé anti-doublon du brouillon (réutilisée à chaque nouvel essai).
    func addComment(photoId: String, content: String, idempotencyKey: String?) async throws -> PhotoComment?
    /// Retire un commentaire : l'auteur ou un administrateur (le serveur vérifie).
    func deleteComment(photoId: String, commentId: String) async throws
    func toggleLike(photoId: String, reaction: String) async throws -> PhotoLikeResponse
    func updatePhotoOperator(photoId: String, operatorName: String) async throws
    func uploadPhoto(data: Data, siteId: String, market: String?, description: String?, anfrCode: String?, operatorName: String?, exifMetadata: String?) async throws -> Photo
}

extension PhotoServicing {
    /// Les doubles de test et de démonstration ignorent la clé.
    func addComment(photoId: String, content: String, idempotencyKey: String?) async throws -> PhotoComment? {
        try await addComment(photoId: photoId, content: content)
    }
}

final class PhotoService: PhotoServicing {
    private let api: APIClient

    init(api: APIClient) {
        self.api = api
    }

    // Ces trois lectures étaient marquées `authenticated: false` alors que le
    // backend dérive `likedByCurrentUser` / `userReaction` du cookie de session.
    // Elles ne fonctionnaient que par accident : `URLSession.shared` réémettait
    // le cookie ambiant depuis `HTTPCookieStorage.shared`. Le rendre explicite
    // est le préalable indispensable à la session dédiée d'`APIClient` — sans
    // cette correction, neutraliser le cookie jar aurait cassé l'état « j'aime ».
    // `authenticated: true` dégrade proprement en mode invité : sans token,
    // aucun en-tête n'est posé.
    func listPhotos(filter: String = "approved", sortBy: String = "recent", page: Int = 1, limit: Int = 30) async throws -> PhotoListResponse {
        try await api.request(
            APIEndpoint(
                path: "/api/photos",
                query: [
                    URLQueryItem(name: "filter", value: filter),
                    URLQueryItem(name: "sortBy", value: sortBy),
                    URLQueryItem(name: "page", value: "\(page)"),
                    URLQueryItem(name: "limit", value: "\(limit)")
                ],
                authenticated: true
            ),
            as: PhotoListResponse.self
        )
    }

    func photo(id: String) async throws -> Photo {
        try await api.request(APIEndpoint(path: "/api/photos/\(id)", authenticated: true), as: Photo.self)
    }

    func comments(photoId: String) async throws -> [PhotoComment] {
        let response: PhotoCommentsResponse = try await api.request(APIEndpoint(path: "/api/photos/\(photoId)/comments", authenticated: true), as: PhotoCommentsResponse.self)
        return response.comments
    }

    func addComment(photoId: String, content: String) async throws -> PhotoComment? {
        try await addComment(photoId: photoId, content: content, idempotencyKey: nil)
    }

    func addComment(photoId: String, content: String, idempotencyKey: String?) async throws -> PhotoComment? {
        struct Response: Codable { let success: Bool?; let comment: PhotoComment? }
        let response: Response = try await api.requestJSON(
            "/api/photos/\(photoId)/comments", body: ["content": content], idempotencyKey: idempotencyKey
        )
        return response.comment
    }

    func deleteComment(photoId: String, commentId: String) async throws {
        try await api.request(
            APIEndpoint(path: "/api/photos/\(photoId)/comments/\(commentId)", method: .delete)
        )
    }

    func toggleLike(photoId: String, reaction: String = "❤️") async throws -> PhotoLikeResponse {
        try await api.requestJSON("/api/photos/\(photoId)/like", body: ["reaction": reaction])
    }

    /// Réattribue une photo à l'un des opérateurs connus du même support.
    /// Le serveur vérifie l'appartenance au site et recalcule son scope marché.
    func updatePhotoOperator(photoId: String, operatorName: String) async throws {
        struct Response: Decodable { let success: Bool? }
        let _: Response = try await api.requestJSON(
            "/api/photos/\(photoId)",
            method: .patch,
            body: ["operator": operatorName]
        )
    }

    func uploadPhoto(data: Data, siteId: String, market: String?, description: String?, anfrCode: String?, operatorName: String?, exifMetadata: String?) async throws -> Photo {
        var fields = ["siteId": siteId]
        // Marché DU SUPPORT photographié, tel que la fiche l'a donné (#831) — jamais celui de la
        // SIM. Sans lui, une clé multi-marchés comme ORANGE laissait la photo sans marché.
        if let market, !market.isEmpty { fields["market"] = market }
        if let description, !description.isEmpty { fields["description"] = description }
        if let anfrCode, !anfrCode.isEmpty { fields["anfrCode"] = anfrCode }
        if let operatorName, !operatorName.isEmpty { fields["operator"] = operatorName }
        // Métadonnées EXIF extraites côté client (GPS, date, appareil) — fusionnées par
        // le backend (mergeClientPhotoExifMetadata), parité Android.
        if let exifMetadata, !exifMetadata.isEmpty { fields["exifMetadata"] = exifMetadata }
        let response = try await api.uploadMultipart(
            path: "/api/photos",
            fields: fields,
            fileField: "file",
            fileName: "signalquest-ios-\(UUID().uuidString).jpg",
            mimeType: "image/jpeg",
            data: data,
            as: PhotoUploadResponse.self
        )
        // Photo acceptée, marché écarté (#831) : rien pour le membre, mais une erreur du
        // registre des marchés passerait inaperçue sans cette trace.
        if response.warnings.contains("MARKET_IGNORED") {
            SQDiagnostics.recordReport("market_ignored", area: .photoUpload, info: [
                "market": fields["market"] ?? "", "operator": operatorName ?? ""
            ])
        }
        return response.photo
    }
}

/// Réponse de `POST /api/photos` : la photo à la racine, plus d'éventuels avertissements.
struct PhotoUploadResponse: Decodable {
    let photo: Photo
    let warnings: [String]

    private enum CodingKeys: String, CodingKey { case warnings }

    init(from decoder: Decoder) throws {
        photo = try Photo(from: decoder)
        warnings = (try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent([String].self, forKey: .warnings)) ?? []
    }
}
