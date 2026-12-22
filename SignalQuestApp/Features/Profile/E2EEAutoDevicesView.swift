import CryptoKit
import SwiftUI
import UIKit

// MARK: - Appareil retiré du compte

/// Textes d'un appareil retiré à distance (E2EE-AUTO §4.3) : l'écran Appareils et
/// l'écran de connexion qui suit disent la même chose.
enum E2EEAutoRemovedDevice {
    /// Raison donnée par le serveur ou le journal ; nil quand elle n'explique rien au membre.
    static func reasonText(_ reason: E2EEAutoLog.RevokeReason?) -> String? {
        switch reason {
        case .notMe?, .emailNotMe?: return String(localized: "Retiré : « Ce n’est pas moi »")
        case .admin?: return String(localized: "Retiré par l’équipe SignalQuest")
        case .user?, .v2Revoke?: return String(localized: "Retiré depuis un appareil du compte")
        case .identityReset?: return String(localized: "Retiré par une réinitialisation")
        case .inactive?, .accountDeleted?, nil: return nil
        }
    }

    /// `INACTIVE` s'inscrit de nouveau seul et `ACCOUNT_DELETED` n'a plus de compte : ni l'un
    /// ni l'autre n'est « retiré ».
    static func isRemoval(_ reason: E2EEAutoLog.RevokeReason?) -> Bool {
        reason != .inactive && reason != .accountDeleted
    }

    static var title: String { String(localized: "Cet appareil a été retiré de ton compte.") }
    static var hint: String { String(localized: "Reconnecte-toi pour l’ajouter de nouveau.") }

    /// Message de l'écran de connexion : le constat, la raison si elle est connue, puis la suite.
    static func loginMessage(reason: E2EEAutoLog.RevokeReason?) -> String {
        let lead = "\(title) \(hint)"
        guard let reasonText = reasonText(reason) else { return lead }
        return lead + "\n" + reasonText
    }
}

// MARK: - Appareils du compte (E2EE-AUTO)

/// Appareils du compte lus dans le journal vérifié (E2EE-AUTO §4.2, §4.4) : ce
/// que l'écran montre vient des entrées signées, jamais d'une liste du serveur.
/// Le libellé (« iPhone », « Pixel 8 ») n'est pas au journal : seule la
/// plateforme, la date d'ajout et l'empreinte courte le sont. Libellé et
/// dernière activité viennent d'une lecture à part, pour l'affichage seul.
@MainActor
final class E2EEAutoDevicesViewModel: ObservableObject {
    struct Dependencies {
        var ownDeviceId: () -> String?
        var readOwnAccount: () async -> E2EEAutoEnrollment.OwnAccount
        var revoke: (_ deviceId: String, _ reason: E2EEAutoLog.RevokeReason) async -> E2EEAutoDeviceRevocation.Outcome
        /// Téléphone perdu (révision 21) : code e-mail, puis révocation avec son jeton.
        var requestConfirmation: () async -> E2EEAutoDeviceRevocation.ConfirmationRequestOutcome = { .failed("e2ee-auto-unavailable") }
        var verifyConfirmation: (_ confirmationId: String, _ code: String, _ secondFactor: TwoFactorProof?) async
            -> E2EEAutoDeviceRevocation.ConfirmationVerifyOutcome = { _, _, _ in .failed("e2ee-auto-unavailable") }
        var revokeConfirmed: (_ deviceId: String, _ reason: E2EEAutoLog.RevokeReason, _ confirmationToken: String) async
            -> E2EEAutoDeviceRevocation.Outcome = { _, _, _ in .failed("e2ee-auto-unavailable") }
        /// Libellés et activités (§4.2, révision 12) ; nil : inconnus, sans message.
        var readLabels: () async -> [String: E2EEAutoDeviceLabels.Display]? = { nil }
        /// Sortie du mode renforcé (§6, temps 1) ; l'écran ne l'adopte qu'à la relecture du journal.
        var leaveStrict: () async -> E2EEAutoModeSetting.Outcome = { .failed("e2ee-auto-mode-unavailable") }
        /// Passkey (§5.5) : ce que l'app propose, puis la feuille système et le dépôt.
        var passkeyOffer: () async -> E2EEAutoPasskeyContract.Offer = { .none }
        var protectWithPasskey: (_ offer: E2EEAutoPasskeyContract.Offer) async -> PasskeyResult = { _ in .failed }
        var nowMs: () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
        /// Marqueur posé quand cet appareil a été retiré à distance (§4.3) ; nil sinon.
        var revocation: () -> E2EEAutoEnrollment.Revocation? = { nil }
    }

    enum Phase: Equatable {
        case loading
        case loaded
        /// Cet appareil n'est pas encore au journal : l'inscription le fera.
        case notEnrolled
        /// Cet appareil a été retiré du compte à distance : seule une nouvelle connexion l'ajoute de nouveau.
        case removed(E2EEAutoLog.RevokeReason?)
        /// Journal refusé par le vérificateur (fourche, retour en arrière) : rien n'est montré.
        case refused
        /// Réseau, serveur : nouvel essai.
        case unavailable
    }

    typealias PasskeyResult = E2EEAutoPasskeyGesture.Result

    struct Row: Identifiable, Equatable {
        let id: String
        let platform: E2EEAutoLog.Platform
        let isCurrent: Bool
        let status: E2EEAutoLog.DeviceStatus
        let addedAtMs: Int64
        let revokedAtMs: Int64?
        let revokeReason: E2EEAutoLog.RevokeReason?
        /// 4 groupes de 5 chiffres (§7), à comparer avec l'écran de l'autre appareil.
        let shortFingerprint: [String]
        /// Texte fourni à l'inscription, affiché tel quel : il ne prouve rien.
        var label: String?
        var lastSeenAtMs: Int64?
    }

    /// Confirmation par e-mail en cours (révision 21) : un code ouvre une seule révocation.
    struct EmailConfirmation: Identifiable, Equatable {
        let row: Row
        let reason: E2EEAutoLog.RevokeReason
        /// nil : demande du code en cours, ou à refaire.
        var request: E2EEAutoRevokeConfirmationContract.Request?
        var message: String?
        var id: String { row.id }
    }

    /// Retirés depuis moins de 30 jours : la trace d'une révocation reste visible un temps.
    static let revokedWindowMs: Int64 = 30 * 24 * 3_600_000

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var rows: [Row] = []
    @Published private(set) var revokedRows: [Row] = []
    @Published private(set) var isActing = false
    /// Garde des 24 h (§4.4) : heure à partir de laquelle cet appareil révoque les autres.
    @Published private(set) var othersRevocableAtMs: Int64?
    @Published var errorMessage: String?
    @Published var confirmationMessage: String?
    @Published var emailConfirmation: EmailConfirmation?
    /// Mode du compte, lu au journal vérifié.
    @Published private(set) var mode: E2EEAutoLog.Mode = .normal
    @Published private(set) var passkeyOffer: E2EEAutoPasskeyContract.Offer = .none
    /// Auto-révocation écrite : la vue ferme la session.
    @Published private(set) var signedOut = false

    private let dependencies: Dependencies
    /// Dernière lecture réussie : une lecture en échec ne les efface pas.
    private var labels: [String: E2EEAutoDeviceLabels.Display] = [:]
    private var account: E2EEAutoLog.AccountState?

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    var current: Row? { rows.first(where: \.isCurrent) }

    /// Cet appareil est actif et inscrit depuis 24 h : il peut révoquer les autres.
    var canRevokeOthers: Bool {
        guard current?.status == .active else { return false }
        return othersRevocableAtMs.map { dependencies.nowMs() >= $0 } ?? true
    }

    /// Inscrit depuis moins de 24 h et actif : il retire un autre appareil avec un code e-mail.
    var revokesOthersByEmail: Bool {
        current?.status == .active && !canRevokeOthers
    }

    /// Heures entières restantes avant la fin de la garde des 24 h, au moins 1.
    var hoursBeforeRevokingOthers: Int? {
        guard current?.status == .active, let at = othersRevocableAtMs else { return nil }
        let remaining = at - dependencies.nowMs()
        guard remaining > 0 else { return nil }
        return max(1, Int((remaining + 3_599_999) / 3_600_000))
    }

    var activeCount: Int { rows.filter { $0.status == .active }.count }

    /// Quitter le mode renforcé (§6, temps 1) : même garde que révoquer les autres
    /// (actif, inscrit depuis 24 h). L'app ne met plus un compte en `STRICT`.
    var canLeaveStrict: Bool {
        canRevokeOthers && mode == .strict
    }

    func leaveStrict() async {
        guard !isActing, canLeaveStrict else { return }
        isActing = true
        errorMessage = nil
        defer { isActing = false }
        switch await dependencies.leaveStrict() {
        case .set:
            break
        case .tooRecent:
            errorMessage = String(localized: "Cet appareil a été ajouté il y a moins de 24 h : change le mode depuis un appareil plus ancien.")
        case .notActive:
            errorMessage = String(localized: "Cet appareil attend encore son activation : il ne peut pas changer le mode.")
        case .logRefused:
            errorMessage = String(localized: "Le journal des appareils n’a pas pu être vérifié. Le mode n’a pas changé.")
        case .retryLater, .failed:
            errorMessage = String(localized: "Impossible de changer le mode. Réessaie dans un instant.")
        }
        await load()
    }

    func protectWithPasskey() async {
        guard !isActing, passkeyOffer == .create || { if case .update = passkeyOffer { return true }; return false }() else { return }
        isActing = true
        errorMessage = nil
        defer { isActing = false }
        if let message = Self.passkeyMessage(await dependencies.protectWithPasskey(passkeyOffer)) {
            if case .done = message { confirmationMessage = message.text } else { errorMessage = message.text }
        }
        passkeyOffer = await dependencies.passkeyOffer()
    }

    enum PasskeyMessage: Equatable {
        case done(String)
        case problem(String)
        var text: String { switch self { case .done(let text), .problem(let text): return text } }
    }

    /// Texte d'un geste passkey ; nil quand la personne a fermé la feuille.
    static func passkeyMessage(_ result: PasskeyResult) -> PasskeyMessage? {
        switch result {
        case .done:
            return .done(String(localized: "Ta passkey ouvre maintenant tes messages sur tes autres appareils."))
        case .cancelled:
            return nil
        case .unsupported:
            return .problem(String(localized: "Ton gestionnaire de passkeys ne permet pas de protéger l’historique."))
        case .limit:
            return .problem(String(localized: "Ton compte a déjà dix passkeys pour l’historique."))
        case .tooRecent:
            return .problem(String(localized: "Réessaie demain : cet appareil a été ajouté il y a moins de 24 h."))
        case .failed:
            return .problem(String(localized: "Impossible de protéger l’historique avec la passkey. Réessaie dans un instant."))
        }
    }

    func load() async {
        // Appareil déjà retiré : l'identité est effacée, le marqueur le dit sans réseau.
        if dependencies.ownDeviceId() == nil, let marker = dependencies.revocation(), E2EEAutoRemovedDevice.isRemoval(marker.reason) {
            rows = []
            revokedRows = []
            phase = .removed(marker.reason)
            return
        }
        if rows.isEmpty { phase = .loading }
        switch await dependencies.readOwnAccount() {
        case .verified(let account):
            apply(account)
            if let read = await dependencies.readLabels() {
                labels = read
                if let kept = self.account { apply(kept) }
            }
            passkeyOffer = await dependencies.passkeyOffer()
        case .refused:
            rows = []
            revokedRows = []
            phase = .refused
        case .inconclusive:
            if rows.isEmpty { phase = .unavailable }
            else { errorMessage = String(localized: "Impossible d’actualiser la liste des appareils. Réessaie.") }
        }
    }

    func apply(_ account: E2EEAutoLog.AccountState) {
        self.account = account
        mode = account.mode
        let ownId = dependencies.ownDeviceId()
        let nowMs = dependencies.nowMs()
        // Retiré à distance, pas encore purgé : le journal le dit déjà.
        if let ownId, let own = account.devices[ownId], own.status == .revoked,
           E2EEAutoRemovedDevice.isRemoval(own.revokeReason) {
            rows = []
            revokedRows = []
            phase = .removed(own.revokeReason)
            return
        }
        let all = account.devices.values.map { row($0, in: account, ownId: ownId) }
        // Cet appareil d'abord, puis du plus récent au plus ancien.
        rows = all.filter { $0.status != .revoked }
            .sorted { ($0.isCurrent ? 1 : 0, $0.addedAtMs, $0.id) > ($1.isCurrent ? 1 : 0, $1.addedAtMs, $1.id) }
        revokedRows = all.filter { row in
            row.status == .revoked && !row.isCurrent && (row.revokedAtMs.map { nowMs - $0 < Self.revokedWindowMs } ?? false)
        }
        .sorted { ($0.revokedAtMs ?? 0, $0.id) > ($1.revokedAtMs ?? 0, $1.id) }
        othersRevocableAtMs = ownId.flatMap { account.devices[$0] }.map { $0.addedAtMs + E2EEAutoLog.signerMinAgeMs }
        phase = rows.contains(where: \.isCurrent) ? .loaded : .notEnrolled
    }

    /// Un appareil du journal lu, retiré depuis longtemps compris (l'alerte « Nouvelle clé
    /// d'historique » nomme son signataire quel que soit l'âge du retrait).
    func row(id deviceId: String) -> Row? {
        guard let account, let device = account.devices[deviceId] else { return nil }
        return row(device, in: account, ownId: dependencies.ownDeviceId())
    }

    private func row(_ device: E2EEAutoLog.DeviceState, in account: E2EEAutoLog.AccountState, ownId: String?) -> Row {
        Row(
            id: device.deviceId, platform: device.platform, isCurrent: device.deviceId == ownId, status: device.status,
            addedAtMs: device.addedAtMs, revokedAtMs: device.revokedAtMs, revokeReason: device.revokeReason,
            shortFingerprint: E2EEAutoSafetyCode.shortFingerprint(E2EEAutoSafetyCode.deviceFingerprint(
                userId: account.userId, deviceId: device.deviceId, signingKeyB64: device.signingKeyB64
            )) ?? [],
            label: labels[device.deviceId]?.label, lastSeenAtMs: labels[device.deviceId]?.lastSeenAtMs
        )
    }

    func revoke(_ row: Row, reason: E2EEAutoLog.RevokeReason) async {
        guard !isActing else { return }
        // Moins de 24 h : le code e-mail d'abord, la révocation ensuite.
        if !row.isCurrent, revokesOthersByEmail {
            await startEmailConfirmation(row, reason: reason)
            return
        }
        guard row.isCurrent || canRevokeOthers else { return }
        isActing = true
        errorMessage = nil
        defer { isActing = false }
        let outcome = await dependencies.revoke(row.id, reason)
        // L'horloge locale s'est trompée : le serveur garde la main.
        if outcome == .tooRecent, !row.isCurrent, current?.status == .active {
            isActing = false
            await startEmailConfirmation(row, reason: reason)
            return
        }
        apply(outcome, row: row, reason: reason)
        await load()
    }

    private func apply(_ outcome: E2EEAutoDeviceRevocation.Outcome, row: Row, reason: E2EEAutoLog.RevokeReason) {
        switch outcome {
        case .revoked(ownDevice: true):
            signedOut = true
        case .revoked:
            var message = reason == .notMe
                ? String(localized: "Appareil retiré. Tes autres sessions ont été fermées : change ton mot de passe si quelqu’un d’autre le connaît.")
                : String(localized: "Appareil retiré. Il ne reçoit plus tes messages.")
            // Un appareil Apple resté sur l'identifiant Apple garde la synchro du trousseau iCloud.
            if row.platform == .ios {
                message += "\n\n" + String(localized: "S’il est perdu ou volé, retire-le aussi de ton identifiant Apple : Réglages > ton nom, ou Localiser > Effacer.")
            }
            confirmationMessage = message
        case .tooRecent:
            errorMessage = String(localized: "Cet appareil a été ajouté il y a moins de 24 h : passe par un appareil plus ancien pour en retirer un autre.")
        case .confirmationInvalid:
            errorMessage = String(localized: "Ce code n’est plus valable. Demande un nouveau code.")
        case .notActive:
            errorMessage = String(localized: "Cet appareil attend encore son activation : il ne peut retirer aucun appareil.")
        case .notFound:
            errorMessage = String(localized: "Cet appareil n’existe plus sur ton compte.")
        case .thisDeviceRevoked, .reauthenticate:
            errorMessage = String(localized: "La session a changé. Reconnecte-toi avant de gérer les appareils.")
        case .updateRequired:
            errorMessage = String(localized: "Mets à jour SignalQuest pour gérer tes appareils.")
        case .logRefused:
            errorMessage = String(localized: "Le journal des appareils n’a pas pu être vérifié. Aucun appareil n’a été retiré.")
        case .retryLater, .failed:
            errorMessage = String(localized: "Impossible de retirer cet appareil. Réessaie dans un instant.")
        }
    }

    // MARK: Confirmation par e-mail (révision 21)

    func startEmailConfirmation(_ row: Row, reason: E2EEAutoLog.RevokeReason) async {
        errorMessage = nil
        emailConfirmation = EmailConfirmation(row: row, reason: reason)
        await requestEmailCode()
    }

    /// Demande (ou redemande) le code ; une nouvelle demande annule la précédente.
    func requestEmailCode() async {
        guard !isActing, var pending = emailConfirmation else { return }
        isActing = true
        pending.request = nil
        pending.message = nil
        emailConfirmation = pending
        let outcome = await dependencies.requestConfirmation()
        isActing = false
        guard emailConfirmation?.id == pending.id else { return }
        switch outcome {
        case .sent(let request):
            pending.request = request
        case .notNeeded:
            // Inscrit depuis 24 h entre-temps : il révoque sans code.
            emailConfirmation = nil
            othersRevocableAtMs = dependencies.nowMs()
            await revoke(pending.row, reason: pending.reason)
            return
        case .emailUnavailable:
            pending.message = String(localized: "Ton compte n’a pas d’adresse e-mail. Retire cet appareil depuis un appareil plus ancien.")
        case .rateLimited:
            pending.message = String(localized: "Trois codes ont déjà été demandés en 24 h. Retire cet appareil depuis un appareil plus ancien, ou réessaie plus tard.")
        case .notActive:
            pending.message = String(localized: "Cet appareil attend encore son activation : il ne peut retirer aucun appareil.")
        case .thisDeviceRevoked, .reauthenticate:
            pending.message = String(localized: "La session a changé. Reconnecte-toi avant de gérer les appareils.")
        case .updateRequired:
            pending.message = String(localized: "Mets à jour SignalQuest pour gérer tes appareils.")
        case .retryLater, .failed:
            pending.message = String(localized: "Impossible d’envoyer le code. Réessaie dans un instant.")
        }
        emailConfirmation = pending
    }

    /// Code e-mail, puis, si le compte a la 2FA, le code de l'application ou un code de secours
    /// (contrat 2FA r3, §7.8 C2) ; enfin la révocation avec le jeton.
    func submitEmailCode(_ code: String, secondFactor: TwoFactorProof?) async {
        guard !isActing, var pending = emailConfirmation, let request = pending.request else { return }
        let code = code.trimmingCharacters(in: .whitespaces)
        // Le code de l'application perd ses espaces ; le code de secours part tel que tapé.
        let secondFactor: TwoFactorProof? = request.totpRequired ? secondFactor.map { (factor: TwoFactorProof) -> TwoFactorProof in
            if case .app(let totp) = factor { return .app(totp.trimmingCharacters(in: .whitespaces)) }
            return factor
        } : nil
        guard E2EEAutoRevokeConfirmationContract.isCode(code),
              !request.totpRequired || secondFactor.map(E2EEAutoRevokeConfirmationContract.isReady) == true else {
            pending.message = secondFactor?.backupCode == nil || !E2EEAutoRevokeConfirmationContract.isCode(code)
                ? String(localized: "Saisis les 6 chiffres reçus.")
                : String(localized: "Ce code de secours n’est pas valide.")
            emailConfirmation = pending
            return
        }
        isActing = true
        pending.message = nil
        emailConfirmation = pending
        defer { isActing = false }
        switch await dependencies.verifyConfirmation(request.confirmationId, code, secondFactor) {
        case .token(let token):
            let outcome = await dependencies.revokeConfirmed(pending.row.id, pending.reason, token)
            if case .confirmationInvalid = outcome {
                pending.request = nil
                pending.message = String(localized: "Ce code n’est plus valable. Demande un nouveau code.")
                emailConfirmation = pending
                return
            }
            emailConfirmation = nil
            apply(outcome, row: pending.row, reason: pending.reason)
            await load()
            return
        case .codeInvalid(let left?) where left == 0:
            pending.request = nil
            pending.message = String(localized: "Trop d’essais. Demande un nouveau code.")
        case .codeInvalid(let left?):
            pending.message = String(localized: "Code incorrect. Essais restants : \(left).")
        case .codeInvalid:
            pending.message = String(localized: "Code incorrect.")
        case .totpRequired:
            pending.message = String(localized: "Saisis aussi le code de ton application d’authentification.")
        case .expired:
            pending.request = nil
            pending.message = String(localized: "Ce code a expiré ou a déjà servi. Demande un nouveau code.")
        case .thisDeviceRevoked, .reauthenticate:
            pending.message = String(localized: "La session a changé. Reconnecte-toi avant de gérer les appareils.")
        case .updateRequired:
            pending.message = String(localized: "Mets à jour SignalQuest pour gérer tes appareils.")
        case .retryLater, .failed:
            pending.message = String(localized: "Impossible de vérifier le code. Réessaie dans un instant.")
        }
        emailConfirmation = pending
    }

    func cancelEmailConfirmation() {
        emailConfirmation = nil
    }
}

extension E2EEAutoDevicesViewModel {
    /// Modèle de la session courante ; sans session ni clé du journal, la liste reste indisponible.
    static func live(api: APIClient) -> E2EEAutoDevicesViewModel {
        guard let session = LocalAccountScope.sessionSnapshot(), session.ownerScopeId.hasPrefix("user:"),
              let reader = E2EEAutoLogReader.live(session: session, api: api) else {
            return E2EEAutoDevicesViewModel(dependencies: .init(
                ownDeviceId: { nil }, readOwnAccount: { .inconclusive }, revoke: { _, _ in .reauthenticate }
            ))
        }
        let userId = String(session.ownerScopeId.dropFirst("user:".count))
        let namespace = session.ownerNamespace
        return E2EEAutoDevicesViewModel(dependencies: .init(
            ownDeviceId: { (try? E2EEV2DeviceIdentityStore().load(ownerNamespace: namespace))?.deviceId },
            readOwnAccount: { await E2EEAutoDeviceRevocation.ownAccount(reader: reader, userId: userId) },
            revoke: { deviceId, reason in
                guard let revocation = E2EEAutoDeviceRevocation.live(session: session, api: api) else { return .reauthenticate }
                return await revocation.revoke(deviceId: deviceId, reason: reason)
            },
            requestConfirmation: {
                guard let revocation = E2EEAutoDeviceRevocation.live(session: session, api: api) else { return .reauthenticate }
                return await revocation.requestConfirmation()
            },
            verifyConfirmation: { confirmationId, code, secondFactor in
                guard let revocation = E2EEAutoDeviceRevocation.live(session: session, api: api) else { return .reauthenticate }
                return await revocation.verifyConfirmation(confirmationId: confirmationId, code: code, secondFactor: secondFactor)
            },
            revokeConfirmed: { deviceId, reason, token in
                guard let revocation = E2EEAutoDeviceRevocation.live(session: session, api: api) else { return .reauthenticate }
                return await revocation.revoke(deviceId: deviceId, reason: reason, confirmationToken: token)
            },
            readLabels: E2EEAutoDeviceLabels.live(session: session, api: api),
            leaveStrict: {
                guard let setting = E2EEAutoModeSetting.live(session: session, api: api) else { return .failed("e2ee-auto-mode-unavailable") }
                return await setting.leaveStrict()
            },
            // Les réglages montrent toujours ce qui est possible : « déjà proposée » ne vaut que pour l'invitation.
            passkeyOffer: {
                guard let backup = E2EEAutoPasskeyBackup.live(session: session, api: api) else { return .none }
                return await backup.offer(
                    prfAvailable: E2EEAutoPasskeyAuthenticator.isAvailable,
                    localPasskeyWanted: E2EEAutoPasskeyMarks.localPasskeyWanted(namespace)
                )
            },
            protectWithPasskey: { offer in
                guard let backup = E2EEAutoPasskeyBackup.live(session: session, api: api) else { return .failed }
                let result = await E2EEAutoPasskeyGesture.perform(offer, backup: backup, userId: userId)
                if result == .done, offer == .create { E2EEAutoPasskeyMarks.setLocalPasskeyWanted(false, namespace) }
                return result
            },
            revocation: {
                E2EEAutoRevocationMarker.read(
                    store: KeychainStore(service: "fr.signalquest.ios.e2ee"),
                    ownerNamespace: namespace, authToken: api.credentials.accessToken()
                )
            }
        ))
    }

}

struct E2EEAutoDevicesView: View {
    @EnvironmentObject private var session: AuthSessionViewModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @StateObject private var model: E2EEAutoDevicesViewModel
    @State private var rowToRevoke: E2EEAutoDevicesViewModel.Row?
    @State private var detailRow: E2EEAutoDevicesViewModel.Row?
    @State private var confirmsSignOut = false

    init(api: APIClient) {
        _model = StateObject(wrappedValue: E2EEAutoDevicesViewModel.live(api: api))
    }

    init(model: @autoclosure @escaping () -> E2EEAutoDevicesViewModel) {
        _model = StateObject(wrappedValue: model())
    }

    var body: some View {
        List {
            switch model.phase {
            case .loading:
                Section {
                    HStack {
                        Spacer()
                        ProgressView("Chargement des appareils…")
                        Spacer()
                    }
                    .frame(minHeight: 72)
                }
            case .removed(let reason):
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: SQSpace.xs) {
                            Text(E2EEAutoRemovedDevice.title)
                                .font(SQType.body)
                            if let text = E2EEAutoRemovedDevice.reasonText(reason) {
                                Text(text)
                                    .font(SQType.callout)
                                    .foregroundStyle(SQColor.labelSecondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "iphone.slash")
                            .foregroundStyle(SQColor.dangerInk)
                    }
                    Button("Se reconnecter") {
                        Task { await session.reconnectAfterDeviceRemoval(reason: reason) }
                    }
                    .frame(minHeight: 48)
                    .accessibilityIdentifier("e2eeAuto.devices.reconnect")
                } footer: {
                    Text(E2EEAutoRemovedDevice.hint)
                        .foregroundStyle(SQColor.labelSecondary)
                }
            case .notEnrolled:
                Section {
                    Label("Cet appareil s’inscrit au chiffrement de bout en bout. Reviens dans un instant.", systemImage: "iphone.gen3.badge.play")
                        .font(SQType.body)
                        .foregroundStyle(SQColor.labelSecondary)
                }
                devicesSection
            case .refused:
                Section {
                    Label {
                        Text("Le journal des appareils n’a pas pu être vérifié. Par prudence, rien n’est affiché ni modifié.")
                            .font(SQType.body)
                    } icon: {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(SQColor.dangerInk)
                    }
                }
            case .unavailable:
                Section {
                    Label("Impossible de charger la liste des appareils.", systemImage: "wifi.exclamationmark")
                        .foregroundStyle(SQColor.labelSecondary)
                    Button("Réessayer") { Task { await model.load() } }
                        .frame(minHeight: 48)
                }
            case .loaded:
                devicesSection
                passkeySection
                if model.mode == .strict { strictModeSection }
                if !model.revokedRows.isEmpty {
                    Section {
                        ForEach(model.revokedRows) { row in
                            deviceRow(row)
                        }
                    } header: {
                        Text("Retirés récemment")
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                }
                if let current = model.current {
                    Section {
                        Button(role: .destructive) {
                            confirmsSignOut = true
                        } label: {
                            Label("Déconnecter cet appareil", systemImage: "rectangle.portrait.and.arrow.right")
                                .foregroundStyle(SQColor.dangerInk)
                                .frame(minHeight: 48)
                        }
                        .disabled(model.isActing)
                        .accessibilityIdentifier("e2eeAuto.devices.signOut")
                    } footer: {
                        Group {
                            if current.status == .pending {
                                Text("Ferme la session sur cet appareil.")
                            } else {
                                Text("Retire cet appareil du compte et ferme sa session. Il faudra te reconnecter pour l’ajouter de nouveau.")
                            }
                        }
                        .foregroundStyle(SQColor.labelSecondary)
                    }
                }
            }

            if let errorMessage = model.errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(SQColor.dangerInk)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background { SQPageSurface().ignoresSafeArea() }
        .tint(SQColor.brandRed)
        .navigationTitle("Appareils")
        .navigationBarTitleDisplayMode(.inline)
        .sqRefreshable { await model.load() }
        .task { await model.load() }
        .onChangeCompat(of: model.signedOut) { _, signedOut in
            guard signedOut else { return }
            Task { await session.logout(deviceDisconnected: true) }
        }
        .sqConfirmation(
            rowToRevoke.map { String(localized: "Retirer \(Self.deviceName($0)) ?") } ?? "",
            isPresented: Binding(get: { rowToRevoke != nil }, set: { if !$0 { rowToRevoke = nil } }),
            presenting: rowToRevoke
        ) { row in
            SQAction("Retirer cet appareil", role: .destructive) {
                Task { await model.revoke(row, reason: .user) }
            }
            SQAction("Ce n’est pas moi", role: .destructive) {
                Task { await model.revoke(row, reason: .notMe) }
            }
        } message: { _ in
            Text("Il ne recevra plus tes messages. « Ce n’est pas moi » ferme aussi toutes tes autres sessions.")
        }
        .sqConfirmation(
            "Déconnecter cet appareil ?",
            isPresented: $confirmsSignOut
        ) {
            SQAction("Déconnecter", role: .destructive) {
                guard let current = model.current else { return }
                // En attente, l'appareil ne révoque rien, pas même lui (§4.4) : seule la session se ferme.
                if current.status == .pending {
                    Task { await session.logout(deviceDisconnected: true) }
                } else {
                    Task { await model.revoke(current, reason: .user) }
                }
            }
        }
        .sqPresent(item: $detailRow) { row in
            detailSheet(row)
        }
        .sqPresent(item: $model.emailConfirmation) { _ in
            E2EEAutoEmailConfirmationSheet(model: model)
        }
        .alert("Appareils", isPresented: Binding(
            get: { model.confirmationMessage != nil },
            set: { if !$0 { model.confirmationMessage = nil } }
        )) {
            Button("OK") { model.confirmationMessage = nil }
        } message: {
            Text(model.confirmationMessage ?? "")
        }
    }

    /// Passkey (§5.5) : la créer, ou la mettre à jour après une rotation de HK. Ici, toujours
    /// proposée quand c'est possible ; l'invitation de Messages, elle, ne revient pas après « Plus tard ».
    @ViewBuilder
    private var passkeySection: some View {
        switch model.passkeyOffer {
        case .none:
            EmptyView()
        case .create, .update, .updateTomorrow:
            let creating = model.passkeyOffer == .create
            Section {
                Button {
                    Task { await model.protectWithPasskey() }
                } label: {
                    Group {
                        if creating {
                            Label("Retrouver mes messages partout", systemImage: "person.badge.key")
                        } else {
                            Label("Mettre à jour ma passkey", systemImage: "person.badge.key")
                        }
                    }
                    .frame(minHeight: 44)
                    // Désactivée jusqu'à demain : grisée, pas en noir comme un texte actif.
                    .foregroundStyle(model.passkeyOffer == .updateTomorrow ? AnyShapeStyle(SQColor.labelSecondary) : AnyShapeStyle(.tint))
                }
                .disabled(model.isActing || model.passkeyOffer == .updateTomorrow)
                .accessibilityIdentifier("e2eeAuto.devices.passkey")
            } footer: {
                Group {
                    if creating {
                        Text("Avec une passkey, tes anciens messages s’ouvrent sur tes autres appareils, même sur Android ou dans un navigateur, sans passer par un autre appareil.")
                    } else if model.passkeyOffer == .updateTomorrow {
                        Text("Ta clé d’historique a changé. Réessaie demain : cet appareil a été ajouté il y a moins de 24 h.")
                    } else {
                        Text("Ta clé d’historique a changé : mets à jour la passkey pour qu’elle ouvre aussi tes nouveaux messages.")
                    }
                }
                .foregroundStyle(SQColor.labelSecondary)
            }
        }
    }

    /// Mode renforcé (§6, temps 1) : affiché seulement si le journal vérifié dit `STRICT`,
    /// pour en sortir. Il n'y a plus d'interrupteur pour y entrer.
    private var strictModeSection: some View {
        Section {
            Button {
                Task { await model.leaveStrict() }
            } label: {
                Label("Désactiver le mode renforcé", systemImage: "lock.open")
                    .frame(minHeight: 44)
            }
            .disabled(!model.canLeaveStrict || model.isActing)
            .accessibilityIdentifier("e2eeAuto.devices.strictMode")
        } header: {
            Text("Mode renforcé")
                .foregroundStyle(SQColor.labelSecondary)
        } footer: {
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text("Le mode renforcé disparaît. Une fois désactivé, un appareil où tu te connectes reçoit tes messages tout de suite. Le désactiver n’active aucun appareil en attente.")
                if let hours = model.hoursBeforeRevokingOthers {
                    Text("Disponible sur cet appareil dans \(hours) h.")
                }
            }
            .foregroundStyle(SQColor.labelSecondary)
        }
    }

    @ViewBuilder
    private var devicesSection: some View {
        if !model.rows.isEmpty {
            Section {
                ForEach(model.rows) { row in
                    deviceRow(row)
                }
            } header: {
                Text("Appareils")
                    .foregroundStyle(SQColor.labelSecondary)
            } footer: {
                Group {
                    if model.revokesOthersByEmail {
                        Text("Cet appareil a été ajouté il y a moins de 24 h : pour retirer un autre appareil, un code sera envoyé à ton adresse e-mail.")
                    } else {
                        Text("Touche un appareil pour voir son empreinte et vérifier que c’est bien lui.")
                    }
                }
                .foregroundStyle(SQColor.labelSecondary)
            }
        }
    }

    @ViewBuilder
    private func deviceRow(_ row: E2EEAutoDevicesViewModel.Row) -> some View {
        // Aux tailles d'accessibilité, la corbeille passe sous la ligne pour laisser au nom toute la largeur.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.sm))
            : AnyLayout(HStackLayout(alignment: .top, spacing: SQSpace.md))
        layout {
            Button { detailRow = row } label: { rowSummary(row) }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Affiche l’empreinte de l’appareil"))
            if !row.isCurrent, row.status != .revoked, model.canRevokeOthers || model.revokesOthersByEmail {
                Button(role: .destructive) {
                    rowToRevoke = row
                } label: {
                    if dynamicTypeSize.isAccessibilitySize {
                        Label("Retirer cet appareil", systemImage: "trash")
                            .foregroundStyle(SQColor.dangerInk)
                            .frame(minHeight: 44)
                    } else {
                        Image(systemName: "trash")
                            .foregroundStyle(SQColor.dangerInk)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                }
                .accessibilityLabel(String(localized: "Retirer \(Self.deviceName(row))"))
                .disabled(model.isActing)
            }
        }
        .padding(.vertical, 4)
    }

    private func rowSummary(_ row: E2EEAutoDevicesViewModel.Row) -> some View {
        HStack(alignment: .top, spacing: SQSpace.md) {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: platformIcon(row.platform))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(row.status == .revoked ? SQColor.labelSecondary : SQColor.brandRed)
                    .frame(width: 40, height: 40)
                    .background(SQColor.accentSoft, in: RoundedRectangle(cornerRadius: SQRadius.sm, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
                // Aux grandes tailles de texte, la pastille passe sous le nom plutôt que de se couper.
                titleBlock(row)
                if let status = statusText(row) {
                    Text(status)
                        .font(SQFont.body(12, .bold, relativeTo: .caption))
                        .foregroundStyle(row.status == .revoked ? SQColor.labelSecondary : SQColor.warning)
                }
                Text(Self.addedText(row))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                if let activity = Self.activityText(row) {
                    Text(activity)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(SQColor.labelSecondary)
                .frame(minHeight: 40)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// L'empreinte courte (§7) : la seule donnée de la ligne qu'un serveur ne peut pas inventer.
    private func detailSheet(_ row: E2EEAutoDevicesViewModel.Row) -> some View {
        NavigationStack {
            List {
                Section {
                    rowSummaryHeader(row)
                }
                if !row.shortFingerprint.isEmpty {
                    Section {
                        Text(row.shortFingerprint.joined(separator: " "))
                            .font(.system(.title3, design: .monospaced, weight: .semibold))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel(String(localized: "Empreinte \(row.shortFingerprint.joined(separator: ", "))"))
                    } header: {
                        Text("Empreinte")
                            .foregroundStyle(SQColor.labelSecondary)
                    } footer: {
                        Group {
                            if row.isCurrent {
                                Text("C’est l’empreinte de cet appareil. Tes autres appareils affichent la même pour lui dans Réglages > Appareils.")
                            } else {
                                Text("Elle vient de la clé de l’appareil, inscrite au journal signé. Ouvre Réglages > Appareils sur l’appareil en question : s’il affiche la même empreinte pour « Cet appareil », c’est bien lui.")
                            }
                        }
                        .foregroundStyle(SQColor.labelSecondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background { SQPageSurface().ignoresSafeArea() }
            .navigationTitle(Self.deviceName(row))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { detailRow = nil }
                }
            }
        }
        .tint(SQColor.brandRed)
        // Aux tailles d'accessibilité, la demi-feuille cacherait l'empreinte.
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
    }

    private func rowSummaryHeader(_ row: E2EEAutoDevicesViewModel.Row) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            titleBlock(row)
            if let status = statusText(row) {
                Text(status)
                    .font(SQFont.body(12, .bold, relativeTo: .caption))
                    .foregroundStyle(row.status == .revoked ? SQColor.labelSecondary : SQColor.warning)
            }
            Text(Self.addedText(row))
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
            if let activity = Self.activityText(row) {
                Text(activity)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func titleBlock(_ row: E2EEAutoDevicesViewModel.Row) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) { title(row, stacked: true) }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack { title(row) }
                VStack(alignment: .leading, spacing: 4) { title(row, stacked: true) }
            }
        }
    }

    @ViewBuilder
    private func title(_ row: E2EEAutoDevicesViewModel.Row, stacked: Bool = false) -> some View {
        Text(Self.deviceName(row))
            .font(SQType.heading)
        if row.isCurrent {
            // En ligne, la pastille ne se coupe pas ; sous le nom, elle rétrécit un peu plutôt que de se couper.
            Text("Cet appareil")
                .font(SQFont.body(12, .bold, relativeTo: .caption2))
                .lineLimit(1)
                .minimumScaleFactor(stacked ? 0.8 : 1)
                .fixedSize(horizontal: !stacked, vertical: true)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(SQColor.accentSoft, in: Capsule())
        }
    }

    private func platformIcon(_ platform: E2EEAutoLog.Platform) -> String {
        switch platform {
        case .android: return "apps.iphone"
        case .web: return "globe"
        case .ios: return "iphone"
        }
    }

    /// Le libellé servi s'il y en a un, sinon la plateforme du journal.
    static func deviceName(_ row: E2EEAutoDevicesViewModel.Row) -> String {
        row.label ?? platformName(row)
    }

    static func platformName(_ row: E2EEAutoDevicesViewModel.Row) -> String {
        switch row.platform {
        case .android: return "Android"
        case .web: return String(localized: "Navigateur web")
        case .ios where row.isCurrent: return E2EEAutoEnrollmentContract.label(isPad: UIDevice.current.userInterfaceIdiom == .pad)
        case .ios: return String(localized: "iPhone ou iPad")
        }
    }

    private func statusText(_ row: E2EEAutoDevicesViewModel.Row) -> String? {
        switch row.status {
        case .active: return nil
        case .pending: return String(localized: "En attente d’activation")
        case .revoked:
            switch row.revokeReason {
            case .notMe?, .emailNotMe?: return String(localized: "Retiré : « Ce n’est pas moi »")
            case .inactive?: return String(localized: "Retiré après 45 jours sans activité")
            case .admin?: return String(localized: "Retiré par l’équipe SignalQuest")
            case .v2Revoke?: return String(localized: "Retiré depuis un appareil du compte")
            case .identityReset?: return String(localized: "Retiré par une réinitialisation")
            default: return String(localized: "Retiré")
            }
        }
    }

    static func addedText(_ row: E2EEAutoDevicesViewModel.Row) -> String {
        let added = Self.date(row.addedAtMs)
        if let revokedAtMs = row.revokedAtMs {
            return String(localized: "Ajouté le \(added) · retiré le \(Self.date(revokedAtMs))")
        }
        return String(localized: "Ajouté le \(added)")
    }

    /// Dernière requête signée, arrondie à la minute par le serveur ; ni pour cet
    /// appareil, ni pour un appareil retiré.
    static func activityText(_ row: E2EEAutoDevicesViewModel.Row, now: Date = Date()) -> String? {
        guard !row.isCurrent, row.status != .revoked, let ms = row.lastSeenAtMs else { return nil }
        let seen = Date(timeIntervalSince1970: TimeInterval(ms) / 1_000)
        guard now.timeIntervalSince(seen) >= 60 else { return String(localized: "Actif à l’instant") }
        let formatter = RelativeDateTimeFormatter()
        // `.abbreviated` donne « -2 j » en français : `.short` donne « il y a 2 j ».
        formatter.unitsStyle = .short
        return String(localized: "Actif \(formatter.localizedString(for: seen, relativeTo: now))")
    }

    private static func date(_ ms: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(ms) / 1_000).sqFormatted(date: .medium)
    }
}

/// Banc visuel (simulateur Debug) : un compte de démonstration, sans réseau.
/// `--qa-auto-devices`, `--qa-auto-devices-recent` (garde des 24 h),
/// `--qa-auto-devices-refused` (journal refusé), `--qa-auto-devices-unlabeled` (sans libellés),
/// `--qa-auto-devices-passkey` (création proposée), `--qa-auto-devices-passkey-update` (passkey périmée),
/// `--qa-auto-devices-strict` (compte encore en mode renforcé).
struct E2EEAutoDevicesQAScreen: View {
    #if DEBUG && targetEnvironment(simulator)
    static func model() -> E2EEAutoDevicesViewModel {
        let userId = "user_alice_qa_01J7ABCD2345", ownId = "ios_device_qa_own_0000001"
        let hour: Int64 = 3_600_000
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        func device(
            _ id: String, _ platform: E2EEAutoLog.Platform, seed: UInt8, addedAgo: Int64,
            status: E2EEAutoLog.DeviceStatus = .active, revokedAgo: Int64? = nil, reason: E2EEAutoLog.RevokeReason? = nil
        ) -> E2EEAutoLog.DeviceState {
            let signing = (try? P256.Signing.PrivateKey(rawRepresentation: Data(repeating: seed, count: 32)))?
                .publicKey.x963Representation.base64EncodedString() ?? ""
            return E2EEAutoLog.DeviceState(
                deviceId: id, platform: platform, identityKeyB64: signing, signingKeyB64: signing, keyVersion: 1, status: status,
                addedAtMs: now - addedAgo, activatedAtMs: status == .pending ? nil : now - addedAgo, addEntryHash: E2EEAutoLog.digest(id),
                identityKeys: [], revokeReason: reason, revokeSeq: reason == nil ? nil : 9, revokedAtMs: revokedAgo.map { now - $0 }
            )
        }
        var account = E2EEAutoLog.AccountState(userId: userId, accountSaltB64: Data(count: 16).base64EncodedString())
        let recent = AppEnvironment.hasQAFlag("auto-devices-recent")
        for state in [
            device(ownId, .ios, seed: 0x11, addedAgo: recent ? 5 * hour : 40 * 24 * hour),
            device("android_device_qa_00000002", .android, seed: 0x22, addedAgo: 12 * 24 * hour),
            device("web_device_qa_000000000003", .web, seed: 0x33, addedAgo: 3 * 24 * hour),
            device("web_device_qa_000000000004", .web, seed: 0x44, addedAgo: 9 * 24 * hour, status: .revoked, revokedAgo: 2 * 24 * hour, reason: .notMe),
        ] { account.devices[state.deviceId] = state }
        // Alerte « Nouvelle clé d'historique », cas T4 : signataire déjà retiré sans annuler sa HK.
        if AppEnvironment.hasQAFlag("auto-history-key-alert-t4") {
            let removed = device("web_device_qa_000000000005", .web, seed: 0x55, addedAgo: 6 * 24 * hour, status: .revoked,
                                 revokedAgo: 24 * hour, reason: .user)
            account.devices[removed.deviceId] = removed
        }
        // `--qa-auto-devices-strict` : compte resté en mode renforcé, la sortie seule (§6, temps 1).
        if AppEnvironment.hasQAFlag("auto-devices-strict") { account.mode = .strict }
        let refused = AppEnvironment.hasQAFlag("auto-devices-refused")
        // Libellés servis (révision 12) ; `--qa-auto-devices-unlabeled` : lecture en échec.
        let labels: [String: E2EEAutoDeviceLabels.Display] = [
            ownId: .init(label: "iPhone 17", lastSeenAtMs: now),
            "android_device_qa_00000002": .init(label: "Pixel 8", lastSeenAtMs: now - 2 * hour),
            "web_device_qa_000000000003": .init(label: "Safari sur macOS", lastSeenAtMs: now - 3 * 24 * hour),
            "web_device_qa_000000000004": .init(label: "Chrome sur Windows", lastSeenAtMs: now - 3 * 24 * hour),
        ]
        let unlabeled = AppEnvironment.hasQAFlag("auto-devices-unlabeled")
        return E2EEAutoDevicesViewModel(dependencies: .init(
            ownDeviceId: { ownId },
            readOwnAccount: { refused ? .refused : .verified(account) },
            revoke: { _, _ in recent ? .tooRecent : .revoked(ownDevice: false) },
            requestConfirmation: {
                .sent(.init(confirmationId: "qa_confirmation_00000001", expiresAtMs: now + 600_000,
                            totpRequired: AppEnvironment.hasQAFlag("auto-devices-totp"), emailHint: "a•••@e•••.fr"))
            },
            verifyConfirmation: { _, code, secondFactor in
                code == "000000" || (secondFactor?.backupCode).map({ $0 != "QA000-00000" }) == true
                    ? .codeInvalid(attemptsLeft: 4) : .token(String(repeating: "A", count: 43))
            },
            revokeConfirmed: { _, _, _ in .revoked(ownDevice: false) },
            readLabels: { unlabeled ? nil : labels },
            passkeyOffer: {
                if AppEnvironment.hasQAFlag("auto-devices-passkey-update") {
                    return recent ? .updateTomorrow : .update(credentialIds: ["AQID"])
                }
                return AppEnvironment.hasQAFlag("auto-devices-passkey") ? .create : .none
            }
        ))
    }
    #endif

    var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        NavigationStack {
            E2EEAutoDevicesView(model: Self.model())
        }
        #else
        EmptyView()
        #endif
    }
}

// MARK: - Confirmation par e-mail (révision 21)

/// Appareil inscrit depuis moins de 24 h : le retrait d'un autre appareil passe
/// par un code envoyé à l'adresse du compte (et, si la 2FA est active, le code de
/// l'application ou un code de secours). Un code ne retire qu'un appareil.
struct E2EEAutoEmailConfirmationSheet: View {
    @ObservedObject var model: E2EEAutoDevicesViewModel
    @State private var code = ""
    @State private var totpCode = ""
    @State private var backupCode = ""
    @State private var usesBackupCode = false
    @FocusState private var focused: Field?

    private enum Field { case code, totp, backup }

    private var secondFactor: TwoFactorProof { usesBackupCode ? .backup(backupCode) : .app(totpCode) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: SQSpace.lg) {
                    if let pending = model.emailConfirmation {
                        Text("Cet appareil a été ajouté il y a moins de 24 h. Pour retirer \(E2EEAutoDevicesView.deviceName(pending.row)), saisis le code reçu par e-mail.")
                            .font(SQType.body)
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                        if let request = pending.request {
                            form(request, message: pending.message)
                        } else if pending.message == nil {
                            HStack(spacing: SQSpace.sm) {
                                SQSpinner()
                                Text("Envoi du code…")
                                    .font(SQType.body)
                                    .foregroundStyle(SQColor.labelSecondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                        if pending.request == nil, let message = pending.message {
                            errorLabel(message)
                            GradientButton("Envoyer un nouveau code", isBusy: model.isActing) {
                                Task { await model.requestEmailCode() }
                            }
                            .disabled(model.isActing)
                            .accessibilityIdentifier("e2eeAuto.emailConfirmation.resend")
                        }
                    }
                }
                .padding(.horizontal, SQSpace.xl)
                .padding(.vertical, SQSpace.lg)
                .sqReadableWidth()
            }
            .background { SQPageSurface().ignoresSafeArea() }
            .navigationTitle("Confirmer par e-mail")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { model.cancelEmailConfirmation() }
                        .disabled(model.isActing)
                }
            }
        }
        .interactiveDismissDisabled(model.isActing)
    }

    @ViewBuilder
    private func form(_ request: E2EEAutoRevokeConfirmationContract.Request, message: String?) -> some View {
        Text("Code envoyé à \(request.emailHint).")
            .font(SQType.caption)
            .foregroundStyle(SQColor.labelSecondary)
            .fixedSize(horizontal: false, vertical: true)
        codeField(String(localized: "Code reçu par e-mail"), text: $code, field: .code)
            .textContentType(.oneTimeCode)
            .accessibilityIdentifier("e2eeAuto.emailConfirmation.code")
        if request.totpRequired {
            if usesBackupCode {
                backupCodeField
            } else {
                codeField(String(localized: "Code de ton application d’authentification"), text: $totpCode, field: .totp)
                    .accessibilityIdentifier("e2eeAuto.emailConfirmation.totp")
            }
            Button {
                usesBackupCode.toggle()
                totpCode = ""
                backupCode = ""
                focused = usesBackupCode ? .backup : .totp
            } label: {
                Text(usesBackupCode ? LocalizedStringKey("Utiliser le code de l’application")
                     : LocalizedStringKey("Utiliser un code de secours"))
                    .font(SQType.caption(.bold))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(model.isActing)
            .accessibilityIdentifier("e2eeAuto.emailConfirmation.switch")
        }
        if let message {
            errorLabel(message)
        }
        GradientButton("Retirer l’appareil", isBusy: model.isActing, style: .destructiveFill) {
            focused = nil
            Task { await model.submitEmailCode(code, secondFactor: request.totpRequired ? secondFactor : nil) }
        }
        .disabled(model.isActing || code.count != 6
                  || (request.totpRequired && !E2EEAutoRevokeConfirmationContract.isReady(secondFactor)))
        .accessibilityIdentifier("e2eeAuto.emailConfirmation.submit")
        Button("Envoyer un nouveau code") {
            code = ""
            totpCode = ""
            backupCode = ""
            Task { await model.requestEmailCode() }
        }
        .font(SQType.body)
        .foregroundStyle(SQColor.accentInk)
        .frame(minHeight: 44)
        .disabled(model.isActing)
        Text("Un code ne retire qu’un appareil.")
            .font(SQType.caption)
            .foregroundStyle(SQColor.labelSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Code de secours (contrat 2FA r3, §8) : tel que tapé, casse et tirets compris.
    private var backupCodeField: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Text("Code de secours")
                .font(SQType.heading)
                .foregroundStyle(SQColor.label)
            TextField("Code de secours", text: $backupCode,
                      prompt: Text(verbatim: "XXXXX-XXXXX").foregroundColor(SQColor.labelSecondary))
                .keyboardType(.asciiCapable)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.characters)
                .font(SQFont.body(24, .semibold))
                .multilineTextAlignment(.center)
                .textFieldStyle(SQTextFieldStyle())
                .focused($focused, equals: .backup)
                .accessibilityLabel("Code de secours")
                .disabled(model.isActing)
                .privacySensitive()
                .accessibilityIdentifier("e2eeAuto.emailConfirmation.backup")
                .onChangeCompat(of: backupCode) { _, value in
                    let bounded = String(value.prefix(TwoFactorBackupCodes.inputMax))
                    if value != bounded { backupCode = bounded }
                }
        }
    }

    private func errorLabel(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(SQType.body)
            .foregroundStyle(SQColor.dangerInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func codeField(_ title: String, text: Binding<String>, field: Field) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Text(verbatim: title)
                .font(SQType.heading)
                .foregroundStyle(SQColor.label)
            TextField(title, text: text, prompt: SQFormPrompt.text("123 456"))
                .keyboardType(.numberPad)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .font(SQFont.body(24, .semibold))
                .multilineTextAlignment(.center)
                .textFieldStyle(SQTextFieldStyle())
                .focused($focused, equals: field)
                .accessibilityLabel(Text(verbatim: title))
                .disabled(model.isActing)
                .privacySensitive()
                .onChangeCompat(of: text.wrappedValue) { _, value in
                    let filtered = String(value.unicodeScalars.filter { (48...57).contains($0.value) }.prefix(6).map(Character.init))
                    if value != filtered { text.wrappedValue = filtered }
                }
        }
    }
}
