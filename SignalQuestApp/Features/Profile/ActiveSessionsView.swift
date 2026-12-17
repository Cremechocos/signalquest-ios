import SwiftUI

// Sessions actives (Réglages > Compte), comme le Web (`settings.sessions`) : les appareils connectés
// au compte, « Cet appareil » en tête, et la déconnexion des autres. Routes : GET /api/auth/sessions,
// DELETE /api/auth/sessions/{id}, POST /api/auth/sessions/revoke-others.

/// Une session du compte, telle que le serveur la résume (`summarizeForClient`). L'adresse IP servie
/// n'est pas lue : le lieu approximatif suffit à reconnaître un appareil.
struct ActiveSession: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let current: Bool
    let platform: String?
    let deviceLabel: String?
    let location: String?
    let lastSeenAt: Date?

    enum CodingKeys: String, CodingKey { case id, current, platform, deviceLabel, location, lastSeenAt }

    init(id: String, current: Bool, platform: String? = nil, deviceLabel: String? = nil,
         location: String? = nil, lastSeenAt: Date? = nil) {
        self.id = id
        self.current = current
        self.platform = platform
        self.deviceLabel = deviceLabel
        self.location = location
        self.lastSeenAt = lastSeenAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.decodeFlexibleString(forKey: .id), !id.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "session sans id")
        }
        self.id = id
        current = ((try? c.decodeIfPresent(Bool.self, forKey: .current)) ?? nil) == true
        platform = c.decodeFlexibleString(forKey: .platform)
        deviceLabel = c.decodeFlexibleString(forKey: .deviceLabel)
        location = c.decodeFlexibleString(forKey: .location)
        lastSeenAt = (try? c.decodeIfPresent(Date.self, forKey: .lastSeenAt)) ?? nil
    }
}

struct ActiveSessionsResponse: Decodable {
    let sessions: [ActiveSession]
    enum CodingKeys: String, CodingKey { case sessions }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessions = c.decodeLossyArray([ActiveSession].self, forKey: .sessions)
    }
}

protocol ActiveSessionsServicing: Sendable {
    func sessions() async throws -> [ActiveSession]
    /// `false` sur 404 : la session était déjà fermée.
    func revoke(id: String) async throws -> Bool
    /// Nombre de sessions fermées.
    func revokeOthers() async throws -> Int
}

final class ActiveSessionsService: ActiveSessionsServicing {
    private let api: APIClient
    init(api: APIClient) { self.api = api }

    func sessions() async throws -> [ActiveSession] {
        try await api.request(APIEndpoint(path: "/api/auth/sessions"), as: ActiveSessionsResponse.self).sessions
    }

    func revoke(id: String) async throws -> Bool {
        struct Revoked: Decodable { let ok: Bool? }
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        do {
            _ = try await api.request(APIEndpoint(path: "/api/auth/sessions/\(encoded)", method: .delete), as: Revoked.self)
            return true
        } catch let error as APIError {
            if case .http(404, _, _, _, _) = error { return false }
            throw error
        }
    }

    func revokeOthers() async throws -> Int {
        struct RevokedOthers: Decodable { let revokedCount: Int? }
        let response = try await api.request(
            APIEndpoint(path: "/api/auth/sessions/revoke-others", method: .post), as: RevokedOthers.self
        )
        return response.revokedCount ?? 0
    }
}

/// Textes de l'écran, vérifiables sans vue.
enum ActiveSessionText {
    /// Nom servi (« iPhone 15 · iOS 18.1 »), sinon la plateforme.
    nonisolated static func title(_ session: ActiveSession) -> String {
        if let label = session.deviceLabel, !label.isEmpty { return readableModel(in: label) }
        switch session.platform?.lowercased() {
        case "ios": return "iPhone"
        case "android": return "Android"
        case "web": return String(localized: "Navigateur")
        default: return String(localized: "Appareil inconnu")
        }
    }

    /// Le serveur compose « <modèle> · <OS> » avec l'identifiant matériel que l'app envoie
    /// (`X-Client-Model`, « iPhone17,1 ») : on montre le nom commercial, ou « iPhone » / « iPad »
    /// pour un modèle absent de la table (IOS-107).
    nonisolated static func readableModel(in label: String) -> String {
        var parts = label.components(separatedBy: " · ")
        guard let model = parts.first else { return label }
        guard model.range(of: #"^(iPhone|iPad|iPod)\d+,\d+$|^(arm64|x86_64|i386)$"#, options: .regularExpression) != nil
        else {
            parts[0] = localizedServerWords(model)
            return parts.joined(separator: " · ")
        }
        let name = AppleDeviceDescriptor.marketingName(for: model)
        parts[0] = name != model ? name : (model.hasPrefix("iPad") ? "iPad" : "iPhone")
        return parts.joined(separator: " · ")
    }

    /// Mots que le serveur écrit en français dans `deviceLabel` (« Navigateur sur iPhone »,
    /// « Application iOS »…) : traduits dans la langue de l'app (IOS-110). Un nom de navigateur
    /// ou d'appareil reste tel quel.
    nonisolated static func localizedServerWords(_ label: String) -> String {
        switch label {
        case "Navigateur": return String(localized: "Navigateur")
        case "Navigateur web": return String(localized: "Navigateur web")
        case "Application iOS": return String(localized: "Application iOS")
        case "Application Android": return String(localized: "Application Android")
        default: break
        }
        guard let range = label.range(of: " sur ") else { return label }
        let browser = String(label[..<range.lowerBound])
        let system = String(label[range.upperBound...])
        let name = browser == "Navigateur" ? String(localized: "Navigateur") : browser
        // Clé propre : « %@ sur %@ » sert déjà à « 3 sur 5 » (« 3 of 5 » en anglais).
        return String(localized: "sessions.browserOnSystem", defaultValue: "\(name) sur \(system)")
    }

    /// « Lyon, France · Dernière activité il y a 2 h ».
    nonisolated static func meta(_ session: ActiveSession) -> String {
        let place = session.location ?? String(localized: "Origine inconnue")
        guard let lastSeen = session.lastSeenAt else { return place }
        return place + " · " + String(localized: "Dernière activité \(lastSeen.formatted(.sqRelative))")
    }

    nonisolated static func othersRevoked(_ count: Int) -> String {
        count == 0
            ? String(localized: "Aucune autre session à déconnecter.")
            : String(localized: "Sessions déconnectées : \(count)")
    }
}

@MainActor
final class ActiveSessionsViewModel: ObservableObject {
    enum Phase: Equatable { case loading, loaded, failed(String) }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var sessions: [ActiveSession] = []
    @Published private(set) var isActing = false
    @Published var notice: String?

    private let service: ActiveSessionsServicing
    init(service: ActiveSessionsServicing) { self.service = service }

    var hasOthers: Bool { sessions.contains { !$0.current } }

    func load() async {
        do {
            // La session courante en tête, puis la plus récemment vue (ordre du serveur).
            let loaded = try await service.sessions()
            sessions = loaded.filter(\.current) + loaded.filter { !$0.current }
            phase = .loaded
        } catch {
            if error.isCancellation { return }
            if sessions.isEmpty { phase = .failed(error.userFacingMessage) } else { notice = error.userFacingMessage }
        }
    }

    func revoke(_ session: ActiveSession) async {
        guard !session.current, !isActing else { return }
        isActing = true
        defer { isActing = false }
        do {
            notice = try await service.revoke(id: session.id)
                ? String(localized: "Session déconnectée.")
                : String(localized: "Cette session était déjà déconnectée.")
            await load()
        } catch {
            if !error.isCancellation { notice = String(localized: "Impossible de déconnecter cette session.") }
        }
    }

    func revokeOthers() async {
        guard !isActing else { return }
        isActing = true
        defer { isActing = false }
        do {
            notice = ActiveSessionText.othersRevoked(try await service.revokeOthers())
            await load()
        } catch {
            if !error.isCancellation { notice = String(localized: "Impossible de déconnecter les autres sessions.") }
        }
    }
}

struct ActiveSessionsView: View {
    @StateObject private var model: ActiveSessionsViewModel
    @State private var sessionToRevoke: ActiveSession?
    @State private var confirmsOthers = false

    init(service: ActiveSessionsServicing) {
        _model = StateObject(wrappedValue: ActiveSessionsViewModel(service: service))
    }

    var body: some View {
        List {
            Section {
                SQPageTitle(title: "Sessions actives",
                            subtitle: Text("Les appareils connectés à ton compte. Déconnecte ceux que tu ne reconnais pas."))
                    // 2 pt à gauche : une ligne de liste rogne le débord des glyphes (« ceux »).
                    .listRowInsets(EdgeInsets(top: SQSpace.xs, leading: SQSpace.xxs, bottom: SQSpace.sm, trailing: 0))
                    .listRowSeparator(.hidden)
            }
            .listRowBackground(Color.clear)

            switch model.phase {
            case .loading:
                Section {
                    HStack {
                        Spacer()
                        ProgressView("Chargement des sessions…")
                        Spacer()
                    }
                    .frame(minHeight: 72)
                }
            case .failed(let message):
                Section {
                    Label(message, systemImage: "wifi.exclamationmark")
                        .foregroundStyle(SQColor.labelSecondary)
                    Button("Réessayer") { Task { await model.load() } }
                        .frame(minHeight: 48)
                        .accessibilityIdentifier("sessions.retry")
                }
            case .loaded:
                Section {
                    ForEach(model.sessions) { session in
                        row(session)
                    }
                }
                if model.hasOthers {
                    Section {
                        Button(role: .destructive) {
                            confirmsOthers = true
                        } label: {
                            Label("Déconnecter ailleurs", systemImage: "rectangle.portrait.and.arrow.right")
                                .foregroundStyle(SQColor.dangerInk)
                                .frame(minHeight: 48)
                        }
                        .disabled(model.isActing)
                        .accessibilityIdentifier("sessions.signOutOthers")
                    } footer: {
                        Text("Seul cet appareil reste connecté.")
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                }
            }

            if let notice = model.notice {
                Section {
                    Label(notice, systemImage: "info.circle")
                        .foregroundStyle(SQColor.labelSecondary)
                        .accessibilityIdentifier("sessions.notice")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .sqPageListMargins()
        .background { SQPageSurface().ignoresSafeArea() }
        .tint(SQColor.brandRed)
        .navigationTitle("Sessions actives")
        // Barre Halo opaque à la place de la barre système en verre (lot UI 1).
        .sqPageBar(title: "Sessions actives", backIdentifier: "sessions.back")
        .sqRefreshable { await model.load() }
        .task { await model.load() }
        // Alertes et non `confirmationDialog` (IOS-107) : posé sur la liste, ce dernier s'ouvrait en
        // bulle pointée sur « Cet appareil », quelle que soit la ligne, et sans « Annuler » visible.
        .alert(
            sessionToRevoke.map { String(localized: "Déconnecter \(ActiveSessionText.title($0)) ?") } ?? "",
            isPresented: Binding(get: { sessionToRevoke != nil }, set: { if !$0 { sessionToRevoke = nil } }),
            presenting: sessionToRevoke
        ) { session in
            Button("Déconnecter", role: .destructive) {
                Task { await model.revoke(session) }
            }
            Button("Annuler", role: .cancel) {}
        } message: { _ in
            Text("Il faudra se reconnecter sur cet appareil.")
        }
        .alert(
            "Déconnecter toutes les autres sessions ?",
            isPresented: $confirmsOthers
        ) {
            Button("Déconnecter ailleurs", role: .destructive) {
                Task { await model.revokeOthers() }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Seul cet appareil reste connecté.")
        }
    }

    private func row(_ session: ActiveSession) -> some View {
        HStack(alignment: .center, spacing: SQSpace.md) {
            Image(systemName: Self.symbol(session))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(SQColor.label)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                HStack(spacing: SQSpace.sm) {
                    Text(verbatim: ActiveSessionText.title(session))
                        .font(SQType.callout(.bold))
                        .foregroundStyle(SQColor.label)
                        .fixedSize(horizontal: false, vertical: true)
                    if session.current {
                        Text("Cet appareil")
                            .font(SQType.caption(.semibold))
                            .foregroundStyle(SQColor.chipInk)
                            .padding(.horizontal, SQSpace.sm)
                            .padding(.vertical, 2)
                            .sqGlassFill(SQColor.chip, in: Capsule(style: .continuous), interactive: false)
                    }
                }
                Text(verbatim: ActiveSessionText.meta(session))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !session.current {
                Button("Déconnecter") { sessionToRevoke = session }
                    .buttonStyle(.borderless)
                    .font(SQFont.body(14, .semibold))
                    .foregroundStyle(SQColor.dangerInk)
                    .frame(minHeight: 44)
                    .disabled(model.isActing)
                    .accessibilityIdentifier("sessions.signOut.\(session.id)")
            }
        }
        .padding(.vertical, SQSpace.xs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sessions.row.\(session.id)")
    }

    private static func symbol(_ session: ActiveSession) -> String {
        switch session.platform?.lowercased() {
        case "ios", "android": return "iphone"
        case "web": return "desktopcomputer"
        default: return "questionmark.app"
        }
    }
}
