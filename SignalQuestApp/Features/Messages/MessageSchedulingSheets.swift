import SwiftUI
import UserNotifications

/// Feuille de programmation d'un envoi : saisie du texte (pré-rempli avec le
/// brouillon) + date future. En conversation chiffrée automatiquement, le texte
/// part en enveloppe v3 programmée ; une conversation encore v1 n'en reçoit plus.
struct ScheduleMessageSheet: View {
    let conversation: MessageConversation
    let service: MessagesServicing
    let initialText: String
    /// Message auquel on répondait : l'envoi programmé garde la citation.
    let replyToId: String?
    /// « À Léa Martin » sous le titre.
    let subtitle: String?
    let onScheduled: () -> Void
    /// Conversation chiffrée automatiquement : enveloppe v3 programmée (E2EE-AUTO §7.8 F).
    var usesV2 = false

    @EnvironmentObject private var services: AppServices
    @Environment(\.dismiss) private var dismiss

    @State private var text: String
    @State private var sendAt = Date().addingTimeInterval(3600)
    @State private var isBusy = false
    @State private var errorMessage: String?

    init(
        conversation: MessageConversation,
        service: MessagesServicing,
        initialText: String,
        replyToId: String? = nil,
        subtitle: String? = nil,
        usesV2: Bool = false,
        onScheduled: @escaping () -> Void
    ) {
        self.usesV2 = usesV2
        self.conversation = conversation
        self.service = service
        self.initialText = initialText
        self.replyToId = replyToId
        self.subtitle = subtitle
        self.onScheduled = onScheduled
        _text = State(initialValue: initialText)
    }

    private var canSchedule: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && sendAt > Date()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(SQType.callout)
                        .foregroundStyle(SQColor.labelSecondary)
                }

                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    Text("Message")
                        .sqKicker()
                        .padding(.leading, SQSpace.xs)
                    TextField("Message à envoyer", text: $text, axis: .vertical)
                        .lineLimit(2...5)
                        .sqHaloField()
                }

                SendTimePicker(label: "Envoyer le", date: $sendAt)

                if let errorMessage {
                    Text(errorMessage)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.dangerInk)
                }

                GradientButton("Programmer l'envoi", systemImage: "clock", isBusy: isBusy) {
                    Task { await schedule() }
                }
                .disabled(!canSchedule || isBusy)
            }
            .padding(SQSpace.lg)
        }
        .scrollDismissesKeyboard(.interactively)
        .sqSheetBar("Programmer l'envoi", closeIdentifier: "schedule.cancel", closeLabel: "Annuler")
        .sqSheet(background: SQColor.bg)
    }

    private func schedule() async {
        guard canSchedule else { return }
        isBusy = true
        defer { isBusy = false }
        if usesV2 {
            let result = await services.e2eeV2Messaging.schedule(
                .init(body: .text(text.trimmingCharacters(in: .whitespacesAndNewlines)), replyToRef: replyToId, mentions: [], ttlSeconds: 0),
                sendAt: sendAt, conversationId: conversation.id, isGroup: conversation.isGroup,
                participantIds: conversation.participants.map(\.userId)
            )
            if let failure = EncryptedConversationSurfaces.scheduleFailureMessage(result) {
                errorMessage = failure
                Haptics.error()
                return
            }
            Haptics.success()
            onScheduled()
            dismiss()
            return
        }
        do {
            _ = try await service.createScheduledMessage(
                sendAt: sendAt,
                text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                in: conversation,
                replyToId: replyToId
            )
            Haptics.success()
            onScheduled()
            dismiss()
        } catch {
            errorMessage = error.userFacingMessage
            Haptics.error()
        }
    }
}

/// Feuille d'ajout d'un rappel sur un message : motif optionnel + échéance.
struct AddReminderSheet: View {
    let conversation: MessageConversation
    let message: MessageItem
    let service: MessagesServicing
    /// « Dans Équipe terrain » sous le titre.
    var subtitle: String? = nil
    /// Conversation chiffrée v2 : le rappel reste sur cet appareil, sans passer par le serveur.
    var staysOnDevice = false
    let onAdded: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var reason = ""
    @State private var remindAt = Date().addingTimeInterval(3600)
    @State private var isBusy = false
    @State private var errorMessage: String?
    /// Autorisation d'iOS à notifier : sans elle, le rappel est enregistré mais ne sonne pas.
    @State private var authorization: UNAuthorizationStatus?
    /// Rappel posé sans notifications : la feuille reste le temps de le dire.
    @State private var isAddedSilently = false

    private var canAdd: Bool { remindAt > Date() }
    private var notificationsAreOff: Bool { authorization == .denied }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(SQType.callout)
                        .foregroundStyle(SQColor.labelSecondary)
                }

                // Le motif partirait en clair : pas de champ en conversation
                // chiffrée (E2E-05).
                if staysOnDevice {
                    Label("Ce rappel reste sur cet appareil. La notification ne montre pas le message.", systemImage: "lock.fill")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if conversation.e2eeEnabled == true {
                    Label("En conversation chiffrée, un rappel n’a pas de motif : il serait stocké en clair sur nos serveurs.", systemImage: "lock.fill")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: SQSpace.sm) {
                        Text("Motif (optionnel)")
                            .sqKicker()
                            .padding(.leading, SQSpace.xs)
                        TextField("Pourquoi ce rappel ?", text: $reason, axis: .vertical)
                            .lineLimit(1...3)
                            .sqHaloField()
                    }
                }

                SendTimePicker(label: "Me rappeler le", date: $remindAt)

                if notificationsAreOff {
                    VStack(alignment: .leading, spacing: SQSpace.sm) {
                        Label {
                            Text(isAddedSilently
                                ? LocalizedStringKey("Rappel enregistré, mais les notifications sont coupées : il ne sonnera pas.")
                                : LocalizedStringKey("Les notifications sont coupées pour SignalQuest : ce rappel ne sonnera pas."))
                        } icon: {
                            Image(systemName: "bell.slash")
                        }
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        Button("Ouvrir les réglages de l’iPhone") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                        }
                        .font(SQType.callout(.semibold))
                        .foregroundStyle(SQColor.accentInk)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("reminder.openSettings")
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.dangerInk)
                }

                if isAddedSilently {
                    GradientButton("Terminé", systemImage: "checkmark") { dismiss() }
                } else {
                    GradientButton("Ajouter le rappel", systemImage: "bell", isBusy: isBusy) {
                        Task { await add() }
                    }
                    .disabled(!canAdd || isBusy)
                }
            }
            .padding(SQSpace.lg)
        }
        .task { authorization = await MessageReminderNotifications.authorizationStatus() }
        .scrollDismissesKeyboard(.interactively)
        .sqSheetBar("Nouveau rappel", closeIdentifier: "reminder.cancel", closeLabel: isAddedSilently ? "Fermer" : "Annuler")
        .sqSheet(background: SQColor.bg)
    }

    private func add() async {
        guard canAdd else { return }
        isBusy = true
        defer { isBusy = false }
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let reminderId: String
            var fireDate = remindAt
            if staysOnDevice {
                reminderId = MessageReminderNotifications.makeDeviceOnlyId()
            } else {
                let reminder = try await service.createReminder(
                    conversationId: conversation.id,
                    messageId: message.id,
                    reason: conversation.e2eeEnabled == true || trimmed.isEmpty ? nil : trimmed,
                    remindAt: remindAt
                )
                reminderId = reminder.id
                fireDate = reminder.remindAt ?? remindAt
            }
            // La notification locale : posée même hors ligne, retirée avec le rappel (MSG-3).
            let status = await MessageReminderNotifications.requestAuthorizationIfNeeded()
            authorization = status
            await scheduleNotification(reminderId: reminderId, fireDate: fireDate, reason: trimmed)
            Haptics.success()
            onAdded()
            if MessageReminderNotifications.isAllowed(status) {
                dismiss()
            } else {
                isAddedSilently = true
            }
        } catch {
            errorMessage = error.userFacingMessage
            Haptics.error()
        }
    }
}

extension AddReminderSheet {
    /// Programme la notification locale du rappel qui vient d'être créé.
    fileprivate func scheduleNotification(reminderId: String, fireDate: Date, reason: String) async {
        guard let owner = PushOwnerScope.current else { return }
        let hidesContent = staysOnDevice || conversation.e2eeEnabled == true || conversation.e2eeV2 != nil
            || message.isEncrypted || ProtectedConversationList.contains(conversation.id)
        let title = conversation.displayTitle(excluding: LocalAccountScope.currentUserId)
        let isOwn = message.senderId != nil && message.senderId == LocalAccountScope.currentUserId
        let name = (isOwn ? nil : message.sender?.knownName) ?? (title.isEmpty ? MemberIdentity.someone : title)
        await MessageReminderNotifications.schedule(
            MessageReminderNotifications.Entry(
                reminderId: reminderId,
                ownerScopeId: owner,
                conversationId: conversation.id,
                messageId: message.id,
                fireDate: fireDate,
                name: name,
                reason: hidesContent ? nil : MessageReminderNotifications.preview(reason),
                messageText: hidesContent ? nil : MessageReminderNotifications.preview(message.content),
                hidesContent: hidesContent
            )
        )
    }
}

/// Amène à l'écran la vue qu'elle double, dans le défilement qui la contient, quel qu'il soit. Le
/// calendrier s'ouvre sous la ligne touchée : sur un petit iPhone, il dépassait en bas de la feuille.
private struct ScrollsIntoView: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { Probe() }
    func updateUIView(_ view: UIView, context: Context) {}

    private final class Probe: UIView {
        private var done = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard !done, window != nil, bounds.height > 100 else { return }
            done = true
            // Au tour suivant : la hauteur du contenu tient alors compte du calendrier.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                var parent = superview
                while let view = parent, !(view is UIScrollView) { parent = view.superview }
                guard let scroll = parent as? UIScrollView else { return }
                scroll.scrollRectToVisible(convert(bounds, to: scroll).insetBy(dx: 0, dy: -12),
                                           animated: !UIAccessibility.isReduceMotionEnabled)
            }
        }
    }
}

/// Échéance d'un envoi ou d'un rappel : « Ce soir », « Demain » et « Lundi » en
/// un appui, « Autre… » ouvre le calendrier. Seules les dates à venir sont proposées.
struct SendTimePicker: View {
    let label: LocalizedStringKey
    @Binding var date: Date
    @State private var showsCalendar = false
    /// Échéance « Dans 1 h » : celle des feuilles à l'ouverture, pour qu'un préréglage
    /// soit sélectionné d'emblée plutôt que « Autre… ».
    @State private var inOneHour: Date

    init(label: LocalizedStringKey, date: Binding<Date>) {
        self.label = label
        _date = date
        _inOneHour = State(initialValue: date.wrappedValue)
    }

    private struct Preset: Hashable {
        let title: String
        let date: Date
    }

    private var presets: [Preset] {
        let calendar = Calendar.current
        let now = Date()
        func time(_ date: Date) -> String { date.sqFormatted(date: .none) }
        var list: [Preset] = []
        if inOneHour > now.addingTimeInterval(60) {
            list.append(Preset(title: String(localized: "Dans 1 h"), date: inOneHour))
        }
        if let tonight = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: now), tonight > now.addingTimeInterval(60) {
            list.append(Preset(title: String(localized: "Ce soir \(time(tonight))"), date: tonight))
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow) {
            list.append(Preset(title: String(localized: "Demain \(time(morning))"), date: morning))
        }
        if let monday = calendar.nextDate(after: now, matching: DateComponents(hour: 9, minute: 0, weekday: 2), matchingPolicy: .nextTime) {
            let day = monday.formatted(.dateTime.weekday(.wide)).localizedCapitalized
            list.append(Preset(title: "\(day) \(time(monday))", date: monday))
        }
        return list
    }

    var body: some View {
        let presets = presets
        let matchesPreset = presets.contains { $0.date == date }
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text(label)
                .sqKicker()
                .padding(.leading, SQSpace.xs)
                .accessibilityHidden(true)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: SQSpace.sm) {
                    ForEach(presets, id: \.self) { preset in
                        SQChip(
                            label: preset.title,
                            isSelected: !showsCalendar && preset.date == date,
                            selectedFill: SQColor.label,
                            selectedInk: SQColor.onInk
                        ) {
                            // « Dans 1 h » se recalcule au toucher : il reste une heure devant.
                            if preset.date == inOneHour {
                                inOneHour = Date().addingTimeInterval(3600)
                                date = inOneHour
                            } else {
                                date = preset.date
                            }
                            showsCalendar = false
                        }
                    }
                    SQChip(
                        label: "Autre…",
                        systemImage: "clock",
                        isSelected: showsCalendar || !matchesPreset,
                        selectedFill: SQColor.label,
                        selectedInk: SQColor.onInk
                    ) {
                        showsCalendar = true
                    }
                    .accessibilityIdentifier("sendTime.other")
                }
                .padding(.horizontal, SQSpace.lg)
            }
            // La rangée défile jusqu'aux bords de la feuille : « Autre… » n'est plus rogné.
            .padding(.horizontal, -SQSpace.lg)
            VStack(spacing: 0) {
                // La ligne ouvre et referme le calendrier, comme « Autre… » : elle a l'air de ce qu'elle fait.
                Button {
                    showsCalendar.toggle()
                } label: {
                    HStack(spacing: SQSpace.md) {
                        Text("Date et heure")
                            .font(SQType.body(.semibold))
                            .foregroundStyle(SQColor.label)
                        Spacer(minLength: SQSpace.sm)
                        Text(verbatim: date.sqFirstOfMonth(date.formatted(.dateTime.day().month(.abbreviated).hour().minute())))
                            .font(SQType.subhead(.bold))
                            .foregroundStyle(SQColor.label)
                            .monospacedDigit()
                        Image(systemName: showsCalendar ? "chevron.up" : "chevron.down")
                            .font(SQType.micro(.bold))
                            .foregroundStyle(SQColor.labelSecondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, SQSpace.md)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("sendTime.row")
                if showsCalendar {
                    Divider().padding(.leading, SQSpace.md)
                    // Libellé masqué à l'écran mais lu par VoiceOver : le
                    // sélecteur n'avait pas de nom (SOC-31).
                    DatePicker(label, selection: $date, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.graphical)
                        .labelsHidden()
                        .tint(SQColor.brandRed)
                        .padding(.horizontal, SQSpace.sm)
                        .background(ScrollsIntoView())
                }
            }
            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        }
    }
}

/// Champ Halo des feuilles de la conversation : blanc, coins `lg`.
extension View {
    func sqHaloField() -> some View {
        self
            .font(SQType.body)
            .foregroundStyle(SQColor.label)
            .padding(SQSpace.md)
            .frame(minHeight: 48)
            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }
}
