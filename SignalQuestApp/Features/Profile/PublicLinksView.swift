import SwiftUI
import UIKit

/// L32 « Mes liens publics » (Réglages › Confidentialité) : les liens que le membre a créés et
/// que tout le monde peut ouvrir sans compte, avec « Copier » et « Couper ». Parité du web (#2033).
/// La liste n'est lue qu'à l'ouverture de la page. Rien n'est suivi de nouveau : « ouvert N fois »
/// est le compteur que le serveur tenait déjà.
@MainActor
final class PublicLinksModel: ObservableObject {
    enum LoadState: Equatable { case loading, failed(String), ready }

    /// Ce que la page dit après une action : réussite ou échec, près de la liste et annoncé.
    struct Notice: Equatable {
        let message: String
        let isError: Bool
    }

    enum Action: Equatable {
        case cut, cutAndRemoveFromMap, deleteExpired, removeFromMap
    }

    /// Lignes montrées avant « Voir les N autres ».
    static let firstCount = 10

    @Published private(set) var state: LoadState = .loading
    @Published private(set) var links: [PublicLink] = []
    @Published private(set) var truncated = false
    @Published var showsAll = false
    @Published private(set) var busyID: String?
    @Published private(set) var notice: Notice?

    let service: PublicLinksServicing

    init(service: PublicLinksServicing) {
        self.service = service
    }

    var activeCount: Int { links.filter { !$0.expired }.count }
    var shown: [PublicLink] { showsAll ? links : Array(links.prefix(Self.firstCount)) }
    var hiddenCount: Int { max(0, links.count - Self.firstCount) }

    func load() async {
        if state != .ready { state = .loading }
        do {
            let page = try await service.links()
            links = Self.ordered(page.links)
            truncated = page.truncated
            state = .ready
        } catch {
            if error.isCancellation { return }
            // Une liste déjà lue reste à l'écran : seul le premier chargement montre l'échec en grand.
            if state == .ready {
                notice = Notice(message: Self.loadFailedMessage, isError: true)
            } else {
                state = .failed(Self.loadFailedMessage)
            }
        }
    }

    /// Les liens encore ouverts d'abord, dans l'ordre du serveur ; les expirés en fin de liste.
    nonisolated static func ordered(_ links: [PublicLink]) -> [PublicLink] {
        links.filter { !$0.expired } + links.filter(\.expired)
    }

    func copy(_ link: PublicLink) {
        UIPasteboard.general.string = link.url.absoluteString
        notice = Notice(message: String(localized: "Lien copié."), isError: false)
    }

    func perform(_ action: Action, on link: PublicLink) async {
        guard busyID == nil else { return }
        busyID = link.id
        defer { busyID = nil }
        do {
            switch action {
            case .cut, .deleteExpired:
                try await service.cut(link)
                remove(link)
            case .cutAndRemoveFromMap:
                try await service.cutAndRemoveFromMap(link)
                remove(link)
            case .removeFromMap:
                try await service.removeFromPublicMap(link)
                if let index = links.firstIndex(where: { $0.id == link.id }) { links[index].showOnMap = false }
            }
            notice = Notice(message: Self.doneMessage(action, link: link), isError: false)
        } catch {
            if error.isCancellation { return }
            notice = Notice(message: Self.failedMessage(action, error: error), isError: true)
        }
    }

    private func remove(_ link: PublicLink) {
        links.removeAll { $0.id == link.id }
    }

    nonisolated static var loadFailedMessage: String { String(localized: "Tes liens publics n’ont pas pu être lus.") }

    nonisolated static func doneMessage(_ action: Action, link: PublicLink) -> String {
        switch action {
        case .cut:
            return link.staysOpenAfterCut
                ? String(localized: "Lien coupé. La session reste ouverte à tous tant qu’elle est sur la carte publique.")
                : String(localized: "Lien coupé : il ne s’ouvre plus.")
        case .cutAndRemoveFromMap: return String(localized: "Lien coupé et session retirée de la carte publique.")
        case .deleteExpired: return String(localized: "Lien expiré supprimé.")
        case .removeFromMap: return String(localized: "Session retirée de la carte publique.")
        }
    }

    /// Un refus du serveur (403) a sa raison, qu'on dit telle quelle : « Réessaie » n'y changerait rien.
    nonisolated static func failedMessage(_ action: Action, error: Error) -> String {
        if case APIError.http(403, _, _, _, _) = error { return error.userFacingMessage }
        switch action {
        case .cut, .cutAndRemoveFromMap: return String(localized: "Le lien n’a pas pu être coupé. Réessaie.")
        case .deleteExpired: return String(localized: "Le lien n’a pas pu être supprimé. Réessaie.")
        case .removeFromMap: return String(localized: "La session n’a pas pu être retirée de la carte. Réessaie.")
        }
    }
}

/// Les textes d'une ligne, hors de la vue pour être testés.
enum PublicLinkText {
    static func day(_ date: Date, locale: Locale = .autoupdatingCurrent) -> String {
        date.formatted(Date.FormatStyle(locale: locale).day().month(.wide).year())
    }

    static func title(_ link: PublicLink) -> String {
        if link.kind == .sentinelle {
            return link.title.map { String(localized: "Box « \($0) »") } ?? String(localized: "Box Sentinelle")
        }
        if let title = link.title { return title }
        let date = day(link.createdAt)
        return link.kind == .webSpeedtest
            ? String(localized: "Speedtest du \(date)")
            : String(localized: "Session du \(date)")
    }

    /// Le nom tel qu'on le cite entre guillemets (confirmation, libellés des boutons) : le nom d'une box, sans « Box ».
    static func name(_ link: PublicLink) -> String {
        link.kind == .sentinelle ? (link.title ?? String(localized: "Box Sentinelle")) : title(link)
    }

    static func meta(_ link: PublicLink) -> String {
        var parts: [String] = []
        switch link.kind {
        case .coverageSession:
            parts.append(String(localized: "Ouverte à qui a le lien"))
            if link.showOnMap { parts.append(String(localized: "aussi sur la carte publique")) }
        case .session:
            if link.expired {
                parts.append(link.expiresAt.map { String(localized: "Expiré le \(day($0))") } ?? String(localized: "Expiré"))
            } else {
                parts.append(String(localized: "Créé le \(day(link.createdAt))"))
                parts.append(link.expiresAt.map { String(localized: "expire le \(day($0))") } ?? String(localized: "sans date de fin"))
            }
            if let count = link.viewCount { parts.append(opened(count)) }
        case .webSpeedtest:
            parts.append(String(localized: "Mesure du \(day(link.createdAt))"))
            parts.append(String(localized: "sans date de fin"))
        case .sentinelle:
            parts.append(link.expiresAt.map { String(localized: "Publique jusqu’au \(day($0))") }
                         ?? String(localized: "Publique, sans date de fin"))
        }
        return parts.joined(separator: " · ")
    }

    /// Le serveur compte aussi les ouvertures du créateur : la ligne le dit.
    static func opened(_ count: Int) -> String {
        count == 0 ? String(localized: "jamais ouvert") : String(localized: "ouvert \(count) fois, toi compris")
    }

    static func activeCount(_ count: Int) -> String {
        count == 0 ? String(localized: "Aucun lien actif") : String(localized: "\(count) liens actifs")
    }

    /// L'adresse en abrégé : le chemin et le début du jeton, sans l'hôte (le même sur toutes les lignes).
    static func shortURL(_ url: URL) -> String {
        var parts = url.path.split(separator: "/").map(String.init)
        let last = parts.popLast() ?? ""
        let head = parts.isEmpty ? "" : "/" + parts.joined(separator: "/")
        return last.count > 6 ? "\(head)/\(last.prefix(4))…" : "\(head)/\(last)"
    }

    static func confirmBody(_ link: PublicLink) -> String {
        let name = name(link)
        switch link.kind {
        case .coverageSession:
            return link.showOnMap
                ? String(localized: "« \(name) » est aussi sur la carte publique : sa page reste ouverte à tous, avec ou sans lien. Couper le lien ne la rend pas privée : pour cela, retire-la aussi de la carte.")
                : String(localized: "Les personnes qui ont l’adresse de « \(name) » ne pourront plus l’ouvrir. Tu pourras la repartager depuis la page de la session, sur le site.")
        case .sentinelle:
            return String(localized: "Les personnes qui ont le lien de « \(name) » ne pourront plus l’ouvrir. Ses abonnés restent abonnés : tu les gères depuis la box. La repartager créera une nouvelle adresse.")
        case .session, .webSpeedtest:
            return String(localized: "Les personnes qui ont le lien de « \(name) » ne pourront plus l’ouvrir. Si tu le partages à nouveau, il aura une nouvelle adresse.")
        }
    }

    static func removeFromMapBody(_ link: PublicLink) -> String {
        String(localized: "« \(name(link)) » ne sera plus visible sur la carte publique. Son lien reste ouvert à qui l’a, tant que tu ne le coupes pas.")
    }
}

private extension PublicLinkKind {
    var systemImage: String {
        switch self {
        case .coverageSession, .session: return "point.topleft.down.curvedto.point.bottomright.up"
        case .webSpeedtest: return "speedometer"
        case .sentinelle: return "wifi.router"
        }
    }
}

struct PublicLinksView: View {
    @StateObject private var model: PublicLinksModel
    /// Lien dont la coupure attend une confirmation.
    @State private var pendingCut: PublicLink?
    /// Session dont le retrait de la carte attend une confirmation.
    @State private var pendingMapRemoval: PublicLink?

    init(service: PublicLinksServicing) {
        _model = StateObject(wrappedValue: PublicLinksModel(service: service))
    }

    var body: some View {
        List {
            Section {
                SQPageTitle(title: "Liens publics",
                            subtitle: Text("Les liens que tu as créés : tout le monde peut les ouvrir, même sans compte. Coupe un lien, et il ne s’ouvre plus."))
                    .listRowInsets(EdgeInsets(top: SQSpace.xs, leading: SQSpace.xxs, bottom: SQSpace.sm, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            content
        }
        .scrollContentBackground(.hidden)
        .sqPageListMargins()
        .sqReadableWidth()
        .signalQuestBackground()
        .navigationTitle("Liens publics")
        .sqPageBar(title: "Liens publics", backIdentifier: "publicLinks.back")
        .sqRefreshable { await model.load() }
        .task { if model.state != .ready { await model.load() } }
        .alert("Couper ce lien ?", isPresented: Binding(
            get: { pendingCut != nil },
            set: { if !$0 { pendingCut = nil } }
        ), presenting: pendingCut) { link in
            if link.staysOpenAfterCut {
                Button("Couper et retirer de la carte", role: .destructive) { run(.cutAndRemoveFromMap, on: link) }
                Button("Couper le lien seulement") { run(.cut, on: link) }
            } else {
                Button("Couper le lien", role: .destructive) { run(.cut, on: link) }
            }
            Button("Garder", role: .cancel) { pendingCut = nil }
        } message: { link in
            Text(verbatim: PublicLinkText.confirmBody(link))
        }
        .alert("Retirer de la carte publique ?", isPresented: Binding(
            get: { pendingMapRemoval != nil },
            set: { if !$0 { pendingMapRemoval = nil } }
        ), presenting: pendingMapRemoval) { link in
            Button("Retirer de la carte", role: .destructive) { run(.removeFromMap, on: link) }
            Button("Garder", role: .cancel) { pendingMapRemoval = nil }
        } message: { link in
            Text(verbatim: PublicLinkText.removeFromMapBody(link))
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            Section {
                ProgressView("Chargement de tes liens…")
                    .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)
        case .failed(let message):
            Section {
                SQInlineError(message: message)
                Button("Réessayer") { Task { await model.load() } }
                    .foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("publicLinks.retry")
            }
            .listRowBackground(SQColor.dangerSoft)
        case .ready:
            if let notice = model.notice {
                Section {
                    if notice.isError {
                        SQInlineError(message: notice.message)
                    } else {
                        Label(notice.message, systemImage: "checkmark.circle.fill")
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("publicLinks.notice")
                            .sqAnnounce(notice.message)
                    }
                }
                .listRowBackground(notice.isError ? SQColor.dangerSoft : SQColor.surface)
            }
            if model.links.isEmpty {
                Section {
                    SQNotice(message: String(localized: "Quand tu partages une session, un speedtest du navigateur ou ta box Sentinelle, le lien apparaît ici.")
                                + "\n" + String(localized: "Le partage de position dans une conversation et les notes partagées à des membres n’y figurent pas : ils ne s’ouvrent pas sans compte."),
                             title: String(localized: "Aucun lien public"))
                        .accessibilityIdentifier("publicLinks.empty")
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(model.shown) { link in
                        PublicLinkRow(
                            link: link,
                            busy: model.busyID == link.id,
                            disabled: model.busyID != nil,
                            onCopy: { model.copy(link) },
                            onCut: { pendingCut = link },
                            onDelete: { run(.deleteExpired, on: link) },
                            onRemoveFromMap: { pendingMapRemoval = link }
                        )
                    }
                    if !model.showsAll && model.hiddenCount > 0 {
                        Button(String(localized: "Voir les \(model.hiddenCount) autres")) { model.showsAll = true }
                            .font(SQType.callout(.semibold))
                            .foregroundStyle(SQColor.accentInk)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("publicLinks.showMore")
                    }
                } header: {
                    Text(verbatim: PublicLinkText.activeCount(model.activeCount)).sqKicker()
                } footer: {
                    if model.truncated {
                        Text("Seuls les 300 liens les plus récents sont affichés.")
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                }
                .listRowBackground(SQColor.surface)
            }
        }
    }

    private func run(_ action: PublicLinksModel.Action, on link: PublicLink) {
        pendingCut = nil
        pendingMapRemoval = nil
        Task { await model.perform(action, on: link) }
    }
}

private struct PublicLinkRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let link: PublicLink
    let busy: Bool
    let disabled: Bool
    let onCopy: () -> Void
    let onCut: () -> Void
    let onDelete: () -> Void
    let onRemoveFromMap: () -> Void

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.sm))
            : AnyLayout(HStackLayout(alignment: .top, spacing: SQSpace.md))
        layout {
            if !dynamicTypeSize.isAccessibilitySize {
                ProfileMenuIcon(systemImage: link.kind.systemImage)
            }
            details
                .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .padding(.vertical, SQSpace.xxs)
        .accessibilityElement(children: .contain)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: SQSpace.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: SQSpace.xs) {
                Text(verbatim: PublicLinkText.title(link))
                    .font(SQFont.body(16, .semibold, relativeTo: .body))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                if link.kind == .sentinelle, let owner = link.ownerLabel {
                    pill([link.ownerEmoji, owner].compactMap { $0 }.joined(separator: " "))
                }
                if link.expired { pill(String(localized: "Expiré")) }
            }
            Text(verbatim: PublicLinkText.meta(link))
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if !link.expired {
                Text(verbatim: PublicLinkText.shortURL(link.url))
                    .font(SQFont.body(12, relativeTo: .caption))
                    .monospaced()
                    .foregroundStyle(SQColor.labelSecondary)
                    .lineLimit(1)
                    .accessibilityLabel(Text(verbatim: link.url.absoluteString))
            }
            // Dans la colonne du texte : la session reste publique tant qu'elle est sur la carte.
            if link.staysOpenAfterCut {
                Button("Retirer de la carte publique", action: onRemoveFromMap)
                    .font(SQType.caption(.bold))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .buttonStyle(.borderless)
                    .disabled(disabled)
                    .accessibilityIdentifier("publicLinks.removeFromMap.\(link.serverId)")
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: SQSpace.xs) {
            if busy {
                SQSpinner().frame(width: 44, height: 44)
            } else if link.expired {
                SQIconButton("trash", label: "Supprimer « \(PublicLinkText.name(link)) »",
                             identifier: "publicLinks.delete.\(link.serverId)", action: onDelete)
                    .disabled(disabled)
            } else {
                SQIconButton("doc.on.doc", label: "Copier le lien de « \(PublicLinkText.name(link)) »",
                             identifier: "publicLinks.copy.\(link.serverId)", action: onCopy)
                SQIconButton("scissors", label: "Couper le lien de « \(PublicLinkText.name(link)) »",
                             identifier: "publicLinks.cut.\(link.serverId)", action: onCut)
                    .disabled(disabled)
            }
        }
        .buttonStyle(.borderless)
    }

    private func pill(_ text: String) -> some View {
        Text(verbatim: text)
            .font(SQType.caption(.bold))
            .foregroundStyle(SQColor.ink2)
            .padding(.horizontal, SQSpace.sm)
            .padding(.vertical, 2)
            .sqGlassFill(SQColor.chip, in: Capsule(), interactive: false)
            .fixedSize()
    }
}
