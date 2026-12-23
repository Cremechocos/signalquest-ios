import SwiftUI

/// Qui suit cette box.
///
/// La carte se tait quand personne ne suit ET que le partage est inactif : une
/// carte vide sur une box jamais partagée n'apprend rien. Mais si des abonnés
/// subsistent après la coupure du lien, elle reste — sans quoi on croirait avoir
/// tout révoqué en désactivant le partage.
struct SentinelleFollowersCard: View {
    let target: SentinelleTarget
    let service: SentinelleServicing

    @State private var followers: [SentinelleFollower]?
    @State private var busy: String?
    @State private var shared: Bool?
    @State private var expiresAt: String?
    /// La fin du lien a été relue ou changée ici : « sans limite » (nil) l'emporte alors sur la liste.
    @State private var expiryKnown = false
    @State private var slug: String?
    @State private var sharing = false
    @State private var copied = false
    /// La liste n'a pas pu être lue : on le dit plutôt que d'affirmer
    /// « personne ».
    @State private var loadFailure: String?
    /// Échec d'un partage ou d'un retrait, dit dans la carte.
    @State private var actionFailure: String?
    /// Abonné dont le retrait attend une confirmation.
    @State private var followerToRevoke: SentinelleFollower?
    /// L32 : « Gérer mes liens publics », poussée depuis la carte.
    @State private var showsPublicLinks = false
    @EnvironmentObject private var services: AppServices

    var body: some View {
        // Tant que la liste n'est pas arrivée, on n'affiche RIEN plutôt qu'une
        // carte qui annoncerait « personne » avant d'avoir regardé.
        if let followers {
            let active = followers.filter(\.isActive)
            let past = followers.filter { !$0.isActive }
            card(active: active, past: past)
        } else if let loadFailure {
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text("La liste des abonnés n’a pas pu être chargée.")
                    .font(SQFont.body(13))
                    .foregroundStyle(SQColor.label)
                Text(loadFailure)
                    .font(SQFont.body(12))
                    .foregroundStyle(SQColor.labelSecondary)
                Button("Réessayer") { self.loadFailure = nil }
                    .font(SQFont.body(14, .semibold))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(SQSpace.md)
            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        } else {
            Color.clear.frame(height: 0).task { await load() }
        }
    }

    @ViewBuilder
    private func card(active: [SentinelleFollower], past: [SentinelleFollower]) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            sharingControls

            if let actionFailure {
                Label(actionFailure, systemImage: "exclamationmark.triangle.fill")
                    .font(SQFont.body(12))
                    .foregroundStyle(SQColor.dangerInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !active.isEmpty || !past.isEmpty || isShared {
                Divider().padding(.vertical, SQSpace.xs)
                Text("Qui suit cette connexion")
                .font(SQFont.display(16, .bold))
                .foregroundStyle(SQColor.label)

            Text("Ils voient son état et ses coupures. Ni son adresse, ni le chemin réseau — dont le dernier maillon est justement ta box.")
                .font(SQFont.body(12))
                .foregroundStyle(SQColor.labelSecondary)

            if active.isEmpty {
                Text(isShared
                     ? String(localized: "Personne pour l’instant. Partage le lien pour qu’un proche puisse suivre.")
                     : String(localized: "Personne. Le partage est désactivé."))
                    .font(SQFont.body(13))
                    .foregroundStyle(SQColor.label)
                    .padding(.top, SQSpace.xs)
            } else {
                ForEach(active) { follower in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(follower.name ?? String(localized: "Compte sans nom"))
                                .font(SQFont.body(14, .medium))
                                .foregroundStyle(SQColor.label)
                            Text("depuis le \(shortDate(follower.since))")
                                .font(SQFont.body(12))
                                .foregroundStyle(SQColor.labelSecondary)
                        }
                        Spacer()
                        Button {
                            followerToRevoke = follower
                        } label: {
                            Text(busy == follower.userId ? String(localized: "Retrait…") : String(localized: "Retirer"))
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .font(SQFont.body(13, .medium))
                        .tint(SQColor.brandRed)
                        .disabled(busy == follower.userId)
                    }
                    .padding(.vertical, 2)
                }
            }

            }

            if !past.isEmpty {
                Text(past.count == 1
                     ? String(localized: "Un accès a été retiré par le passé.")
                     : String(localized: "\(past.count) accès ont été retirés par le passé."))
                    .font(SQFont.body(12))
                    .foregroundStyle(SQColor.labelSecondary)
                    .padding(.top, SQSpace.xs)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SQSpace.md)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        .sqConfirmation(
            "Retirer cet abonné ?",
            isPresented: Binding(
                get: { followerToRevoke != nil },
                set: { if !$0 { followerToRevoke = nil } }
            ),
            presenting: followerToRevoke
        ) { follower in
            SQAction("Retirer", role: .destructive) {
                Task { await revoke(follower.userId) }
            }
        } message: { _ in
            Text("Il ne verra plus l’état de cette connexion.")
        }
    }

    private var isShared: Bool { shared ?? (target.isPublic == true) }

    @ViewBuilder
    private var sharingControls: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Toggle(isOn: Binding(
                get: { isShared },
                set: { value in Task { await setSharing(.init(isPublic: value)) } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isShared ? String(localized: "Lien de partage actif") : String(localized: "Partage désactivé"))
                        .font(SQFont.body(14, .medium))
                        .foregroundStyle(SQColor.label)
                    Text(isShared
                         ? String(localized: "Qui a le lien et un compte peut suivre cette connexion.")
                         : String(localized: "Personne ne peut suivre cette connexion."))
                        .font(SQFont.body(12))
                        .foregroundStyle(SQColor.labelSecondary)
                }
            }
            .disabled(sharing)
            .tint(SQColor.brandRed)

            // Le lien lui-même, visible et partageable. L'activer sans pouvoir
            // le récupérer ne sert à rien — et le copier en silence à
            // l'activation ne se voit pas.
            if isShared, let url = shareURL {
                HStack(spacing: SQSpace.sm) {
                    Text(url.absoluteString)
                        .font(SQFont.body(12))
                        .monospaced()
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(SQColor.labelSecondary)

                    Spacer(minLength: 0)

                    Button {
                        UIPasteboard.general.string = url.absoluteString
                        copied = true
                        Haptics.light()
                    } label: {
                        Label(copied ? String(localized: "Copié") : String(localized: "Copier"), systemImage: copied ? "checkmark" : "doc.on.doc")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .tint(SQColor.labelSecondary)

                    // Feuille de partage native : c'est par elle qu'on envoie
                    // vraiment un lien, pas par le presse-papier.
                    ShareLink(item: url) {
                        Label("Partager", systemImage: "square.and.arrow.up")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .tint(SQColor.brandRed)
                }
                .padding(.top, SQSpace.xs)
            }

            // La durée ne se règle QUE si le lien est actif : la proposer avant
            // reviendrait à fixer l'échéance de quelque chose qui n'existe pas.
            if isShared {
                Text("Durée du lien")
                    .font(SQFont.body(12))
                    .foregroundStyle(SQColor.labelSecondary)
                    .padding(.top, SQSpace.xs)

                // Rien n'est surligné quand l'échéance servie est illisible : « sans limite »
                // se lit seulement quand le serveur n'en envoie aucune.
                MapSegmented(selection: Binding<SentinelleShareDuration?>(
                    get: { SentinelleShareDuration.current(for: currentExpiry) },
                    set: { option in
                        guard let option else { return }
                        Task { @MainActor in await setSharing(.init(publicExpiresInHours: .some(option.hours))) }
                    }
                ), options: SentinelleShareDuration.allCases.map { (Optional($0), $0.label) },
                   identifier: "sentinelle.share.duration")
                .disabled(sharing)

                // La date de fin se lit : les trois durées sont des repères, l'échéance fait foi.
                if let end = currentExpiry, let date = SignalFormatters.date(end, includingTime: true) {
                    Text("expire le \(date)")
                        .font(SQFont.body(12))
                        .foregroundStyle(SQColor.labelSecondary)
                }
            }

            // L32 : tous les liens ouverts sans compte, cette box comprise, au même endroit.
            Button("Gérer mes liens publics") { showsPublicLinks = true }
                .font(SQFont.body(14, .semibold))
                .foregroundStyle(SQColor.accentInk)
                .frame(minHeight: 44)
                .accessibilityIdentifier("sentinelle.manageLinks")
        }
        .navigationDestination(isPresented: $showsPublicLinks) {
            PublicLinksView(service: PublicLinksService(api: services.api))
                // Un lien coupé là-bas : la carte relit l'état du partage au retour.
                .onDisappear { Task { await reloadSharing() } }
        }
    }

    private var currentExpiry: String? { expiryKnown ? expiresAt : target.publicExpiresAt }

    private var shareURL: URL? {
        guard let value = slug ?? target.publicSlug else { return nil }
        return AppConfig.current.appBaseURL.appendingPathComponent("sentinelle/p/\(value)")
    }

    /// Relit le partage de la box, sans rien écrire.
    private func reloadSharing() async {
        guard let updated = try? await service.detail(targetId: target.id).target else { return }
        shared = updated.isPublic
        expiresAt = updated.publicExpiresAt
        expiryKnown = true
        slug = updated.publicSlug
        copied = false
    }

    private func setSharing(_ changes: SentinelleSharingPatch) async {
        sharing = true
        defer { sharing = false }
        // On relit ce que le serveur a écrit plutôt que de supposer : c'est lui
        // qui crée le lien, et afficher un partage actif sans lien serait faux.
        actionFailure = nil
        do {
            let updated = try await service.setSharing(targetId: target.id, changes: changes)
            shared = updated.isPublic
            expiresAt = updated.publicExpiresAt
            expiryKnown = true
            slug = updated.publicSlug
            // Le lien change à chaque réactivation : un « Copié » hérité du
            // précédent laisserait croire qu'on tient le bon.
            copied = false
        } catch {
            actionFailure = error.userFacingMessage
        }
    }

    private func load() async {
        do {
            followers = try await service.followers(targetId: target.id).followers
        } catch {
            guard !error.isCancellation else { return }
            loadFailure = error.userFacingMessage
        }
    }

    private func revoke(_ userId: String) async {
        busy = userId
        defer { busy = nil }
        // On relit après coup : c'est le serveur qui décide, et supposer la
        // révocation réussie afficherait un accès retiré qui ne l'est pas.
        actionFailure = nil
        do {
            try await service.revokeFollower(targetId: target.id, followerId: userId)
        } catch {
            actionFailure = error.userFacingMessage
        }
        await load()
    }

    private func shortDate(_ iso: String) -> String {
        // Le lecteur commun accepte aussi les fractions de seconde (« .000Z »).
        SignalFormatters.date(iso) ?? iso
    }
}
