import SwiftUI

/// Liste des rappels de la conversation (messages que l'utilisateur a demandé à
/// se faire rappeler), avec suppression. Affiche le message rappelé et l'échéance.
struct RemindersView: View {
    let conversation: MessageConversation
    let service: MessagesServicing
    let e2ee: E2EEServicing?
    /// Nom de la conversation, sous le titre.
    var subtitle: String? = nil
    /// Conversation chiffrée v2 : les rappels sont ceux de cet appareil, et leur texte vient du
    /// fil déjà ouvert.
    var deviceText: ((String) -> String?)? = nil

    @State private var items: [MessageReminder] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var decrypted: [String: String] = [:]
    /// Rappel dont la suppression attend confirmation (irréversible).
    @State private var deletionTarget: MessageReminder?

    private var isE2EE: Bool { conversation.e2eeEnabled == true }
    /// On masque les rappels déjà rejetés / déclenchés pour ne montrer que les actifs.
    private var activeItems: [MessageReminder] {
        items.filter { ($0.status ?? "active").lowercased() == "active" }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                SQPageTitle(title: "Rappels", subtitle: subtitle.map { Text(LocalizedStringKey($0)) })
                if isLoading && items.isEmpty {
                    SQSpinner().frame(maxWidth: .infinity, minHeight: 200)
                } else if let errorMessage, items.isEmpty {
                    ErrorStateView(title: "Indisponible", message: errorMessage) {
                        Task { await load() }
                    }
                } else if activeItems.isEmpty {
                    EmptyStateView(
                        title: "Aucun rappel",
                        message: "Ajoute un rappel depuis le menu contextuel d'un message.",
                        systemImage: "bell.badge"
                    )
                } else {
                    // Une seule carte, une ligne par rappel.
                    VStack(spacing: 0) {
                        ForEach(activeItems) { item in
                            if item.id != activeItems.first?.id { Divider().padding(.leading, 64) }
                            row(item)
                        }
                    }
                    .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                }
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.top, SQSpace.sm)
            .padding(.bottom, SQSpace.xxl)
            .sqReadableWidth()
        }
        // Échec d'une suppression sur une liste remplie : dit près de la liste.
        .actionErrorBar(items.isEmpty ? nil : errorMessage)
        .navigationTitle("Rappels")
        .sqPageBar(title: "Rappels", backIdentifier: "reminders.back")
        .signalQuestBackground()
        .sqConfirmation(
            "Supprimer ce rappel ?",
            isPresented: Binding(get: { deletionTarget != nil }, set: { if !$0 { deletionTarget = nil } }),
            presenting: deletionTarget
        ) { item in
            SQAction("Supprimer le rappel", role: .destructive) {
                deletionTarget = nil
                Task { await delete(item) }
            }
        } message: { _ in
            Text("Tu ne seras plus rappelé de ce message.")
        }
        .task { await load() }
    }

    private func row(_ item: MessageReminder) -> some View {
        HStack(alignment: .top, spacing: SQSpace.sm2) {
            SQIconPastille(systemImage: "bell.fill", size: 36, font: .system(size: 14, weight: .medium))
            VStack(alignment: .leading, spacing: SQSpace.xs2) {
                if let date = item.remindAt {
                    Text(date.sqFormatted(date: .medium))
                        .font(SQType.callout(.bold))
                        .foregroundStyle(SQColor.label)
                }
                if let reason = item.reason, !reason.isEmpty {
                    Text(reason)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                }
                Text(content(for: item))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .lineLimit(3)
            }
            // Regroupe date + motif + contenu en un seul élément VoiceOver (A11Y-1).
            .accessibilityElement(children: .combine)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                deletionTarget = item
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(SQColor.chipInk)
                    .frame(width: 28, height: 28)
                    .sqGlassFill(SQColor.chip, in: Circle(), interactive: false)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(deleteAccessibilityLabel(for: item))
        }
        .padding(.leading, SQSpace.md)
        .padding(.trailing, SQSpace.xs)
        .padding(.vertical, SQSpace.sm2)
    }

    /// « Supprimer le rappel du 12 oct. 14:40 » : la date distingue les boutons les uns des autres.
    private func deleteAccessibilityLabel(for item: MessageReminder) -> String {
        guard let date = item.remindAt else { return String(localized: "Supprimer le rappel") }
        let when = date.sqFormatted(date: .medium)
        return String(localized: "Supprimer le rappel du \(when)")
    }

    private func content(for item: MessageReminder) -> String {
        if let deviceText {
            return item.messageId.flatMap(deviceText) ?? String(localized: "🔒 Message chiffré")
        }
        guard let message = item.message else { return String(localized: "Message") }
        if message.deletedAt != nil { return String(localized: "Message supprimé") }
        if message.isEncrypted { return decrypted[message.id] ?? String(localized: "🔒 Message chiffré") }
        let value = message.content ?? ""
        return value.isEmpty ? String(localized: "Pièce jointe") : value
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        if deviceText != nil {
            items = PushOwnerScope.current.map {
                MessageReminderNotifications.upcoming(conversationId: conversation.id, owner: $0).map(MessageReminder.init)
            } ?? []
            return
        }
        do {
            items = try await service.reminders(conversationId: conversation.id)
            errorMessage = nil
            // Un rappel supprimé ailleurs ne doit plus sonner ici (MSG-3).
            await MessageReminderNotifications.cancelMissing(
                conversationId: conversation.id, keeping: Set(activeItems.map(\.id))
            )
            await decryptAll()
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    private func decryptAll() async {
        guard isE2EE, let e2ee else { return }
        for item in items {
            guard let message = item.message, message.isEncrypted, decrypted[message.id] == nil else { continue }
            decrypted[message.id] = try? await e2ee.decryptText(conversationId: conversation.id, message: message)
        }
    }

    private func delete(_ target: MessageReminder) async {
        errorMessage = nil
        do {
            if deviceText != nil {
                // Posé avant le passage au chiffrement : le serveur le connaît peut-être encore.
                if !MessageReminderNotifications.isDeviceOnly(target.id) {
                    try? await service.deleteReminder(conversationId: conversation.id, reminderId: target.id)
                }
            } else {
                try await service.deleteReminder(conversationId: conversation.id, reminderId: target.id)
            }
            items.removeAll { $0.id == target.id }
            await MessageReminderNotifications.cancel(reminderId: target.id)
            Haptics.success()
        } catch {
            errorMessage = error.userFacingMessage
            Haptics.error()
        }
    }
}
