import Foundation

/// L32 « Mes liens publics » : les liens que le membre a créés et que tout le monde peut ouvrir,
/// sans compte. La liste vient de `GET /api/me/shares` (Backend #2032), la page suit celle du web
/// (#2033) : sessions partagées par lien, anciens liens de session, speedtests du navigateur et
/// boxes Sentinelle publiques. Le partage de position dans une conversation et les notes partagées
/// à des membres n'en font pas partie : ils ne s'ouvrent pas sans compte.
enum PublicLinkKind: String, CaseIterable, Sendable {
    /// Session de couverture ouverte à qui a le lien (`linkShared`).
    case coverageSession = "coverage-session"
    /// Ancien lien de session (SharedDriveTestSession), avec son code et son compteur.
    case session
    /// Speedtest fait dans le navigateur, partagé par son lien.
    case webSpeedtest = "web-speedtest"
    /// Box Sentinelle publique.
    case sentinelle
}

struct PublicLink: Identifiable, Equatable, Sendable {
    let kind: PublicLinkKind
    /// Identifiant côté serveur : cuid, ou code de partage pour `session`.
    let serverId: String
    let title: String?
    let ownerLabel: String?
    let ownerEmoji: String?
    let createdAt: Date
    let expiresAt: Date?
    let expired: Bool
    /// Ouvertures comptées par le serveur, celles du créateur comprises ; `nil` quand il ne compte pas.
    let viewCount: Int?
    let url: URL
    /// Session aussi sur la carte publique : couper son lien ne la rend pas privée.
    var showOnMap: Bool

    var id: String { "\(kind.rawValue):\(serverId)" }

    /// Une session sur la carte publique reste ouverte à tous par son adresse, avec ou sans lien :
    /// la règle d'accès du serveur est « propriétaire, `showOnMap` ou `linkShared` ».
    var staysOpenAfterCut: Bool { kind == .coverageSession && showOnMap }
}

struct PublicLinksPage: Decodable, Equatable, Sendable {
    var links: [PublicLink]
    /// Le serveur s'arrête à 300 liens : le reste n'est pas listé.
    let truncated: Bool

    /// Plafond du serveur (`ME_SHARES_MAX`).
    static let serverLimit = 300

    init(links: [PublicLink], truncated: Bool) {
        self.links = links
        self.truncated = truncated
    }

    /// Lue sans confiance, comme sur le web : une entrée mal formée est écartée, jamais la liste.
    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? container?.decodeIfPresent([RawShare].self, forKey: .shares)) ?? []
        links = raw.compactMap(\.link)
        truncated = ((try? container?.decodeIfPresent(Bool.self, forKey: .truncated)) ?? nil) == true
    }

    private enum CodingKeys: String, CodingKey { case shares, truncated }
}

/// Un id de la base (cuid, code de partage) : rien qui puisse sortir de son segment d'adresse.
enum PublicLinkID {
    static func isValid(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil
    }
}

/// Une entrée telle que reçue : chaque champ est lu à part, un champ illisible vaut absent.
private struct RawShare: Decodable {
    let kind: String?
    let id: String?
    let title: String?
    let ownerLabel: String?
    let ownerEmoji: String?
    let createdAt: String?
    let expiresAt: String?
    let expired: Bool?
    let viewCount: Double?
    let url: String?
    let showOnMap: Bool?

    private enum CodingKeys: String, CodingKey {
        case kind, id, title, ownerLabel, ownerEmoji, createdAt, expiresAt, expired, viewCount, url, showOnMap
    }

    init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? { (try? c?.decodeIfPresent(String.self, forKey: key)) ?? nil }
        func flag(_ key: CodingKeys) -> Bool? { (try? c?.decodeIfPresent(Bool.self, forKey: key)) ?? nil }
        kind = text(.kind)
        id = text(.id)
        title = text(.title)
        ownerLabel = text(.ownerLabel)
        ownerEmoji = text(.ownerEmoji)
        createdAt = text(.createdAt)
        expiresAt = text(.expiresAt)
        expired = flag(.expired)
        viewCount = (try? c?.decodeIfPresent(Double.self, forKey: .viewCount)) ?? nil
        url = text(.url)
        showOnMap = flag(.showOnMap)
    }

    var link: PublicLink? {
        guard let kind = kind.flatMap(PublicLinkKind.init(rawValue:)),
              let id, PublicLinkID.isValid(id),
              let url = Self.safeURL(url),
              let createdAt = createdAt.flatMap(Self.date) else { return nil }
        return PublicLink(
            kind: kind,
            serverId: id,
            title: Self.optionalText(title),
            ownerLabel: Self.optionalText(ownerLabel),
            ownerEmoji: Self.optionalText(ownerEmoji),
            createdAt: createdAt,
            expiresAt: expiresAt.flatMap(Self.date),
            expired: expired == true,
            viewCount: viewCount.flatMap { $0.isFinite && $0 >= 0 ? Int($0.rounded(.down)) : nil },
            url: url,
            showOnMap: showOnMap == true
        )
    }

    private static func optionalText(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Une adresse affichable et copiable : http(s) avec un hôte, jamais `javascript:` ni un chemin relatif.
    private static func safeURL(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    private static func date(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

protocol PublicLinksServicing: Sendable {
    func links() async throws -> PublicLinksPage
    /// Coupe un lien : le même appel qu'à l'endroit du partage.
    func cut(_ link: PublicLink) async throws
    /// Coupe le lien d'une session et la retire de la carte publique, en une seule écriture.
    func cutAndRemoveFromMap(_ link: PublicLink) async throws
    /// Retire une session de la carte publique ; son lien reste ouvert.
    func removeFromPublicMap(_ link: PublicLink) async throws
}

struct PublicLinksService: PublicLinksServicing {
    let api: APIClient

    func links() async throws -> PublicLinksPage {
        if AppEnvironment.usesDemoData { return .demo() }
        return try await api.request(APIEndpoint(path: "/api/me/shares"), as: PublicLinksPage.self)
    }

    /// La route est choisie d'après `kind`, jamais d'après un chemin reçu du serveur :
    /// - session partagée par lien : `PATCH /api/coverage/sessions` `{sessionId, linkShared: false}` ;
    /// - ancien lien de session : `DELETE /api/sessions/share/<code>` ;
    /// - speedtest du navigateur : `DELETE /api/me/web-speedtests/<id>/share` ;
    /// - box Sentinelle : `PATCH /api/sentinelle/targets/<id>` `{isPublic: false}`.
    func cut(_ link: PublicLink) async throws {
        try Self.checkID(link)
        if AppEnvironment.usesDemoData { return }
        let id = link.serverId
        try await Self.expectingGone {
            switch link.kind {
            case .coverageSession:
                try await api.requestJSON("/api/coverage/sessions", method: .patch,
                                          body: CoverageSessionVisibilityPatch(sessionId: id, linkShared: false))
            case .session:
                try await api.request(APIEndpoint(path: "/api/sessions/share/\(id)", method: .delete))
            case .webSpeedtest:
                try await api.request(APIEndpoint(path: "/api/me/web-speedtests/\(id)/share", method: .delete))
            case .sentinelle:
                try await api.requestJSON("/api/sentinelle/targets/\(id)", method: .patch,
                                          body: SentinellePublicOff())
            }
        }
    }

    func cutAndRemoveFromMap(_ link: PublicLink) async throws {
        guard link.kind == .coverageSession else { return try await cut(link) }
        try Self.checkID(link)
        if AppEnvironment.usesDemoData { return }
        try await Self.expectingGone {
            try await api.requestJSON("/api/coverage/sessions", method: .patch,
                                      body: CoverageSessionVisibilityPatch(sessionId: link.serverId, showOnMap: false, linkShared: false))
        }
    }

    func removeFromPublicMap(_ link: PublicLink) async throws {
        guard link.kind == .coverageSession else { return }
        try Self.checkID(link)
        if AppEnvironment.usesDemoData { return }
        try await api.requestJSON("/api/coverage/sessions", method: .patch,
                                  body: CoverageSessionVisibilityPatch(sessionId: link.serverId, showOnMap: false))
    }

    private static func checkID(_ link: PublicLink) throws {
        guard PublicLinkID.isValid(link.serverId) else {
            throw APIError.http(status: 400, code: nil, message: "", requestId: nil, retryAfter: nil)
        }
    }

    /// 404 : le lien n'existe déjà plus, c'est le résultat voulu.
    private static func expectingGone(_ call: () async throws -> Void) async throws {
        do {
            try await call()
        } catch let APIError.http(status, _, _, _, _) where status == 404 {
            return
        }
    }
}

/// Seuls les champs donnés partent : le serveur ne touche qu'aux clés présentes.
struct CoverageSessionVisibilityPatch: Encodable, Equatable {
    let sessionId: String
    var showOnMap: Bool?
    var linkShared: Bool?
}

private struct SentinellePublicOff: Encodable {
    let isPublic = false
}

extension PublicLinksPage {
    /// Mode démo : des valeurs neutres, rien qui désigne un vrai membre ni un vrai lieu.
    static func demo(now: Date = Date()) -> PublicLinksPage {
        let day: TimeInterval = 86_400
        func link(_ kind: PublicLinkKind, _ id: String, _ title: String?, path: String, createdDaysAgo: Double,
                  expiresInDays: Double? = nil, viewCount: Int? = nil, showOnMap: Bool = false) -> PublicLink {
            PublicLink(kind: kind, serverId: id, title: title, ownerLabel: nil, ownerEmoji: nil,
                       createdAt: now.addingTimeInterval(-createdDaysAgo * day),
                       expiresAt: expiresInDays.map { now.addingTimeInterval($0 * day) },
                       expired: (expiresInDays ?? 1) < 0, viewCount: viewCount,
                       url: URL(string: "https://signalquest.fr\(path)")!, showOnMap: showOnMap)
        }
        return PublicLinksPage(links: [
            link(.coverageSession, "demo-session-1", "Trajet du matin", path: "/sessions/demo-session-1",
                 createdDaysAgo: 2, showOnMap: true),
            link(.webSpeedtest, "demo-speedtest-1", nil, path: "/speedtest/r/demo1", createdDaysAgo: 6),
            link(.sentinelle, "demo-box-1", "Maison", path: "/sentinelle/p/demo1", createdDaysAgo: 20, expiresInDays: 10),
            link(.session, "demo-code-1", "Essai en voiture", path: "/sessions/shared/demo-code-1",
                 createdDaysAgo: 40, expiresInDays: -3, viewCount: 4),
        ], truncated: false)
    }
}
