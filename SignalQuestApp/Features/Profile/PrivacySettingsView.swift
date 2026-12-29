import SwiftUI

/// Écran « Confidentialité » : permet à l'utilisateur d'exercer son contrôle et
/// son droit d'opposition (RGPD art. 7.3 / 21) sur la visibilité de ses contenus
/// et les interactions le concernant.
struct PrivacySettingsView: View {
    @StateObject private var model: PrivacySettingsViewModel
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var session: AuthSessionViewModel
    /// Feuille de divulgation présentée quand l'utilisateur ACTIVE lui-même le
    /// partage de position (PRIV-LOC-CONSENT-01) : on explique ce que les amis
    /// verront avant que l'activation ne soit informée puis confirmée.
    @State private var showLiveShareDisclosure = false
    /// « Activer le partage » touché : la fermeture de la feuille n'annule pas.
    @State private var liveShareConsented = false
    /// Partages activés à l'instant sur cet appareil : l'enregistrement les confirme.
    @State private var sharesTurnedOn: Set<FriendsShare> = []
    @State private var zoneEditor: PrivacyZoneEditorRoute?
    /// L32 : « Liens publics », poussée depuis sa ligne ; la liste n'est lue qu'à l'ouverture.
    @State private var showsPublicLinks = false
    @EnvironmentObject private var unitsStore: SQUnitsStore
    /// Propre à l'appareil, sans compte : jamais grisé avec les réglages du serveur.
    @ObservedObject private var crashConsent = CrashReportingConsentStore.shared

    init(service: PrivacyServicing) {
        _model = StateObject(wrappedValue: PrivacySettingsViewModel(service: service))
    }

    var body: some View {
        Form {
            SQListPageTitle {
                SQPageTitle(title: "Confidentialité",
                            subtitle: Text("Ce que tes amis et la communauté voient de toi."))
            }

            if model.isLoadingPrivacy && !model.loaded {
                Section { ProgressView("Chargement des partages…") }.listRowBackground(SQColor.surface)
            }
            // En tête (PRIVACY-DPV v1) : le réglage lu avec les autres, seulement si
            // le serveur le sert.
            DefaultPostVisibilitySettingsSection(store: services.defaultPostVisibility)
                .disabled(!model.isSessionCurrent)
            if let error = model.privacyError {
                Section {
                    loadError(error, hasPrevious: model.loaded) { await model.loadPrivacy() }
                } header: {
                    Text("Partages").sqKicker()
                }
                .listRowBackground(SQColor.dangerSoft)
            }
            Section {
                // Binding manuel : le setter n'est appelé que sur une action
                // utilisateur, jamais par `apply()` (qui écrit la @Published
                // directement au chargement) — on n'ouvre donc la divulgation que
                // sur une activation VOLONTAIRE (PRIV-LOC-CONSENT-01).
                Toggle(isOn: Binding(
                    get: { model.shareLiveLocationWithFriends },
                    set: { isOn in
                        // Activer passe d'abord par la divulgation : rien n'est
                        // enregistré avant « Activer le partage », même si un
                        // autre envoi est en cours.
                        model.liveShareAwaitingConsent = isOn
                        model.shareLiveLocationWithFriends = isOn
                        if isOn { showLiveShareDisclosure = true } else { commitPrivacy() }
                    }
                )) {
                    SQSettingsRowLabel("Ma position en direct", systemImage: "location")
                }
                FriendsShareHereRow(service: services.livePresence, share: .location, isOn: model.sharesLiveLocation)
                if model.shareLiveLocationWithFriends {
                    SQSettingsMenuRow("Quand partager", systemImage: "clock", selection: $model.liveShareMode,
                                      valueLabel: model.liveShareMode.label) {
                        ForEach(LiveShareMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                }
                Toggle(isOn: Binding(
                    get: { model.shareRadioDataWithFriends },
                    set: { isOn in
                        if isOn { sharesTurnedOn.insert(.radio) } else { sharesTurnedOn.remove(.radio) }
                        model.shareRadioDataWithFriends = isOn
                        commitPrivacy()
                    }
                )) {
                    SQSettingsRowLabel("Mes données radio", systemImage: "antenna.radiowaves.left.and.right")
                }
                FriendsShareHereRow(service: services.livePresence, share: .radio, isOn: model.shareRadioDataWithFriends)
                Toggle(isOn: committing($model.shareSessionsWithFriends)) {
                    SQSettingsRowLabel("Mes sessions", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                }
                Toggle(isOn: committing($model.sharePhotosOnFriendMap)) {
                    SQSettingsRowLabel("Mes photos sur la carte", systemImage: "photo")
                }
            } header: {
                Text("Carte des amis").sqKicker()
            } footer: {
                Text(model.shareLiveLocationWithFriends
                     ? model.liveShareMode.detail
                     : String(localized: "Ces partages sont désactivés par défaut. Désactiver un partage retire aussi ce qui était déjà publié en direct."))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
            .tint(SQColor.brandRed)
            .listRowBackground(SQColor.surface)
            .disabled(!model.loaded || model.isLoadingPrivacy || !model.isSessionCurrent)

            if let error = model.preferencesError {
                Section {
                    loadError(error, hasPrevious: model.preferencesLoaded) { await model.loadPreferences() }
                } header: {
                    Text("Préférences du compte").sqKicker()
                }
                .listRowBackground(SQColor.dangerSoft)
            }
            if model.isLoadingPreferences && !model.preferencesLoaded {
                Section { ProgressView("Chargement des préférences…") }.listRowBackground(SQColor.surface)
            }

            // ── Profil public ────────────────────────────────────────────────
            Section {
                Toggle(isOn: Binding(
                    get: { model.preferences.showHandleOnLeaderboard },
                    set: { value in Task { await model.setShowHandleOnLeaderboard(value) } }
                )) {
                    SQSettingsRowLabel("Afficher mon nom d’utilisateur", systemImage: "trophy",
                                       subtitle: String(localized: "Au lieu de ton nom affiché dans les classements"))
                }
                .accessibilityHint("Les classements sont publics. Ce réglage y remplace ton nom affiché par ton nom d’utilisateur, sans te retirer du classement.")
                .disabled(!model.preferencesLoaded || model.isLoadingPreferences || model.isSavingPreferences || !model.isSessionCurrent)
                SQSettingsMenuRow("Dernière activité visible", systemImage: "clock",
                                  selection: committing($model.lastSeenVisibility),
                                  valueLabel: model.lastSeenVisibility == .friends
                                      ? String(localized: "À mes amis") : String(localized: "À personne")) {
                    Text("À mes amis").tag(LastSeenVisibility.friends)
                    Text("À personne").tag(LastSeenVisibility.none)
                }
                .disabled(!model.loaded || model.isLoadingPrivacy || !model.isSessionCurrent)
                SQSettingsMenuRow("Qui peut m’écrire", systemImage: "bubble.left",
                                  selection: committing($model.messageRequestPolicy),
                                  valueLabel: messagePolicyLabel) {
                    Text("Tout le monde").tag(MessageRequestPolicy.everyone)
                    Text("Mes amis uniquement").tag(MessageRequestPolicy.friendsOnly)
                    Text("Personne").tag(MessageRequestPolicy.noOne)
                }
                .accessibilityHint("Ce réglage contrôle les nouvelles demandes de conversation. Les conversations existantes restent accessibles.")
                .disabled(!model.loaded || model.isLoadingPrivacy || !model.isSessionCurrent)
                // Proposé seulement quand le serveur renvoie le réglage : sans lui,
                // l'enregistrement échouerait à coup sûr.
                if model.supportsHideFollowLists {
                    Toggle(isOn: committing($model.hideFollowLists)) {
                        SQSettingsRowLabel("Masquer mes listes", systemImage: "eye.slash",
                                           subtitle: String(localized: "Personne d’autre ne voit qui te suit ni qui tu suis. Tes compteurs restent visibles."))
                    }
                    .accessibilityIdentifier("privacy.hideFollowLists")
                    .disabled(!model.loaded || model.isLoadingPrivacy || !model.isSessionCurrent)
                }
            } header: {
                Text("Profil public").sqKicker()
            }
            .tint(SQColor.brandRed)
            .listRowBackground(SQColor.surface)

            Section {
                // Le statut a son propre chargement et son « Réessayer » : la
                // désactivation de la section le grisait et le rendait inopérant.
                PresencePreferenceControls(service: services.livePresence)
                    .disabled(!model.isSessionCurrent)
            } header: {
                Text("Présence").sqKicker()
            }
            .tint(SQColor.brandRed)
            .listRowBackground(SQColor.surface)

            // ── Zones privées ────────────────────────────────────────────────
            //
            // DEUX natures, et il faut les séparer. Les zones DÉCLARÉES (domicile,
            // travail) sont celles qu'on a posées soi-même et qu'on vient régler
            // ici. Les zones AUTO-DÉTECTÉES sont les hypothèses du système
            // d'apprentissage : mesuré sur un compte réel, 72 sur 73 — les lister
            // à plat noyait la seule qui compte et repoussait les réglages
            // suivants hors de portée du défilement.
            Section {
                if model.isLoadingZones { ProgressView("Chargement des zones…") }
                if let error = model.zonesError {
                    loadError(error, hasPrevious: model.zonesLoaded, retryID: "privacy.zone.retry") {
                        await model.loadZones()
                    }
                }
                if let error = model.zoneMutationError {
                    Text(error).font(SQType.caption).foregroundStyle(SQColor.dangerInk)
                }
                if model.zonesLoaded && model.declaredZones.isEmpty && model.detectedZones.isEmpty {
                    Text("Aucune zone privée enregistrée. Ajoute un lieu à protéger.")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                } else if model.zonesLoaded {
                    ForEach(model.declaredZones) { zone in
                        zoneRow(zone)
                    }
                    if !model.detectedZones.isEmpty {
                        DisclosureGroup {
                            ForEach(model.detectedZones) { zone in
                                zoneRow(zone)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(model.detectedZones.count) lieu détecté automatiquement")
                                    .font(SQFont.body(15, .medium))
                                    .foregroundStyle(SQColor.label)
                                Text(model.hiddenDetectedCount == 0
                                     ? "Aucun n'est masqué"
                                     : "\(model.hiddenDetectedCount) masqué sur la carte")
                                    .font(SQType.caption)
                                    .foregroundStyle(SQColor.labelSecondary)
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Zones privées").sqKicker()
                    Spacer(minLength: SQSpace.sm)
                    Button {
                        zoneEditor = PrivacyZoneEditorRoute(zone: nil)
                    } label: {
                        Text("Ajouter")
                            .font(SQType.caption(.bold))
                            .foregroundStyle(SQColor.accentInk)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .textCase(nil)
                    .accessibilityLabel("Créer une zone privée")
                    .accessibilityIdentifier("privacy.zone.create")
                    .disabled(!model.zonesLoaded || model.isLoadingZones || model.zoneBusyId != nil || !model.isSessionCurrent)
                }
            } footer: {
                Text("Les nouveaux speedtests sont protégés lorsqu’une zone est active et que son masquage est activé. Touche un lieu pour modifier son nom, sa position ou son rayon.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
            .tint(SQColor.brandRed)
            .listRowBackground(SQColor.surface)

            Section {
                SQSettingsRowLabel("Positions publiques exactes", systemImage: "location.fill")
            } header: {
                Text("Mesures publiques").sqKicker()
            } footer: {
                Text("Lorsqu’une mesure est publiée, sa position disponible est exacte. Les zones privées actives peuvent protéger tes nouveaux speedtests.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
            .listRowBackground(SQColor.surface)

            // L32 : les liens que tout le monde peut ouvrir sans compte (sessions, speedtests du
            // navigateur, box Sentinelle), à copier ou couper.
            Section {
                Button { showsPublicLinks = true } label: {
                    SQSettingsRowLabel("Liens publics", systemImage: "link",
                                       subtitle: String(localized: "Ce que tout le monde peut ouvrir sans compte"),
                                       showsChevron: true)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("privacy.publicLinks")
                .disabled(!model.isSessionCurrent)
            }
            .listRowBackground(SQColor.surface)

            if crashConsent.isAvailable {
                Section {
                    Toggle(isOn: Binding(
                        get: { crashConsent.choice == .granted },
                        set: { crashConsent.choose($0 ? .granted : .denied) }
                    )) {
                        SQSettingsRowLabel("Rapports de plantage", systemImage: "ladybug")
                    }
                    .accessibilityIdentifier("privacy.crashReports")
                } header: {
                    Text("Amélioration de l’app").sqKicker()
                } footer: {
                    Text("Plantages, blocages et erreurs techniques, avec la version de l’app et le modèle de l’appareil, pour corriger les problèmes. Jamais tes messages ni ta position. Les désactiver supprime les rapports pas encore envoyés.")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                }
                .tint(SQColor.brandRed)
                .listRowBackground(SQColor.surface)
            }

            if let error = model.errorMessage {
                Section { Text(error).foregroundStyle(SQColor.dangerInk) }
                    .listRowBackground(SQColor.dangerSoft)
            }
        }
        .sqPageListMargins()
        .scrollContentBackground(.hidden)
        .sqReadableWidth()
        .signalQuestBackground()
        .navigationTitle("Confidentialité")
        .sqPageBar(title: "Confidentialité", backIdentifier: "privacy.back")
        .task {
            // Le modèle propage l'unité au reste de l'app via ce miroir.
            model.unitsStore = unitsStore
            await model.load()
        }
        .sqRefreshable { await model.load() }
        .onChangeCompat(of: session.state) { _, _ in
            model.sessionDidChange()
            if !model.isSessionCurrent { zoneEditor = nil; showLiveShareDisclosure = false; showsPublicLinks = false }
        }
        .onChangeCompat(of: model.liveShareMode) { _, newMode in
            guard model.isSessionCurrent else { return }
            services.livePresence.setMode(newMode)
        }
        .sqPresent(isPresented: $showLiveShareDisclosure, onDismiss: {
            // Fermée sans « Activer le partage » (glissée vers le bas) : rien
            // n'est partagé, l'interrupteur revient à « non ».
            model.liveShareAwaitingConsent = false
            if !liveShareConsented { model.shareLiveLocationWithFriends = false }
            liveShareConsented = false
        }) {
            LiveLocationDisclosureSheet(
                onConfirm: {
                    liveShareConsented = true
                    model.liveShareAwaitingConsent = false
                    sharesTurnedOn.insert(.location)
                    commitPrivacy()
                },
                // Annulation explicite : on revient à l'état désactivé pour que
                // rien ne soit partagé sans un consentement éclairé.
                onCancel: {
                    model.liveShareAwaitingConsent = false
                    model.shareLiveLocationWithFriends = false
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .navigationDestination(isPresented: $showsPublicLinks) {
            PublicLinksView(service: PublicLinksService(api: services.api))
        }
        .sqPresent(item: $zoneEditor) { route in
            PrivacyZoneEditorView(model: model, zone: route.zone, location: services.location)
        }
    }

    private var messagePolicyLabel: String {
        switch model.messageRequestPolicy {
        case .everyone: String(localized: "Tout le monde")
        case .friendsOnly: String(localized: "Mes amis uniquement")
        case .noOne: String(localized: "Personne")
        }
    }

    @ViewBuilder
    private func zoneRow(_ zone: PrivacyZone) -> some View {
        HStack(spacing: SQSpace.md) {
            Button { zoneEditor = PrivacyZoneEditorRoute(zone: zone) } label: {
                HStack(spacing: SQSpace.md) {
                    ProfileMenuIcon(systemImage: zone.typeIcon, tint: SQColor.labelSecondary, fill: SQColor.surfaceMuted)
                    VStack(alignment: .leading, spacing: SQSpace.xxs) {
                        Text(zone.name)
                            .font(SQFont.body(16, .semibold, relativeTo: .body))
                            .foregroundStyle(SQColor.label)
                            .lineLimit(2)
                        Text([zone.typeLabel == zone.name ? "" : zone.typeLabel, zone.summary]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Modifier cette zone")
            .accessibilityIdentifier("privacy.zone.row.\(zone.id)")
            if model.zoneBusyId == zone.id {
                SQSpinner()
            } else {
                Toggle("", isOn: Binding(
                    get: { zone.isActive && zone.hideSpeedtestsOnMap },
                    set: { hidden in Task { await model.setZoneHidden(zone, hidden: hidden) } }
                ))
                // Interrupteur seul : un style maison ne voit pas `.labelsHidden()`.
                .toggleStyle(SQToggleStyle(showsLabel: false))
                .accessibilityLabel(Text("Protection de \(zone.name)"))
            }
        }
        .disabled(model.isLoadingZones || model.zoneBusyId != nil || !model.isSessionCurrent)
        .accessibilityElement(children: .contain)
    }

    /// Binding qui enregistre au geste (TRX-03). Un chargement écrit la
    /// @Published directement et ne déclenche donc aucun envoi.
    private func committing<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        Binding(
            get: { binding.wrappedValue },
            set: { value in
                binding.wrappedValue = value
                commitPrivacy()
            }
        )
    }

    private func commitPrivacy() {
        let owner = services.api.credentials.snapshot().sessionID
        Task {
            // Ne propager au diffuseur QUE si l'enregistrement serveur a réussi
            // (PRIV-SAVE-UNCOND-05).
            guard await model.autoSave(), model.isSessionCurrent,
                  services.api.credentials.snapshot().sessionID == owner else { return }
            services.livePresence.applySharingSettings(
                shareLocation: model.sharesLiveLocation,
                shareRadio: model.shareRadioDataWithFriends,
                expectedSessionID: owner,
                confirming: sharesTurnedOn
            )
            sharesTurnedOn = []
        }
    }

    private func loadError(_ error: String, hasPrevious: Bool, retryID: String? = nil,
                           retry: @escaping @MainActor () async -> Void) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text(error).font(SQType.caption).foregroundStyle(SQColor.dangerInk)
            if hasPrevious {
                Text("Dernier état connu conservé.").font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
            }
            if let retryID {
                Button("Réessayer") { Task { await retry() } }
                    .accessibilityIdentifier(retryID)
            } else {
                Button("Réessayer") { Task { await retry() } }
            }
        }
    }
}

/// Audience par défaut des nouveaux posts : la valeur, et une feuille pour la
/// changer avec la case « Appliquer aussi… » (§7).
private struct DefaultPostVisibilitySettingsSection: View {
    @ObservedObject var store: DefaultPostVisibilityStore
    @State private var editing: DefaultPostVisibility?

    var body: some View {
        if let state = store.state() {
            Section {
                Button { editing = state.value } label: {
                    SQSettingsRowLabel("Audience par défaut", systemImage: state.value.icon,
                                       value: state.value.label, showsChevron: true)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Audience par défaut")
                .accessibilityValue(Text(verbatim: state.value.label))
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("privacy.defaultPostVisibility")
            } header: {
                Text("Publications").sqKicker()
            } footer: {
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    Text(verbatim: DefaultPostVisibilityText.text("note.privateZone"))
                    Text(verbatim: DefaultPostVisibilityText.text("note.existingKept"))
                }
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
            }
            .listRowBackground(SQColor.surface)
            .sqPresent(item: $editing) { current in
                DefaultPostVisibilitySheet(mode: .settings(current: current))
            }
        }
    }
}

private struct PresencePreferenceControls: View {
    @ObservedObject var service: LivePresenceService
    @State private var isRetrying = false
    @State private var draftCustomStatus = ""
    @FocusState private var customStatusFocused: Bool

    private func commitCustomStatus() {
        guard service.presenceLoaded,
              LivePresenceService.normalizedCustomStatus(draftCustomStatus) != service.customStatus else { return }
        service.setPresence(status: service.status, customStatus: draftCustomStatus)
    }

    var body: some View {
        if service.presenceLoaded {
        SQSettingsMenuRow(
            "Mon statut", systemImage: "person.crop.circle",
            selection: Binding(
                get: { service.status },
                set: { service.setPresence(status: $0, customStatus: service.customStatus) }
            ),
            valueLabel: service.status.label
        ) {
            ForEach(
                [SocialPresenceStatus.online, .away, .dnd, .invisible],
                id: \.self
            ) { status in
                Text(status.label).tag(status)
            }
        }
        // Texte tapé gardé tel quel : le service rogne les espaces à l'enregistrement,
        // donc relire sa valeur effacerait l'espace saisi entre deux mots.
        TextField("Statut personnalisé (facultatif)", text: $draftCustomStatus)
            .textInputAutocapitalization(.sentences)
            .focused($customStatusFocused)
            .submitLabel(.done)
            .onSubmit { commitCustomStatus() }
            .onChange(of: draftCustomStatus) { value in
                let clamped = value.sqPrefix(utf16: LivePresenceService.customStatusMaxLength)
                if clamped != value { draftCustomStatus = clamped }
            }
            .onChange(of: customStatusFocused) { focused in
                if !focused { commitCustomStatus() }
            }
            .onChange(of: service.customStatus) { value in
                if !customStatusFocused { draftCustomStatus = value ?? "" }
            }
            .onAppear { draftCustomStatus = service.customStatus ?? "" }
            .onDisappear { commitCustomStatus() }
        } else {
            Text("Le statut de présence n’est pas encore chargé.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
            Button {
                guard !isRetrying else { return }
                isRetrying = true
                Task {
                    await service.refreshSharingSettings()
                    isRetrying = false
                }
            } label: {
                HStack {
                    Text("Réessayer")
                    if isRetrying { SQSpinner() }
                }
            }
            .disabled(isRetrying)
        }
    }
}

/// Divulgation de transparence présentée au moment où l'utilisateur active le
/// partage de position en direct. Décrit fidèlement ce que `LivePresenceService`
/// publie réellement (position + cap, cadence ~15-20 s accélérée quand un ami
/// regarde, expiration au TTL serveur ~3 min, réservé aux amis). Aucun claim
/// d'arrière-plan/app fermée — le partage suit le mode choisi juste en dessous.
private struct LiveLocationDisclosureSheet: View {
    var onConfirm: () -> Void
    var onCancel: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: SQSpace.xl + 2) {
                    VStack(alignment: .leading, spacing: SQSpace.sm) {
                        Image(systemName: "location.fill.viewfinder")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(SQColor.ink2)
                        Text("Partager ta position en direct")
                            .font(SQType.title)
                            .sqHeader()
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Voici ce que tes amis verront une fois ce partage activé.")
                            .font(SQType.body)
                            .foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: SQSpace.lg) {
                        disclosureRow(
                            icon: "mappin.and.ellipse",
                            title: "Ta position et ton cap",
                            detail: "Tes amis voient ta position en direct et la direction dans laquelle tu te déplaces, sur la carte des amis."
                        )
                        disclosureRow(
                            icon: "clock.arrow.circlepath",
                            title: "Actualisée en temps réel",
                            detail: "Environ toutes les 15 à 20 s, et plus souvent quand un ami regarde ta position."
                        )
                        disclosureRow(
                            icon: "timer",
                            title: "Elle expire toute seule",
                            detail: "Ta position disparaît automatiquement après environ 3 min sans mise à jour, et dès que tu coupes le partage."
                        )
                        disclosureRow(
                            icon: "person.2.fill",
                            title: "Tes amis uniquement",
                            detail: "Seuls tes amis y ont accès. Le partage suit le mode que tu choisis juste en dessous."
                        )
                    }
                }
                .padding(SQSpace.xxl)
            }

            VStack(spacing: SQSpace.sm2) {
                GradientButton("Activer le partage", style: .accent) {
                    onConfirm()
                    dismiss()
                }
                Button {
                    onCancel()
                    dismiss()
                } label: {
                    Text("Annuler")
                        .font(SQType.button)
                        .foregroundStyle(SQColor.labelSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, SQSpace.md)
                }
            }
            .padding(.horizontal, SQSpace.xxl)
            .padding(.top, SQSpace.sm)
            .padding(.bottom, SQSpace.xl)
        }
        .signalQuestBackground()
    }

    private func disclosureRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: SQSpace.md) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(SQColor.ink2)
                .frame(width: 30, height: 30)
                .background(
                    SQColor.chip,
                    in: RoundedRectangle(cornerRadius: SQRadius.sm, style: .continuous)
                )
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                Text(LocalizedStringKey(title))
                    .font(SQType.subhead)
                    .foregroundStyle(SQColor.label)
                Text(LocalizedStringKey(detail))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

}

/// Sous un partage activé sur le compte mais pas confirmé ici : rien ne part de cet appareil, et le membre peut l'autoriser.
private struct FriendsShareHereRow: View {
    @ObservedObject var service: LivePresenceService
    let share: FriendsShare
    let isOn: Bool

    var body: some View {
        if isOn, service.unconfirmedShares.contains(share) {
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text("Rien n’est envoyé depuis cet appareil.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                Button("Partager depuis cet appareil") {
                    Haptics.selection()
                    service.answerFriendsShares([share], share: true)
                }
                .font(SQType.body(.semibold))
                .foregroundStyle(SQColor.accentInk)
                .frame(minHeight: 44, alignment: .leading)
                .accessibilityIdentifier("privacy.shareHere.\(share.rawValue)")
            }
        }
    }
}

/// Partage avec les amis activé ailleurs : une question, une fois, sur cet appareil. Fermée sans réponse, elle
/// revient au lancement suivant ; d'ici là, rien ne part.
struct FriendsShareQuestion: ViewModifier {
    @ObservedObject var service: LivePresenceService
    let canAsk: Bool
    @State private var asked: Set<FriendsShare> = []
    @State private var isPresented = false

    private var isWaiting: Bool { canAsk && !service.hasAskedFriendsShares && !service.sharesToAsk.isEmpty }

    static func title(_ shares: Set<FriendsShare>) -> String {
        switch (shares.contains(.location), shares.contains(.radio)) {
        case (true, true): return String(localized: "Partager ta position et tes données radio avec tes amis depuis cet appareil ?")
        case (false, true): return String(localized: "Partager tes données radio avec tes amis depuis cet appareil ?")
        default: return String(localized: "Partager ta position avec tes amis depuis cet appareil ?")
        }
    }

    static func message(_ shares: Set<FriendsShare>) -> String {
        let text = String(localized: "Le partage en direct est activé sur ton compte, mais tu ne l’as pas confirmé ici. Rien n’est envoyé depuis cet appareil. Tu peux changer d’avis dans les Réglages.")
        guard shares.contains(.radio) else { return text }
        return text + "\n\n" + String(localized: "Les données radio montrent ton réseau et l’antenne que tu utilises, ce qui te situe à peu près.")
    }

    func body(content: Content) -> some View {
        content
            .onChangeCompat(of: isWaiting) { _, waiting in if waiting { ask() } }
            .onAppear { if isWaiting { ask() } }
            .sqConfirmation(Self.title(asked), isPresented: $isPresented, cancelTitle: "Plus tard") {
                SQAction("Partager") { service.answerFriendsShares(asked, share: true) }
                SQAction("Pas sur cet appareil") { service.answerFriendsShares(asked, share: false) }
            } message: {
                Text(Self.message(asked))
            }
    }

    private func ask() {
        asked = service.sharesToAsk
        service.hasAskedFriendsShares = true
        isPresented = true
    }
}
