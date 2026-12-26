import SwiftUI
import PhotosUI
import UIKit
import MapKit
import CoreLocation

@MainActor
final class AntennaDetailViewModel: ObservableObject {
    @Published var details: AntennaDetails?
    @Published var error: String?
    @Published var isUploadingPhoto = false
    @Published var photoUploadMessage: String?

    private let service: AntennasServicing
    /// Fiches déjà lues des opérateurs du support, le temps de la fiche : passer
    /// de l'un à l'autre les montre sans nouvel appel (audit perf, C7). Toute
    /// relecture explicite (photo, vote, relance) les oublie, car elle suit une écriture.
    private var operatorDetails: [String: AntennaDetails] = [:]
    /// Opérateur de la fiche affichée.
    private(set) var detailsOperator: String?
    init(service: AntennasServicing) { self.service = service }

    /// Fiche lue ailleurs dans la feuille (bandes des autres opérateurs).
    func remember(_ details: AntennaDetails, operatorName: String) {
        operatorDetails[operatorName] = details
    }

    /// Ouverture ou changement d'opérateur : la fiche déjà lue s'il y en a une.
    func show(id: String, market: String, operatorName: String, anfrCode: String?) async {
        if let shown = details, let op = detailsOperator { operatorDetails[op] = shown }
        error = nil
        if let known = operatorDetails[operatorName] {
            details = known
            detailsOperator = operatorName
            return
        }
        details = nil
        await fetch(id: id, market: market, operatorName: operatorName, anfrCode: anfrCode)
    }

    func load(id: String, market: String, operatorName: String, anfrCode: String?) async {
        operatorDetails.removeAll()
        await fetch(id: id, market: market, operatorName: operatorName, anfrCode: anfrCode)
    }

    private func fetch(id: String, market: String, operatorName: String, anfrCode: String?) async {
        do {
            let loaded = try await service.details(id: id, market: market, operatorName: operatorName, anfrCode: anfrCode)
            details = loaded
            detailsOperator = operatorName
            operatorDetails[operatorName] = loaded
        } catch {
            // Un chargement remplacé (changement d'opérateur) n'est pas un échec à afficher.
            guard !error.isCancellation else { return }
            self.error = error.userFacingMessage
        }
    }

    /// Photo choisie, avant envoi : l'original, un aperçu réduit et les
    /// visages qu'on y repère (plan 3, vague 1).
    struct PendingPhoto {
        let raw: Data
        let preview: UIImage
        let faces: [CGRect]
    }

    /// Charge la photo choisie et y cherche des visages, sur l'appareil.
    func loadPhotoForUpload(item: PhotosPickerItem) async -> PendingPhoto? {
        isUploadingPhoto = true
        photoUploadMessage = nil
        defer { isUploadingPhoto = false }
        do {
            guard let raw = try await item.loadTransferable(type: Data.self),
                  let preview = ImagePipeline.downsample(data: raw, maxPixel: 1600) else {
                photoUploadMessage = "Image illisible."
                return nil
            }
            return PendingPhoto(raw: raw, preview: preview, faces: await PhotoBlur.detectFaces(in: preview))
        } catch {
            Haptics.error()
            photoUploadMessage = error.userFacingMessage
            return nil
        }
    }

    /// Envoie une photo sur le site via `PhotoService`, puis recharge la fiche.
    /// Le serveur la publie tout de suite (masquée si elle est signalée), mais sert
    /// la fiche depuis un cache de 5 min que l'envoi ne vide pas : la photo s'ajoute
    /// donc ici, en tête, comme sur Android. Les zones floutées sont cuites avant
    /// l'encodage ; l'EXIF vient de l'original.
    func uploadPhoto(
        raw: Data,
        edits: PhotoEdits,
        photos: PhotoServicing,
        siteId: String,
        anfrCode: String?,
        operatorName: String,
        market: String
    ) async {
        isUploadingPhoto = true
        photoUploadMessage = nil
        defer { isUploadingPhoto = false }
        do {
            // Extraction EXIF + recompression hors du main thread (UI non gelée).
            guard let prepared = await Task.detached(priority: .userInitiated, operation: {
                PhotoUploadPreparation.prepare(from: raw, edits: edits)
            }).value else {
                photoUploadMessage = "Image illisible."
                return
            }
            let uploaded = try await photos.uploadPhoto(
                data: prepared.jpeg,
                siteId: siteId,
                market: market.uppercased(),
                description: nil,
                anfrCode: anfrCode,
                operatorName: operatorName == "ALL" ? nil : operatorName,
                exifMetadata: prepared.exifJSON
            )
            Haptics.success()
            photoUploadMessage = "Photo publiée — merci !"
            await load(id: siteId, market: market, operatorName: operatorName, anfrCode: anfrCode)
            details = Self.prependingUploaded(uploaded, to: details)
            if let detailsOperator, let details { operatorDetails[detailsOperator] = details }
        } catch {
            Haptics.error()
            photoUploadMessage = error.userFacingMessage
        }
    }

    /// La photo envoyée en tête de la fiche, sauf si la fiche relue la porte déjà.
    nonisolated static func prependingUploaded(_ photo: Photo, to details: AntennaDetails?) -> AntennaDetails? {
        guard var details, !details.photos.contains(where: { $0.id == photo.id }) else { return details }
        details.photos.insert(AntennaPhotoSummary(uploaded: photo), at: 0)
        // Le compteur de l'onglet vient aussi du cache : il suit la photo ajoutée.
        details.photosCount = details.photosCount.map { $0 + 1 }
        return details
    }

}

struct AntennaDetailSheet: View {
    let site: AntennaSite
    let market: String
    let sightOrigin: AntennaSightOrigin
    /// Marqueur d'origine quand la fiche est ouverte depuis la couche « Sites
    /// ajoutés ». La route de détail sert les deux types de sites, mais elle ne
    /// renvoie ni l'auteur ni la date d'ajout : ils viennent de la tuile.
    let customSite: AndroidCustomSiteMarker?
    /// Demande à la carte de n'afficher que la couverture de ce site. `nil` quand
    /// la fiche est ouverte hors de la carte.
    var onIsolateCoverage: ((AntennaCoverageFocus) -> Void)?
    /// Fermeture du panneau latéral iPad : hors présentation, `dismiss` ne fait rien.
    var onClose: (() -> Void)?
    /// Appelé après un signalement, une voix ou une fermeture de panne réussis : la carte doit
    /// recharger sa région, sinon le marqueur garderait l'état d'avant.
    var onOutageChanged: (() -> Void)?
    /// Opérateur dont on affiche la fiche. Modifiable in-situ pour les sites
    /// partagés (multi-opérateurs) : l'utilisateur passe de l'un à l'autre sans
    /// rouvrir la carte.
    @State private var selectedOperator: String
    @StateObject private var model: AntennaDetailViewModel
    @EnvironmentObject private var services: AppServices
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotionForScroll
    @State private var viewerPhoto: AntennaPhotoSummary?
    @State private var photoPickerItem: PhotosPickerItem?
    /// L'image est conservée quelques instants le temps de choisir sa facette
    /// sur un support mutualisé. Aucun upload ne part avant ce choix.
    @State private var pendingPhotoUploadItem: PhotosPickerItem?
    /// Photo où des visages ont été repérés, en attente de l'éditeur « Flouter ».
    @State private var photoToBlur: BlurRequest?

    private struct BlurRequest: Identifiable {
        let id = UUID()
        let photo: AntennaDetailViewModel.PendingPhoto
        let operatorName: String
    }
    @State private var showPhotoOperatorPicker = false
    @State private var tab: AntennaDetailTab
    private let place: AntennaSheetPlace?
    /// La photo en tête de la fiche est montrée : les boutons épinglés passent en blanc dessus.
    @State private var heroShown = false
    /// Hauteur de la barre « Sa couverture » / « Itinéraire », réservée sous le contenu.
    @State private var bottomBarHeight: CGFloat = 0
    /// Page « Discussion » de l'opérateur affiché, poussée depuis sa ligne de l'Essentiel.
    @State private var showsDiscussion = false
    /// Messages du fil de l'opérateur ; `nil` tant qu'il n'est pas lu, ou si la lecture a échoué.
    @State private var discussionCount: Int?
    /// Le message notifié ouvre la discussion une seule fois, pas à chaque retour sur la fiche.
    @State private var openedFocusedThread = false
    /// Position du titre sous la barre épinglée (lot 1e). Gardé en `@State` et observé par la
    /// barre seule : la fiche entière ne se redessine pas quand la barre se condense.
    @State private var headerBarState = SQPageBarState()
    /// Bandes des AUTRES opérateurs d'un support partagé, lues dans leur propre fiche :
    /// la tuile de la carte ne les attribue pas toujours (« Bandes non publiées » alors
    /// que la fiche de l'opérateur les a, retour d'Alexandre du 11/11).
    @State private var otherOperatorSystems: [String: [String]] = [:]
    @State private var loadingOtherOperators: Set<String> = []
    /// N° ARCEP des autres opérateurs, lus dans la même fiche que leurs bandes ; `nil` en valeur :
    /// fiche lue, numéro non publié. Absent : fiche pas (encore) lue.
    @State private var otherOperatorSiteNumbers: [String: String?] = [:]
    /// Opérateurs du support selon la fiche (`operatorFacets`, cumulés au fil des
    /// lectures) : la tuile filtrée sur un opérateur ne porte que sa station et son
    /// partenaire Crozon.
    @State private var supportFacets: [String] = []
    /// Historique ANFR du support, pour « Dernier changement ANFR » (choix d'Alexandre du 20/11).
    @State private var anfrHistory: ANFRSiteHistory?
    @State private var anfrHistorySupId: String?
    /// Historique ANFR complet du support (IOS-037, comme le Web), ouvert depuis la carte de dernière évolution.
    @State private var showsAnfrHistory = false
    /// Champ de la fiche copié à l'instant (coche 2 s) : n° du support, code ANFR, n° ARCEP, coordonnées.
    @State private var copiedField: String?
    /// Message notifié, montré une fois chargé dans la page Discussion.
    private let focusCommentId: String?
    @State private var showReportSheet = false
    /// Texte du site à envoyer dans une conversation (P2-47) ; non nil = sélecteur ouvert.
    @State private var siteShareDraft: SiteShareDraft?
    /// Type présélectionné à l'ouverture du signalement (lien « opérateur porteur »).
    @State private var reportInitialType: AntennaReportType = .other
    /// Pannes communautaires ouvertes sur ce site, rechargées à chaque changement d'opérateur :
    /// une panne est scopée à un opérateur, donc basculer de facette change la réponse.
    @State private var outages: [CommunityOutage] = []
    /// Incidents que l'OPÉRATEUR déclare lui-même sur ce site. Tenus à part des pannes
    /// communautaires ci-dessus, et chargés par une route séparée : un flux CSV en erreur ne doit
    /// pas empêcher la fiche d'afficher ses signalements, ni l'inverse.
    @State private var operatorIncidents: [SiteOperatorIncident] = []
    /// Entrée de registre du marché, pour écrire « Orange Caraïbe » là où le flux ne porte que
    /// « ORANGE_CARAIBE ». `nil` tant que le registre n'a pas répondu — on retombe alors sur la
    /// clé brute, la seule chose de moins fausse qu'on ait à cet instant.
    @State private var marketEntry: MarketRegistryEntry?
    @State private var showOutageReport = false
    /// Panne dont la fermeture attend confirmation. Le geste est irréversible ET collectif : il ne
    /// part jamais du premier appui, ici comme sur la page « Pannes signalées ».
    @State private var pendingCloseOutage: CommunityOutage?
    /// Fermeture en vol, pour que le bouton se remplace par son indicateur.
    @State private var closingOutageId: String?
    @State private var votingOutageId: String?
    /// Refus d'une écriture de panne — voix ou fermeture.
    ///
    /// Les votes partaient jusqu'ici en `try?` : un refus (« vous êtes trop loin », « cette panne
    /// vient d'être refermée ») ne laissait AUCUNE trace à l'écran, et le compteur revenait
    /// simplement inchangé après le rechargement. On ne peut pas offrir la fermeture ici sans
    /// donner à son refus un endroit où s'écrire.
    @State private var outageError: String?

    /// Le référentiel auquel appartient CE site — c'est le préfixe de `targetKey` côté serveur.
    ///
    /// `custom` pour un site posé à la main, `anfr` sinon. Le figer à `anfr` rendait la panne d'un
    /// site communautaire introuvable depuis sa propre fiche, et son signalement irrésoluble : or
    /// dans les 44 marchés sans référentiel public, c'est la SEULE antenne qui existe.
    private var outageTargetKind: String { isCustomSite ? "custom" : "anfr" }

    /// Identifiant demandé à `/map/antenna/{id}`. Au Canada, le sup_id n'est pas unique
    /// entre titulaires : la site_key hex-40, que la route accepte aussi, désigne le bon
    /// site. En France, le sup_id reste commun aux opérateurs d'un support partagé.
    private var detailsSiteId: String {
        site.readSiteId(market: market)
    }

    init(
        site: AntennaSite,
        market: String = "FR",
        operatorName: String = "ALL",
        service: AntennasServicing,
        focusCommentId: String? = nil,
        customSite: AndroidCustomSiteMarker? = nil,
        sightOrigin: AntennaSightOrigin = .device,
        place: AntennaSheetPlace? = nil,
        onIsolateCoverage: ((AntennaCoverageFocus) -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        onOutageChanged: (() -> Void)? = nil
    ) {
        self.site = site
        self.place = place
        self.market = market
        self.customSite = customSite
        self.sightOrigin = sightOrigin
        self.onIsolateCoverage = onIsolateCoverage
        self.onClose = onClose
        self.onOutageChanged = onOutageChanged
        // Aucun repli SFR : un site étranger ou communautaire ne doit jamais être
        // ouvert sous une facette française inventée. On conserve le choix reçu
        // lorsqu'il existe réellement, sinon la première facette connue du site ;
        // sans facette fiable, "ALL" laisse le backend répondre honnêtement.
        let kept = place?.siteId == site.id ? place : nil
        let requested = (kept?.operatorName ?? operatorName).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = site.operators.first {
            $0.caseInsensitiveCompare(requested) == .orderedSame
        } ?? site.operators.first ?? (requested.isEmpty ? "ALL" : requested)
        _selectedOperator = State(initialValue: resolved)
        _tab = State(initialValue: kept?.tab ?? .essential)
        // Notification d'un message : la fiche ouvre sa discussion (`scrollContent`).
        let opensThread = focusCommentId != nil && resolved.uppercased() != "ALL"
        self.focusCommentId = opensThread ? focusCommentId : nil
        _model = StateObject(wrappedValue: AntennaDetailViewModel(service: service))
    }

    var body: some View {
        NavigationStack {
            // Barre épinglée par-dessus le défilement (lot 1e) : suivre, partager et fermer restent
            // à portée quand on fait défiler la fiche en grand. Étage AnyView : la profondeur de
            // type de la fiche est surveillée (plantage iPhone de la 174), le corps ne s'allonge pas.
            ZStack(alignment: .top) {
                // Déclarée d'abord : VoiceOver lit suivre, partager et fermer avant le contenu.
                AntennaPinnedBar(title: shownTitle, state: headerBarState) { AnyView(headerActions(onPhoto: heroShown)) }
                    .zIndex(1)
                AnyView(scrollContent)
            }
            .background { SQPageSurface().ignoresSafeArea() }
            .navigationTitle(headerTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            // `id: selectedOperator` → recharge la fiche quand l'utilisateur change
            // d'opérateur sur un site partagé.
            .task(id: selectedOperator) {
                place?.operatorName = selectedOperator
                // Les pannes sont scopées à l'opérateur : si leur relecture échoue, celles de la
                // facette précédente ne doivent pas rester affichées sous la nouvelle.
                outages = []
                discussionCount = nil
                operatorIncidents = []
                // L'opérateur qu'on quitte garde ses bandes et son n° ARCEP : sa ligne
                // affichait « Bandes non publiées » juste après la bascule, la tuile de
                // la carte ne lui attribuant pas toujours ses bandes.
                if let shown = model.details, let left = model.detailsOperator, left != selectedOperator {
                    keepBands(of: shown, operatorName: left)
                }
                // En parallèle de la fiche : les pannes n'ont pas à attendre `details`.
                async let outagesLoad: Void = loadOutages()
                // Sans cette lecture, l'étoile s'affiche éteinte sur un site pourtant suivi — le
                // service refuse d'écrire avant d'avoir lu la liste des suivis. Ni elle ni le
                // registre n'attendent la fiche (audit perf, C7).
                async let favoritesLoad: Void = services.favoriteAntennas.load()
                async let marketLoad: Void = loadMarketEntry()
                async let discussionLoad: Void = loadDiscussionCount()
                await model.show(id: detailsSiteId, market: market, operatorName: selectedOperator, anfrCode: site.anfrCode)
                if let facets = model.details?.core?.operatorFacets {
                    supportFacets = Self.supportOperators(site: supportFacets, facets: facets)
                }
                await marketLoad
                // L'historique lit le n° de support de la fiche, et le registre outre-mer.
                async let historyLoad: Void = loadAnfrHistory()
                await outagesLoad
                await favoritesLoad
                await historyLoad
                await discussionLoad
            }
            // Relancé quand la fiche ajoute un opérateur absent de la tuile.
            .task(id: supportOperators) { await loadOtherOperatorBands() }
        }
        .environment(\.networkVocabulary, networkVocabulary)
        .presentationDetents([.medium, .large])
        .sqSheet(background: SQColor.bg)
        .sqCover(item: $viewerPhoto) { photo in
            MapPhotoViewer(
                items: (model.details?.photos ?? [photo]).map { item in
                    MapPhotoTarget(
                        id: item.id,
                        thumbnailURL: item.thumbnailUrl,
                        imageURL: item.imageUrl,
                        authorName: item.userName,
                        caption: item.description,
                        likeCount: item.likes,
                        commentCount: item.commentCount
                    )
                },
                initialId: photo.id,
                service: services.photos,
                operatorAccent: registryColor,
                site: photoViewerSite
            )
            .environment(\.networkVocabulary, networkVocabulary)
        }
        // `alert` et non `confirmationDialog`, pour la même raison que la page « Pannes signalées »
        // et la feuille de panne : les deux issues doivent être NOMMÉES et la phrase de portée
        // rester lisible, ce qu'un dialogue rendu en popover ne garantit pas.
        .alert(
            "Refermer cette panne ?",
            isPresented: Binding(
                get: { pendingCloseOutage != nil },
                set: { if !$0 { pendingCloseOutage = nil } }
            ),
            presenting: pendingCloseOutage
        ) { outage in
            Button("Refermer", role: .destructive) {
                pendingCloseOutage = nil
                Task { await closeOutage(outage) }
            }
            Button("Annuler", role: .cancel) { pendingCloseOutage = nil }
        } message: { _ in
            Text("Elle disparaîtra de la carte pour tout le monde, tout de suite. On ne peut pas revenir en arrière.")
        }
        // Le texte arrive prérempli dans la conversation choisie, qui s'ouvre : la fiche se ferme.
        .siteSharePicker($siteShareDraft) { close() }
        .sqPresent(isPresented: $showsAnfrHistory) {
            if let anfrHistory {
                AntennaAnfrHistorySheet(history: anfrHistory)
            }
        }
        .sqPresent(isPresented: $showOutageReport) {
            OutageReportSheet(
                siteId: site.writeSiteId,
                targetKind: outageTargetKind,
                // `headerTitle` et non `site.address` : sur un site communautaire, l'adresse
                // n'arrive qu'avec les détails chargés, et le repli tombait sur l'identifiant
                // technique. La feuille affichait donc « cmpo873aw0jnx2fll7pthh8ii » là où la
                // fiche qui l'ouvre écrit « Château d'eau de Vouillé ». Une même antenne doit se
                // nommer pareil d'un écran à l'autre.
                siteLabel: outgoingTitle,
                marketCode: market,
                operatorKey: selectedOperator,
                // Le nom du registre, jamais la clé : la feuille écrivait « BOUYGUES_TELECOM »
                // là où le marqueur et la carte de fil de la même panne disent « Bouygues Telecom ».
                operatorLabel: MarketRegistryEntry.operatorLabel(selectedOperator, in: marketEntry),
                siteLatitude: site.latitude,
                siteLongitude: site.longitude,
                // Les bandes et les azimuts viennent de la fiche DÉJÀ chargée : le formulaire ne
                // relance aucune requête, et ne propose que ce que ce site porte réellement.
                // Proposer le catalogue entier offrirait des réponses fausses sur un champ
                // facultatif — pire qu'une absence de réponse.
                siteBands: outageBandOptions,
                siteSectors: reportSectors,
                service: services.communityOutages,
                onSubmitted: { _ in
                    Task { await loadOutages() }
                    onOutageChanged?()
                }
            )
        }
        .sqPresent(isPresented: $showReportSheet) {
            AntennaReportSheet(
                siteId: site.writeSiteId,
                siteLabel: site.siteId ?? site.id,
                availableSectors: reportSectors,
                service: services.antennaReports,
                leaderReport: leaderReport,
                operatorName: selectedOperator,
                sectorCones: SectorOrientation.numberedCones(displayedAzimuths, context: sectorContext),
                initialType: reportInitialType
            )
        }
        .onChangeCompat(of: photoPickerItem) { _, newValue in
            guard let newValue else { return }
            if photoOperatorChoices.count > 1 {
                pendingPhotoUploadItem = newValue
                showPhotoOperatorPicker = true
                photoPickerItem = nil
            } else {
                submitPhotoUpload(newValue, operatorName: photoOperatorChoices.first ?? selectedOperator)
            }
        }
        // Feuille d'actions Halo (lot UI 4) : le choix part une fois la feuille fermée,
        // la feuille de floutage peut donc s'ouvrir derrière.
        .sqActionSheet("Cette photo concerne quel réseau ?", isPresented: $showPhotoOperatorPicker, onCancel: {
            pendingPhotoUploadItem = nil
        }) {
            SQActionSection {
                ForEach(photoOperatorChoices, id: \.self) { networkOperator in
                    SQAction(photoOperatorLabel(networkOperator)) {
                        guard let item = pendingPhotoUploadItem else { return }
                        pendingPhotoUploadItem = nil
                        submitPhotoUpload(item, operatorName: networkOperator)
                    }
                }
            }
        } message: {
            Text("Le support est partagé. Choisis le réseau réellement visible sur la photo.")
        }
        // Visages repérés : flouter avant l'envoi, ou envoyer sans flou.
        .sqCover(item: $photoToBlur) { request in
            PhotoEditorView(
                image: request.photo.preview,
                edits: PhotoEdits(blurRegions: request.photo.faces, facesChecked: true),
                initialTool: .blur,
                confirmTitle: "Envoyer sans flou",
                blurConfirmTitle: "Flouter et envoyer",
                allowsColor: false
            ) { _, edits in
                Task { await sendPhoto(request.photo.raw, edits: edits, operatorName: request.operatorName) }
            }
        }
    }

    /// « Ajouter une photo » : disponible quelle que soit la présence de photos
    /// existantes. Réutilise `PhotoService.uploadPhoto` (siteId/anfr/opérateur).
    private var addPhotoContent: AnyView {
        let uploading = model.isUploadingPhoto
        if isGuest {
            return AnyView(
                VStack(spacing: 0) {
                    reportRow("Connecte-toi pour ajouter une photo.", icon: "person.crop.circle",
                              identifier: "antenna.detail.addPhotoGuest") { openSignIn() }
                }
                .padding(.horizontal, SQSpace.md)
                .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
            )
        }
        return AnyView(VStack(alignment: .leading, spacing: SQSpace.sm) {
            PhotosPicker(selection: $photoPickerItem, matching: .images) {
                HStack(spacing: SQSpace.sm) {
                    if uploading {
                        SQSpinner().tint(SQColor.onInk)
                    } else {
                        Image(systemName: "camera.fill").font(.system(size: 15, weight: .semibold))
                    }
                    Text(uploading ? "Envoi…" : "Ajouter une photo")
                        .font(SQType.button)
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: SQSpace.primaryActionHeight)
                .foregroundStyle(SQColor.onInk)
                .sqGlassFill(SQColor.label, tint: SQColor.label, in: Capsule(style: .continuous), interactive: false)
            }
            .buttonStyle(SQPressButtonStyle(scale: 0.97))
            .accessibilityIdentifier("antenna.detail.addPhoto")
            .disabled(model.isUploadingPhoto)
            if let message = model.photoUploadMessage {
                Text(LocalizedStringKey(message))
                    .font(SQType.caption)
                    .foregroundStyle(message.contains("merci") ? SQColor.successInk : SQColor.dangerInk)
            }
        }
        .foregroundStyle(SQColor.label))
    }

    private var photoOperatorChoices: [String] {
        Array(Set(supportOperators
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty && $0 != "ALL" }))
            .sorted()
    }

    private func photoOperatorLabel(_ key: String) -> String {
        MarketRegistryEntry.operatorLabel(key, in: marketEntry)
    }

    /// « Bouygues » quand « Bouygues Telecom » ne tient pas (cadre Fréquences).
    private func shortOperatorLabel(_ key: String) -> String {
        if let short = marketEntry?.operatorEntry(forKey: key)?.shortLabel, !short.isEmpty { return short }
        return SQBrand.operatorShortName(key) ?? photoOperatorLabel(key)
    }

    /// Les opérateurs du support dans l'ordre des lignes de la fiche, l'actif en tête (forme B du 19/11).
    private var supportOperatorsActiveFirst: [String] {
        [selectedOperator] + supportOperators.filter { $0 != selectedOperator }
    }

    /// Tous les opérateurs du support, quel que soit le chemin d'ouverture. Le site
    /// vient de la tuile de la carte, filtrée sur l'opérateur affiché, ou d'un récent
    /// enregistré depuis elle : sur 485431 vu en SFR, la tuile ne porte que la station
    /// SFR et Bouygues, et Free (sa propre station) disparaissait (audit perf du 21/11).
    /// Un site sans opérateur (ouvert en « ALL ») garde sa ligne unique.
    private var supportOperators: [String] {
        site.operators.isEmpty ? [] : Self.supportOperators(site: site.operators, facets: supportFacets)
    }

    /// Les opérateurs du site, puis ceux de la fiche qui leur manquent, sans « ALL » ni doublon.
    nonisolated static func supportOperators(site: [String], facets: [String]) -> [String] {
        var result = site
        for facet in facets {
            let key = facet.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, key.caseInsensitiveCompare("ALL") != .orderedSame,
                  !result.contains(where: { $0.caseInsensitiveCompare(key) == .orderedSame }) else { continue }
            result.append(key)
        }
        return result
    }

    /// Des visages sur la photo : l'éditeur « Flouter » s'ouvre avant l'envoi,
    /// qu'on peut aussi faire sans flou. Sans visage, l'envoi part directement.
    private func submitPhotoUpload(_ item: PhotosPickerItem, operatorName: String) {
        Task {
            defer { photoPickerItem = nil }
            guard let pending = await model.loadPhotoForUpload(item: item) else { return }
            if pending.faces.isEmpty {
                await sendPhoto(pending.raw, edits: PhotoEdits(), operatorName: operatorName)
            } else {
                photoToBlur = BlurRequest(photo: pending, operatorName: operatorName)
            }
        }
    }

    private func sendPhoto(_ raw: Data, edits: PhotoEdits, operatorName: String) async {
        await model.uploadPhoto(
            raw: raw,
            edits: edits,
            photos: services.photos,
            siteId: site.writeSiteId,
            anfrCode: site.anfrCode,
            operatorName: operatorName,
            market: market
        )
    }

    /// Envoyer le site dans une conversation. S'y rendre et voir sa couverture sont dans la barre du
    /// bas (`AntennaBottomBar`), toujours visibles.
    @ViewBuilder
    private var siteActions: some View {
        if !isCustomSite {
            GradientButton("Envoyer dans une conversation", systemImage: "paperplane",
                           style: .secondary, allowsMultiline: true) {
                Haptics.selection()
                siteShareDraft = SiteShareDraft(text: siteShareText)
            }
            .accessibilityIdentifier("antenna.detail.sendToConversation")
        }
    }

    /// Les deux gestes qu'on veut faire une fois sur place — ou avant d'y aller : voir ce que la
    /// communauté a mesuré sur CE site, et s'y rendre. Chacun n'est offert que s'il existe.
    private var coverageAction: (() -> Void)? {
        guard siteCoordinate != nil, let onIsolateCoverage, let focus = coverageFocus else { return nil }
        return {
            onIsolateCoverage(focus)
            close()
        }
    }

    private var routeAction: (() -> Void)? {
        guard let coordinate = siteCoordinate else { return nil }
        return { openRoute(to: coordinate) }
    }

    /// Le site tel qu'on l'écrit dans une conversation (P2-47, format commun au web, à iOS
    /// et à Android) : une donnée inconnue omet sa ligne. L'opérateur est celui de la fiche
    /// affichée ; sur un support partagé sans choix, la carte n'en nomme aucun mais
    /// détaille les technologies de chacun (§5 bis).
    private var siteShareText: String {
        let core = model.details?.core
        let operatorKey = selectedOperator.caseInsensitiveCompare("ALL") == .orderedSame
            ? (site.operators.count == 1 ? site.operators.first : nil)
            : selectedOperator
        // Orange, SFR, Bouygues Telecom, Free Mobile en métropole ; ailleurs, le nom du site.
        let operatorName = operatorKey.flatMap { key in
            SiteShareCard.metropolitanOperatorName(forKey: key)
                ?? marketEntry?.operatorEntry(forKey: key)?.label
                ?? core?.rawLicenseeName.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
                ?? key
        }
        let identifiers = core?.cellIdentifiers
        // Un PCI par secteur : on n'en écrit un que s'il est le seul du site, jamais un au hasard.
        let pcis = Set((identifiers?.pci ?? []).map(\.value))
        let isFrance = market.caseInsensitiveCompare("FR") == .orderedSame
        let supportId = (core?.supId).flatMap { $0.isEmpty ? nil : $0 } ?? site.siteId
        let anfr = isFrance ? ((core?.anfrCode).flatMap { $0.isEmpty ? nil : $0 } ?? site.anfrCode) : nil
        let card = SiteShareCard(
            operatorName: operatorName,
            technologies: SiteShareCard.generations(in: displayedTechnologies),
            // TECH-BY-OP §5 bis (choix A d'Alexandre, 10/11) : en « Tous » sur un support partagé,
            // une ligne par opérateur sous l'union du support, comme le web (#1028).
            operatorTechnologies: operatorName == nil
                ? SiteShareCard.operatorTechnologies(site.technologiesByOperator, order: site.operators)
                : [],
            enb: identifiers?.enb.first ?? customSite?.radio?.enb,
            pci: pcis.count == 1 ? pcis.first : nil,
            supportId: supportId,
            anfr: anfr,
            market: market,
            address: locationLine,
            coordinate: siteCoordinate.flatMap { SiteShareCoordinate(latitude: $0.latitude, longitude: $0.longitude) }
        )
        return card.shareText(baseURL: AppConfig.current.appBaseURL, linkSiteId: site.writeSiteId)
    }

    /// Identité radio permettant d'isoler les mesures de CE site.
    ///
    /// Sans eNB ni gNB connu, la couverture ne peut pas être rattachée au site :
    /// mieux vaut ne pas proposer le bouton que de renvoyer une carte vide.
    private var coverageFocus: AntennaCoverageFocus? {
        let identifiers = model.details?.core?.cellIdentifiers
        let enb = identifiers?.enb.first ?? customSite?.radio?.enb
        let gnb = identifiers?.gnb.first ?? customSite?.radio?.gnb
        guard enb != nil || gnb != nil else { return nil }
        return AntennaCoverageFocus(
            siteLabel: outgoingTitle,
            operatorKey: selectedOperator,
            enb: enb,
            gnb: gnb
        )
    }

    /// Ouvre un itinéraire vers le site dans Plan, avec le nom du site comme
    /// étiquette pour que la destination y soit reconnaissable. Plan s'affiche
    /// aussi sur l'écran du véhicule quand CarPlay est branché : SignalQuest n'a
    /// que la catégorie « driving task » et ne guide pas lui-même.
    private func openRoute(to coordinate: CLLocationCoordinate2D) {
        Haptics.light()
        let placemark = MKPlacemark(coordinate: coordinate)
        let item = MKMapItem(placemark: placemark)
        item.name = outgoingTitle
        item.openInMaps(launchOptions: [
            MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving
        ])
    }

    /// Site partagé (Crozon, zone blanche) dont l'opérateur porteur peut être signalé.
    private var leaderReport: AntennaLeaderReport? {
        guard let core = model.details?.core else { return nil }
        return AntennaLeaderReport(sharingKind: core.sharingKind, crozonLeader: core.crozonLeader,
                                   zbLeader: core.zbLeader, operators: core.operators)
    }

    /// Azimuts connus (degrés arrondis) proposés comme « secteur concerné » dans
    /// le formulaire de signalement.
    private var reportSectors: [Int] {
        Array(Set(displayedAzimuths.map { AntennaAzimuth.degrees($0) })).sorted()
    }

    /// Les bandes du site, converties au vocabulaire du signalement (`b28`, `n78`).
    ///
    /// Dérivées des porteuses quand on les a — elles portent le NUMÉRO de bande et la technologie,
    /// donc le jeton est non ambigu. Sans elles, on ne propose rien : deviner « 700 » sans savoir
    /// si c'est B28 ou n28 écrirait une donnée fausse, et ces deux porteuses tombent séparément.
    private var outageBandOptions: [OutageBandOption] {
        let carriers = model.details?.core?.radioCarriers ?? []
        var seen = Set<String>()
        var options: [OutageBandOption] = []
        for carrier in carriers {
            guard let band = carrier.band, band > 0 else { continue }
            let isNr = (carrier.technology ?? "").uppercased().contains("5G")
                || (carrier.technology ?? "").uppercased().contains("NR")
            let token = isNr ? "n\(band)" : "b\(band)"
            guard !seen.contains(token) else { continue }
            seen.insert(token)
            options.append(
                OutageBandOption(
                    token: token,
                    label: carrier.bandLabel ?? SQUnits.band(band, isNR: isNr),
                    freqMhz: carrier.txFrequencyMhz.map { Int($0.rounded()) }
                )
            )
        }
        return options
    }

    /// Couleur de l'opérateur affiché (utilisée par l'éventail d'azimuts).
    private var operatorColor: Color {
        registryColor(selectedOperator)
    }

    /// Couleur du registre du marché, comme les marqueurs de la carte ; la palette
    /// `SQBrand` ne sert que tant que le registre n'a pas répondu.
    private func registryColor(_ key: String) -> Color {
        marketEntry?.operatorColor(forKey: key) ?? SQBrand.operatorColor(key)
    }

    /// Le site tel que la visionneuse photo le résume : la photo garde sous les
    /// yeux ce qu'on vient de lire dans l'en-tête de la fiche.
    private var photoViewerSite: MapPhotoSite {
        let core = model.details?.core
        return MapPhotoSite(
            kicker: supportLine,
            title: outgoingTitle,
            caption: headerCaption,
            status: core?.displayStatus,
            statusColor: core.map { $0.isInService ? SQColor.success : $0.isPendingStatus ? SQColor.warning : SQColor.labelSecondary }
                ?? SQColor.labelSecondary,
            operators: supportOperators.map { MapPhotoSite.Operator(label: photoOperatorLabel($0), color: registryColor($0)) },
            technologies: displayedTechnologies,
            height: core?.siteInfo.displayedSupportHeightMeters.map { SQUnits.height(meters: $0) }
        )
    }

    // MARK: En-tête et onglets

    /// Le défilement de la fiche : en-tête (photo en tête quand il y en a une), onglets et contenu,
    /// avec la barre « Sa couverture » / « Itinéraire » par-dessus. Les boutons de l'en-tête sont
    /// épinglés à part (`AntennaPinnedBar`) ; l'identifiant reste sur le défilement lui-même.
    private var scrollContent: some View {
        ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        AntennaDetailHeader(
                            content: headerContent,
                            showsPhoto: $heroShown,
                            barState: headerBarState,
                            onOpenPhotos: { show(.photos, proxy) }
                        ) { headerActions(onPhoto: false) }
                        // Quatre onglets qui tiennent sans défiler sur un iPhone de 375 pt ; la
                        // discussion de l'opérateur est une ligne de l'Essentiel.
                        VStack(alignment: .leading, spacing: SQSpace.md) {
                            contributionBanner
                            MapSegmented(selection: Binding(get: { tab }, set: { tab = $0; place?.tab = $0 }),
                                         options: AntennaDetailTab.allCases.map { ($0, tabLabel($0)) },
                                         identifier: "antenna.detail.tab")
                                .id(Self.tabsAnchor)
                            tabContent(proxy)
                        }
                        .padding(.horizontal, SQSpace.lg)
                        .padding(.top, SQSpace.md)
                        // Sous la barre du bas : le dernier élément reste atteignable.
                        .padding(.bottom, SQSpace.xl + reservedBottom)
                    }
                }
                .modifier(AntennaScrollEdges(state: headerBarState, bottomBarHeight: reservedBottom))
            }
            .accessibilityIdentifier("antenna.detail.scroll")
            if hasBottomBar {
                AntennaBottomBar(coverage: coverageAction, route: routeAction, height: $bottomBarHeight)
            }
        }
        .sqPushes([
            SQPush.page("discussion", isPresented: $showsDiscussion) { discussionPage }
        ])
        .task(id: focusCommentId) {
            guard focusCommentId != nil, !openedFocusedThread else { return }
            openedFocusedThread = true
            // La pile de navigation doit être montée avant qu'on y pousse la page.
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            showsDiscussion = true
        }
        .onChangeCompat(of: showsDiscussion) { _, isOpen in
            // Un message écrit dans la page change le compteur de la ligne.
            if !isOpen { Task { await loadDiscussionCount() } }
        }
    }

    /// Le contenu de l'onglet choisi. Étage AnyView : la profondeur de type de la fiche est surveillée
    /// (plantage iPhone de la 174), le défilement ne s'allonge pas du contenu des onglets.
    private func tabContent(_ proxy: ScrollViewProxy) -> AnyView {
        switch tab {
        case .essential: return AnyView(essentialTab(proxy))
        case .identifiers: return AnyView(detailsTab { identifiersTab($0) })
        case .measures: return AnyView(detailsTab { measuresTab($0) })
        case .photos: return AnyView(detailsTab { photosContent($0) })
        }
    }

    private var hasBottomBar: Bool { coverageAction != nil || routeAction != nil }

    private var reservedBottom: CGFloat { hasBottomBar ? bottomBarHeight : 0 }

    /// Ouvre un onglet et remonte le défilement à son sélecteur.
    private func show(_ target: AntennaDetailTab, _ proxy: ScrollViewProxy) {
        tab = target
        place?.tab = target
        Task { @MainActor in
            withAnimation(reduceMotionForScroll ? nil : .easeOut(duration: 0.3)) {
                proxy.scrollTo(Self.tabsAnchor, anchor: .top)
            }
        }
    }

    /// Ce que l'en-tête montre, calculé ici : lui ne lit aucun état de la fiche.
    private var headerContent: AntennaHeaderContent {
        let core = model.details?.core
        var status: AntennaHeaderContent.Status?
        if let core, let text = core.displayStatus {
            status = AntennaHeaderContent.Status(text: text, tone: core.isInService ? .good : core.isPendingStatus ? .pending : .neutral)
        }
        let place = canadaBrand != nil
            // ISED r1 (f) : « nom du site · Montréal, Québec », comme le Web.
            ? [headerTitle, core?.isedPlace].compactMap { $0 }.joined(separator: " · ")
            : headerPlace
        return AntennaHeaderContent(
            kicker: supportLine,
            title: shownTitle,
            place: place,
            sharedCount: supportOperators.count,
            distance: distanceText,
            status: status,
            hasFhLink: core?.hasFhLink == true,
            heroURL: model.details.flatMap { AntennaHeroPhoto.url(in: $0.photos) },
            reservesPhoto: model.details == nil && model.error == nil && site.photoCount > 0
        )
    }

    /// La page « Discussion » de l'opérateur affiché. Le message notifié y est cherché et montré.
    private var discussionPage: some View {
        ScrollViewReader { proxy in
            ScrollView {
                SiteThreadSection(
                    market: market.uppercased(),
                    operatorKey: selectedOperator,
                    siteId: site.writeSiteId,
                    operatorLabel: MarketRegistryEntry.operatorLabel(selectedOperator, in: marketEntry),
                    focusCommentId: focusCommentId,
                    onFocus: { id in
                        withAnimation(reduceMotionForScroll ? nil : .easeOut(duration: 0.3)) {
                            proxy.scrollTo(SiteThreadSection.rowId(id), anchor: .center)
                        }
                    }
                )
                .padding(SQSpace.md)
                .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                .padding(SQSpace.lg)
            }
        }
        .background { SQPageSurface().ignoresSafeArea() }
        .navigationTitle(Text("antenna.tab.discussion"))
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Nombre de messages du fil de l'opérateur affiché. Un échec laisse `nil` : la ligne n'écrit pas « 0 ».
    private func loadDiscussionCount() async {
        guard selectedOperator.uppercased() != "ALL" else {
            discussionCount = nil
            return
        }
        let page = try? await services.siteComments.list(
            market: market.uppercased(), operatorKey: selectedOperator, siteId: site.writeSiteId, cursor: nil
        )
        guard !Task.isCancelled else { return }
        discussionCount = page?.thread.commentCount
    }

    /// Suivre, partager, fermer : épinglés en haut de la feuille (`AntennaPinnedBar`). Sur la photo,
    /// en ronds blancs ; sinon, en pastilles de la page.
    @ViewBuilder
    private func headerActions(onPhoto: Bool) -> some View {
        let fill = onPhoto ? SQColor.surface : SQColor.chip
        HStack(spacing: SQSpace.xs2) {
            FavoriteAntennaButton(
                favorites: services.favoriteAntennas,
                siteId: site.writeSiteId,
                market: market,
                operatorName: selectedOperator,
                operatorLabel: MarketRegistryEntry.operatorLabel(selectedOperator, in: marketEntry),
                name: site.address,
                address: site.address,
                latitude: site.latitude,
                longitude: site.longitude
            )
            .sqSurface(fill, in: Circle())
            if let shareURL {
                ShareLink(item: shareURL, subject: Text(outgoingTitle)) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(SQColor.label)
                        .frame(width: 44, height: 44)
                        .sqSurface(fill, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityLabel("Partager ce site")
                .accessibilityIdentifier("antenna.detail.share")
            }
            if onPhoto {
                Button {
                    Haptics.light()
                    close()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(SQColor.label)
                        .frame(width: 44, height: 44)
                        .sqSurface(fill, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityLabel("Fermer")
                .accessibilityIdentifier("antenna.detail.close")
            } else {
                SQIconButton("xmark", label: "Fermer", identifier: "antenna.detail.close") {
                    close()
                }
            }
        }
        // Sur la photo, un léger ombrage : le rond blanc ne se perd pas sur un ciel clair.
        .shadow(color: onPhoto ? SQColor.shadowSoft : .clear, radius: 3, y: 1)
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    /// « Support 0381234 » : le numéro du registre, que l'on recopie sur place.
    private var supportLine: String? {
        let number = model.details?.core?.supId ?? site.siteId
        guard let number, !number.isEmpty, !isCustomSite else { return nil }
        return String(localized: "Support \(number)")
    }

    /// Canada (ISED r1, étape e) : la marque en titre, comme la fiche Web, puis le
    /// site et sa province dessous. `headerTitle` (partage, CarPlay, favoris) reste le site.
    private var canadaBrand: String? {
        guard market.uppercased() == "CA" else { return nil }
        return model.details?.core?.operatorBrand
    }

    private var shownTitle: String { canadaBrand ?? headerTitle }

    /// Sous le titre, pour la visionneuse de photos : la localité, le partage, la distance.
    private var headerCaption: String? {
        let shared = supportOperators.count > 1
            ? String(localized: "Partagée par \(supportOperators.count) opérateurs") : nil
        // Le titre de la visionneuse porte déjà la commune quand il vient de l'adresse.
        let place = siteName == nil && addressParts != nil ? nil : headerPlace
        let parts = [place, shared, distanceText].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var distanceText: String? {
        guard let coordinate = siteCoordinate,
              let origin = sightOrigin.coordinate(deviceLocation: services.location.cachedLocation()) else { return nil }
        let distance = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
            .distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
        return SQUnits.distance(meters: distance)
    }

    /// Lien du site sur la carte web, au format de `buildMapLink` côté site :
    /// il ouvre la même fiche, sur le même opérateur.
    private var shareURL: URL? {
        guard !isCustomSite, let coordinate = siteCoordinate else { return nil }
        var components = URLComponents(
            url: AppConfig.current.appBaseURL.appendingPathComponent("carte"),
            resolvingAgainstBaseURL: false
        )
        var items = [
            URLQueryItem(name: "lat", value: String(format: "%.5f", coordinate.latitude)),
            URLQueryItem(name: "lng", value: String(format: "%.5f", coordinate.longitude)),
            URLQueryItem(name: "siteId", value: site.writeSiteId),
            URLQueryItem(name: "market", value: market),
        ]
        if selectedOperator != "ALL" {
            items.append(URLQueryItem(name: "operator", value: selectedOperator))
        }
        items.append(URLQueryItem(name: "open", value: "antenna"))
        components?.queryItems = items
        return components?.url
    }

    /// Le sélecteur d'onglets : un fait de l'Essentiel y remonte en ouvrant son onglet.
    private static let tabsAnchor = "antenna.detail.tabs"

    private func tabLabel(_ tab: AntennaDetailTab) -> String {
        switch tab {
        case .essential: return String(localized: "Essentiel")
        case .identifiers: return String(localized: "Identifiants")
        case .measures: return String(localized: "Mesures")
        case .photos: return String(localized: "Photos")
        }
    }

    /// Les onglets qui lisent la fiche détaillée : chargement, erreur, contenu.
    @ViewBuilder
    private func detailsTab<Content: View>(@ViewBuilder _ content: (AntennaDetails) -> Content) -> some View {
        if let details = model.details {
            content(details)
        } else if let error = model.error {
            // Sans relance, il fallait fermer et rouvrir la fiche (AF-CARTE-12).
            ErrorStateView(title: "Détails indisponibles", message: error) {
                Task {
                    model.error = nil
                    await model.load(id: detailsSiteId, market: market, operatorName: selectedOperator, anfrCode: site.anfrCode)
                }
            }
        } else {
            SQSpinner().tint(SQColor.label).frame(maxWidth: .infinity).padding(.vertical, SQSpace.xl)
        }
    }

    // MARK: Essentiel

    /// Ce qu'on vient chercher devant un pylône : une panne en cours d'abord,
    /// qui émet ici, où est le site, ce qu'il rayonne, puis les gestes.
    private func essentialTab(_ proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            // L'OPÉRATEUR D'ABORD, la communauté ensuite. C'est l'ordre de l'autorité : une
            // déclaration de première main précède une observation qui attend d'être corroborée.
            // Les deux blocs restent distincts et ne se remplacent jamais l'un l'autre.
            OperatorIncidentCard(
                incidents: operatorIncidents,
                operatorLabel: { MarketRegistryEntry.operatorLabel($0, in: marketEntry) }
            )
            CommunityOutageCard(
                outages: outages,
                onVote: { outageId, kind in
                    Task { await voteOnOutage(outageId, kind: kind) }
                },
                // Décision produit n° 12 : la fiche antenne est le quatrième chemin vers une panne,
                // et le seul qui n'offrait pas « La panne est terminée ».
                onClose: { pendingCloseOutage = $0 },
                closingOutageId: closingOutageId,
                votingOutageId: votingOutageId
            )
            if let outageError {
                SQNotice(message: outageError, tone: .warning)
            }
            radioBlock
            // FREQ-BLOCKS : les bornes réelles de chaque opérateur, quand le pays a une source.
            if let frequencyBlocks = model.details?.core?.frequencyBlocks {
                FrequencyBlocksCard(blocks: frequencyBlocks, supportOperators: supportOperatorsActiveFirst,
                                    operatorLabel: photoOperatorLabel, operatorShortLabel: shortOperatorLabel,
                                    operatorColor: registryColor)
            }
            // Ordre de la fiche Web (choix d'Alexandre du 20/11) : Fréquences, la rose des secteurs,
            // le dernier changement ANFR, ce que la communauté sait, puis les identifications du membre.
            if let details = model.details {
                if !displayedAzimuths.isEmpty || !details.bands.isEmpty || isDistributedSystem {
                    let sectors = sectorContent(details)
                    section(sectors.hasSameBandsEverywhere ? "Secteurs" : "Secteurs et bandes",
                            detail: sectors.hasSameBandsEverywhere ? antennaHeightText(details) : nil) {
                        if isDistributedSystem {
                            SQNotice(message: "Système intérieur ou distribué : les azimuts ne sont pas une direction.")
                        }
                        sectors
                            .foregroundStyle(SQColor.label)
                            // Sans rose (système distribué), le contenu ne remplit plus la largeur.
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(SQSpace.md)
                            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                    }
                }
            } else if let error = model.error {
                ErrorStateView(title: "Détails indisponibles", message: error) {
                    Task {
                        model.error = nil
                        await model.load(id: detailsSiteId, market: market, operatorName: selectedOperator, anfrCode: site.anfrCode)
                    }
                }
            } else {
                SQSpinner().tint(SQColor.label).frame(maxWidth: .infinity)
            }
            // Ensemble : sans identification du membre, la seconde ne laisse pas un double espace.
            VStack(alignment: .leading, spacing: 0) {
                linksCard(proxy)
                // Les cellules que le membre a placées ici, à corriger sans passer par les logs.
                // Relues sous la clé où elles s'écrivent (au Canada, l'empreinte du site).
                SiteIdentificationsSection(siteId: detailsSiteId, service: services.identify,
                                           sectorCounts: model.details?.core?.cellIdentifiers)
                    .id(detailsSiteId)
            }
            // SECTOR-ORIGIN r1.3 : les lignes que le membre a votées, avec leur « Je confirme ».
            SectorVoterSection(
                identifiers: model.details?.core?.cellIdentifiers, siteId: detailsSiteId,
                marketCode: market, service: services.identify, isOnline: services.networkPath.isOnline
            ) {
                await model.load(id: detailsSiteId, market: market, operatorName: selectedOperator, anfrCode: site.anfrCode)
                return model.details?.core?.cellIdentifiers
            }
            .id(detailsSiteId)
            sightCard
            // OFFICIAL-NEARBY r1 §3 : la Suisse sert sa classe de puissance, sa limite et son
            // type d'installation ; Bruxelles, le nombre d'opérateurs. Une ligne par champ servi.
            if let official = model.details?.officialDetails, !official.isEmpty {
                section(official.title) {
                    factCard { officialContent(official) }
                }
                .accessibilityIdentifier("antenna.detail.official")
            }
            // Ouverte depuis la carte, la fiche a le site juste derrière elle :
            // la mini-carte ne sert que depuis une liste (favoris, photos, trajet).
            if onIsolateCoverage == nil { miniMap }
            siteActions
            reportRows
        }
    }

    /// Une ligne par opérateur du support : sa couleur, ses technologies et son
    /// identifiant. Sur un site partagé, une ligne bascule la fiche sur lui.
    private var radioBlock: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs2) {
            VStack(spacing: 0) {
                ForEach(Array(supportOperators.enumerated()), id: \.element) { index, op in
                    operatorRow(op)
                        .overlay(alignment: .top) {
                            if index > 0 { Rectangle().fill(SQColor.separator).frame(height: 1) }
                        }
                }
                if supportOperators.isEmpty {
                    operatorRow(selectedOperator)
                }
                ForEach(communityOperators) { entry in
                    CommunityOperatorRow(
                        entry: entry,
                        operatorLabel: photoOperatorLabel(entry.operatorKey),
                        leaderLabel: entry.zoneBlancheLeader.map(photoOperatorLabel)
                    )
                    .overlay(alignment: .top) { Rectangle().fill(SQColor.separator).frame(height: 1) }
                }
            }
            .padding(.horizontal, SQSpace.md)
            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
            if supportOperators.count > 1 {
                Text("Touche un opérateur pour voir sa fiche.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
        }
    }

    /// OP-DECL-1 : les opérateurs déclarés par la communauté, sous ceux de l'ANFR. Un opérateur
    /// déjà dans la liste (passé à l'ANFR, la fiche pas encore relue) n'apparaît qu'une fois.
    private var communityOperators: [CommunityOperator] {
        let listed = supportOperators.isEmpty ? [selectedOperator] : supportOperators
        return (model.details?.core?.communityOperators ?? []).filter { entry in
            !listed.contains { $0.caseInsensitiveCompare(entry.operatorKey) == .orderedSame }
        }
    }

    @ViewBuilder
    private func operatorRow(_ op: String) -> some View {
        let isActive = op == selectedOperator
        let isSwitchable = supportOperators.count > 1 && !isActive
        let name = Text(photoOperatorLabel(op))
            .font(SQType.callout(.bold))
            .foregroundStyle(SQColor.label)
        // Le nom, ses générations à droite (dessous s'il n'y a pas la place), puis son numéro
        // (choix d'Alexandre du 26/12). Les bandes vont dans le cadre Fréquences et, génération
        // par génération, dans l'onglet Identifiants.
        let row = HStack(spacing: SQSpace.sm) {
            HStack(alignment: .top, spacing: SQSpace.sm) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(registryColor(op))
                    .frame(width: 4, height: 22)
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: SQSpace.sm) {
                            name.lineLimit(1).fixedSize()
                            Spacer(minLength: 0)
                            operatorGenerations(op, isActive: isActive).fixedSize()
                        }
                        VStack(alignment: .leading, spacing: SQSpace.xs2) {
                            name
                            operatorGenerations(op, isActive: isActive)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // N° ARCEP de chaque opérateur, comme le Web (choix d'Alexandre du 21/11) :
                    // l'identifiant radio (eNB/gNB) reste dans l'onglet Identifiants.
                    if let number = isCustomSite ? customRadioIdentity : Self.operatorNumberShortText(operatorSiteNumber(op)) {
                        Text(verbatim: number)
                            .font(SQType.caption)
                            .monospacedDigit()
                            .foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("antenna.detail.operatorRowNumber")
                    }
                }
            }
            if isSwitchable {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SQColor.labelTertiary)
            }
        }
        .padding(.vertical, SQSpace.md)
        .contentShape(Rectangle())
        if isSwitchable {
            Button {
                Haptics.selection()
                selectedOperator = op
            } label: { row }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityHint("Affiche la fiche de cet opérateur")
            .accessibilityIdentifier("antenna.detail.operator.\(op)")
        } else {
            row
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(supportOperators.count > 1 ? .isSelected : [])
                .accessibilityIdentifier("antenna.detail.operator.\(op)")
        }
    }

    /// Les générations d'un opérateur en pastilles (forme B du 19/11).
    @ViewBuilder
    private func operatorGenerations(_ op: String, isActive: Bool) -> some View {
        if let rows = bandRows(for: op) {
            HStack(spacing: 4) {
                ForEach(Self.generationTags(rows), id: \.generation) {
                    FrequencyGenerationTag(generation: $0.generation, planned: $0.planned,
                                           label: generationLabel($0.generation, in: rows))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: Self.generationTags(rows).map {
                let label = generationLabel($0.generation, in: rows)
                return $0.planned ? String(localized: "\(label) en projet") : label
            }.joined(separator: ", ")))
        } else if (isActive && model.details == nil && model.error == nil) || (!isActive && loadingOtherOperators.contains(op)) {
            // La fiche scopée charge et la tuile ne lui attribue rien :
            // un squelette plutôt que les bandes du support.
            SkeletonBlock(width: 120, height: 14, radius: SQRadius.sm)
                .accessibilityHidden(true)
        } else {
            Text("Bandes non publiées")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
        }
    }

    /// « n° 3810003843 » sous un opérateur, en France et outre-mer comme le Web ; « n° non publié par
    /// l’ARCEP » une fois sa fiche lue sans numéro ; rien tant qu'elle ne l'est pas, ni ailleurs.
    private func operatorNumberLine(_ op: String) -> String? {
        operatorSiteNumber(op).map(Self.operatorNumberText)
    }

    /// Site ajouté par la communauté : pas de n° ARCEP, son eNB ou gNB relevé.
    private var customRadioIdentity: String? {
        if let enb = customSite?.radio?.enb { return "eNB \(enb)" }
        if let gnb = customSite?.radio?.gnb { return "gNB \(gnb)" }
        return nil
    }

    /// N° ARCEP d'un opérateur du support : `nil` tant que sa fiche n'est pas lue (ou hors
    /// France et outre-mer), `.some(nil)` une fois lue sans numéro.
    private func operatorSiteNumber(_ op: String) -> String?? {
        let code = market.uppercased()
        guard code == "FR" || code == "DROM", !isCustomSite else { return nil }
        if op == selectedOperator {
            guard let core = model.details?.core else { return nil }
            return .some(core.operatorSiteNumber)
        }
        return otherOperatorSiteNumbers[op]
    }

    nonisolated static func operatorNumberText(_ number: String?) -> String {
        number.map { String(localized: "n° \($0)") } ?? String(localized: "n° non publié par l’ARCEP")
    }

    /// Sous le nom de l'opérateur (Essentiel) : « N° de site 170023 », ou « N° de site non publié » une fois
    /// la fiche lue sans numéro ; rien tant qu'elle ne l'est pas.
    nonisolated static func operatorNumberShortText(_ number: String??) -> String? {
        guard let number else { return nil }
        return number.map { String(localized: "N° de site \($0)") } ?? String(localized: "N° de site non publié")
    }

    /// Lit une fois par support son historique ANFR : en France, et outre-mer une fois ses relevés
    /// ouverts (le serveur répond 404 avant, contrat ANFR-MAP-DROM §5), jamais pour un site relevé.
    private func loadAnfrHistory() async {
        guard let core = model.details?.core, !isCustomSite else { return }
        let code = market.uppercased()
        guard code == "FR" || (code == "DROM" && marketEntry?.capabilities.archives == true) else { return }
        let supId = core.supId
        guard !supId.isEmpty, anfrHistorySupId != supId else { return }
        // Un échec laisse la tuile absente, sans message : elle n'est qu'un repère.
        guard let history = try? await services.anfr.siteHistory(supId: supId) else { return }
        anfrHistory = history
        anfrHistorySupId = supId
    }

    /// « 5 novembre 2026 · 5G 3,5 GHz en service » : le changement le plus récent du support, tous
    /// opérateurs, à sa date réelle sinon à celle du relevé (`latestAnfrChange` du Web).
    nonisolated static func latestAnfrChange(_ history: ANFRSiteHistory?) -> String? {
        guard let history else { return nil }
        let changes = history.entries.flatMap { entry in
            entry.changes.map { (change: $0, date: String(($0.effectiveDate ?? entry.archiveDate).prefix(10))) }
        }
        // Le premier des plus récents, dans l'ordre servi, comme le tri stable du Web.
        guard let latest = changes.max(by: { $0.date < $1.date }) else { return nil }
        let technology = ANFRText.technology(system: latest.change.technology, generation: latest.change.generation)
        let what: String
        switch latest.change.modType {
        case .activated: what = String(localized: "\(technology) en service")
        case .added: what = String(localized: "\(technology) ajoutée")
        case .new: what = String(localized: "\(technology) sur un nouveau support")
        case .deleted: what = String(localized: "\(technology) retirée")
        case .modified: what = String(localized: "\(technology) repassée en projet")
        }
        // Espace insécable avant le point : passée à la ligne, la valeur ne commence pas par « · ».
        return [ANFRText.date(latest.date), what].compactMap { $0 }.joined(separator: "\u{00A0}· ")
    }

    /// Ce que la communauté sait, la discussion et le dernier changement ANFR : une ligne chacun,
    /// dans une seule carte (choix d'Alexandre du 26/12). Seulement ce que la fiche a déjà chargé.
    @ViewBuilder
    private func linksCard(_ proxy: ScrollViewProxy) -> some View {
        let details = model.details
        let identifiers = details?.core?.cellIdentifiers
        let facts = details.map { details in
            Self.communityFacts(
                enb: identifiers?.enb ?? [],
                gnb: identifiers?.gnb ?? [],
                // Canada : les eNB/gNB servis sont tirés du registre ISED, pas des identifications.
                identifiesNodes: market.uppercased() != "CA",
                photos: details.photosCount ?? details.photos.count,
                lastMeasurement: details.signalStats.flatMap { $0.measurementCount > 0 ? $0.lastMeasurement : nil }
            )
        } ?? []
        let hasDiscussion = selectedOperator.uppercased() != "ALL"
        let latest = Self.latestAnfrChange(anfrHistory)
        if !facts.isEmpty || hasDiscussion || latest != nil {
            AntennaLinksCard(
                facts: facts,
                onOpenFact: { show($0.detailTab, proxy) },
                discussionCount: discussionCount,
                onOpenDiscussion: hasDiscussion ? { showsDiscussion = true } : nil,
                latestChange: latest,
                historyCount: anfrHistory?.entries.count ?? 0,
                onOpenHistory: { showsAnfrHistory = true }
            )
        }
    }

    nonisolated static func communityFacts(enb: [String], gnb: [String], identifiesNodes: Bool,
                                           photos: Int, lastMeasurement: String?) -> [AntennaCommunityFact] {
        var facts: [AntennaCommunityFact] = []
        if identifiesNodes {
            // Le Web ne nomme que l'eNB ; un site identifié par son seul gNB n'est pas « pas encore identifié ».
            if !enb.isEmpty {
                let list = enb.joined(separator: " · ")
                facts.append(.init(text: enb.count == 1 ? String(localized: "eNB \(list) validé") : String(localized: "eNB \(list) validés"),
                                   validated: true, tab: .identifiers))
            } else if !gnb.isEmpty {
                let list = gnb.joined(separator: " · ")
                facts.append(.init(text: gnb.count == 1 ? String(localized: "gNB \(list) validé") : String(localized: "gNB \(list) validés"),
                                   validated: true, tab: .identifiers))
            } else {
                facts.append(.init(text: String(localized: "Pas encore identifié"), value: String(localized: "Pas encore"),
                                   validated: false, tab: .identifiers))
            }
        }
        facts.append(.init(text: photos > 0 ? String(localized: "\(photos) photo") : String(localized: "Aucune photo"),
                           value: photos > 0 ? photos.formatted() : String(localized: "Aucune"), validated: false, tab: .photos))
        if let date = ANFRText.date(lastMeasurement, month: .abbreviated) {
            facts.append(.init(text: String(localized: "Mesuré le \(date)"), value: date, validated: false, tab: .measures))
        }
        return facts
    }

    /// Générations d'un opérateur, 2G → 5G : pleine si une bande est en service, en pointillé sinon.
    nonisolated static func generationTags(_ rows: [GenerationBands]) -> [(generation: String, planned: Bool)] {
        rows.reversed().map { ($0.generation, $0.bands.isEmpty) }
    }

    /// « LTE » au Canada, et « 5G+ » quand la 5G de CET opérateur passe par 3 500 ou 3 800 MHz
    /// (n77/n78) : sur un pylône partagé, celui qui n'en a pas garde « 5G » (décision du 04/12).
    private func generationLabel(_ generation: String, in rows: [GenerationBands]) -> String {
        let evidence = rows.filter { $0.generation == "5G" }
            .flatMap { row in (row.bands + row.plannedBands).map { "5G NR \(row.name($0))" } }
        return NetworkVocabulary(marketCode: market, nrEvidence: evidence).label(generation)
    }

    /// Les mots du pays du site pour l'opérateur affiché : « LTE » au Canada, « 5G+ » si ses
    /// porteuses ou ses bandes déclarées passent par n77/n78. Posé sur toute la fiche.
    private var networkVocabulary: NetworkVocabulary {
        let core = model.details?.core
        let carriers = core?.radioCarriers ?? []
        let evidence = carriers.compactMap(\.bandId) + ISEDBandFamily.siteSystems(carriers)
            + (core?.frequencyBands ?? []) + (model.details?.bands ?? [])
        return NetworkVocabulary(marketCode: market, nrEvidence: evidence)
    }

    /// « Bandes par opérateur » (onglet Identifiants) : « 4G ····· 800 · 1800 » sous chaque
    /// opérateur, puis les projets du support et « Mêmes bandes déclarées par … ».
    private var operatorBandsContent: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm2) {
            ForEach(supportOperators.isEmpty ? [selectedOperator] : supportOperatorsActiveFirst, id: \.self) { op in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: SQSpace.sm) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(registryColor(op))
                            .frame(width: 3, height: 14)
                        Text(photoOperatorLabel(op))
                            .font(SQType.caption(.bold))
                            .foregroundStyle(SQColor.label)
                    }
                    .accessibilityAddTraits(.isHeader)
                    if let number = operatorNumberLine(op) {
                        Text(verbatim: number)
                            .font(SQType.caption.monospacedDigit())
                            .foregroundStyle(SQColor.labelSecondary)
                            .accessibilityIdentifier("antenna.detail.operatorNumber")
                    }
                    if let rows = bandRows(for: op) {
                        ForEach(rows) { generationRow($0) }
                    } else if (op == selectedOperator && model.details == nil && model.error == nil) || loadingOtherOperators.contains(op) {
                        SkeletonBlock(width: 160, height: 14, radius: SQRadius.sm)
                            .accessibilityHidden(true)
                    } else {
                        Text("Bandes non publiées")
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                }
            }
            if let projectNote {
                Text(projectNote)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .accessibilityIdentifier("antenna.detail.projectBands")
            }
            if let sameBandsNote {
                Text(sameBandsNote)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .accessibilityIdentifier("antenna.detail.sameBands")
            }
        }
        .accessibilityIdentifier("antenna.detail.operatorBands")
    }

    /// Bandes d'un opérateur par génération : la fiche scopée pour l'opérateur
    /// affiché, la tuile pour les autres, et
    /// seulement si elle les lui attribue. `nil` → « Bandes non publiées ».
    private func bandRows(for op: String) -> [GenerationBands]? {
        // Les projets ne vont PAS ici : `technologiesInProject` est un champ du
        // support, sans opérateur (Android, 09/11) ; ils restent en pied du bloc.
        if op == selectedOperator, let details = model.details {
            // Canada : les familles de bande des porteuses ISED, que le registre ne publie pas en bandes.
            if market.uppercased() == "CA", let carriers = details.core?.radioCarriers {
                let rows = ISEDBandFamily.generationRows(carriers)
                if !rows.isEmpty { return rows }
            }
            let rows = GenerationBands.rows(systems: Self.scopedSystems(of: details))
            if !rows.isEmpty { return rows }
        }
        if op != selectedOperator, let systems = otherOperatorSystems[op] {
            let rows = GenerationBands.rows(systems: systems)
            if !rows.isEmpty { return rows }
        }
        guard let systems = site.systems(attributedTo: op) else { return nil }
        let rows = GenerationBands.rows(systems: systems)
        return rows.isEmpty ? nil : rows
    }

    /// Bandes d'une fiche scopée à un opérateur : ses bandes de fréquence, sinon
    /// les bandes servies, sinon les systèmes de ses secteurs.
    nonisolated static func scopedSystems(of details: AntennaDetails) -> [String] {
        let core = details.core
        var systems = core?.frequencyBands ?? []
        if systems.isEmpty { systems = details.bands }
        if systems.isEmpty { systems = Array(Set((core?.sectorSystems ?? []).flatMap(\.systems))) }
        return systems
    }

    /// Lit une fois par support la fiche de chaque autre opérateur, en parallèle.
    /// Un échec garde la tuile (ou « Bandes non publiées »), sans message.
    private func loadOtherOperatorBands() async {
        let others = supportOperators.filter { $0 != selectedOperator && $0.caseInsensitiveCompare("ALL") != .orderedSame && otherOperatorSystems[$0] == nil }
        guard supportOperators.count > 1, !others.isEmpty else { return }
        loadingOtherOperators.formUnion(others)
        let service = services.antennas
        let id = detailsSiteId
        let anfrCode = site.anfrCode
        let market = market
        await withTaskGroup(of: (String, AntennaDetails?).self) { group in
            for op in others {
                group.addTask {
                    let details = try? await service.details(id: id, market: market, operatorName: op, anfrCode: anfrCode)
                    return (op, details)
                }
            }
            for await (op, details) in group {
                loadingOtherOperators.remove(op)
                guard let details else { continue }
                model.remember(details, operatorName: op)
                keepBands(of: details, operatorName: op)
            }
        }
    }

    /// Bandes et n° ARCEP d'un autre opérateur, lus dans sa fiche.
    private func keepBands(of details: AntennaDetails, operatorName op: String) {
        let systems = Self.scopedSystems(of: details)
        if !systems.isEmpty { otherOperatorSystems[op] = systems }
        otherOperatorSiteNumbers[op] = .some(details.core?.operatorSiteNumber)
    }

    /// « Mêmes bandes déclarées par Bouygues Telecom et Orange » quand tous les
    /// opérateurs du support déclarent les mêmes bandes (choix d'Alexandre du
    /// 09/11 : nommer les opérateurs plutôt que dire « équipement partagé »).
    private var sameBandsNote: String? {
        guard supportOperators.count > 1 else { return nil }
        let lists = supportOperators.map { bandRows(for: $0) }
        guard lists.allSatisfy({ $0 != nil }), GenerationBands.sameDeclaredBands(lists.compactMap { $0 }) else { return nil }
        // Ordre alphabétique : la phrase ne dépend pas de l'ordre servi par la tuile.
        let names = supportOperators.map(photoOperatorLabel)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return String(localized: "Mêmes bandes déclarées par \(names.formatted(.list(type: .and)))")
    }

    /// Bandes en projet du support, une seule fois après les opérateurs : la
    /// source ne dit pas quel opérateur les a déclarées.
    private var projectNote: String? {
        let planned = model.details?.core?.technologiesInProject ?? []
        guard !planned.isEmpty else { return nil }
        return String(localized: "\(planned.joined(separator: " · ")) en projet")
    }

    /// « 4G ··· 700 · 800 · 1800 », les projets en gris à la suite.
    private func generationRow(_ row: GenerationBands) -> some View {
        let active = row.bands.map(row.name).joined(separator: " · ")
        let planned = row.plannedBands.map(row.name).joined(separator: " · ")
        var value = Text(verbatim: active)
        if !planned.isEmpty {
            value = value + Text(verbatim: active.isEmpty ? "" : " · ")
                + Text("\(planned) en projet").foregroundColor(SQColor.labelTertiary)
        }
        let generation = generationLabel(row.generation, in: [row])
        var spoken = Text(verbatim: "\(generation), \(row.bands.map(row.name).joined(separator: ", "))")
        if !planned.isEmpty {
            spoken = spoken + Text(verbatim: ", ") + Text("\(row.plannedBands.map(row.name).joined(separator: ", ")) en projet")
        }
        return HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
            Text(verbatim: generation)
                .font(SQType.caption(.bold))
                .foregroundStyle(SQColor.label)
                .frame(minWidth: 24, alignment: .leading)
            BandLeaderLine()
                .stroke(SQColor.separator, style: StrokeStyle(lineWidth: 1, dash: [1, 3]))
                .frame(height: 1)
                .frame(minWidth: 8)
            value
                .font(SQType.caption)
                .monospacedDigit()
                .foregroundStyle(SQColor.labelSecondary)
                .multilineTextAlignment(.trailing)
                .layoutPriority(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    /// Les signalements, en lignes au bas de l'onglet plutôt qu'en grande carte.
    private var reportRows: some View {
        VStack(spacing: 0) {
            if isGuest {
                // Un invité n'a pas de session : le dire avant le formulaire, pas après l'envoi.
                reportRow("Connecte-toi pour signaler une panne ou une erreur sur ce site.", icon: "person.crop.circle",
                          identifier: "antenna.detail.reportGuest") { openSignIn() }
            } else {
                if !outages.contains(where: { $0.state.isVisible }) {
                    reportRow("Signaler une panne", icon: "exclamationmark.triangle", identifier: "antenna.detail.reportOutage") {
                        showOutageReport = true
                    }
                    Rectangle().fill(SQColor.separator).frame(height: 1)
                }
                reportRow("Signaler une erreur sur ce site", icon: "exclamationmark.bubble", identifier: "antenna.detail.reportError") {
                    reportInitialType = .other
                    showReportSheet = true
                }
            }
        }
        .padding(.horizontal, SQSpace.md)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }

    /// Pas de session (invité) : les envois seraient refusés par « Session expirée ».
    private var isGuest: Bool {
        !(AppEnvironment.usesDemoData || LocalAccountScope.sessionSnapshot() != nil)
    }

    /// La connexion vit dans ton espace : la fiche se ferme pour le laisser voir.
    private func openSignIn() {
        close()
        services.router.openAccountSpace()
    }

    private func reportRow(_ title: String, icon: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.light()
            action()
        } label: {
            HStack(spacing: SQSpace.sm2) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .frame(width: 22)
                Text(LocalizedStringKey(title))
                    .font(SQType.callout(.semibold))
                    .foregroundStyle(SQColor.label)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SQColor.labelTertiary)
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityIdentifier(identifier)
    }

    /// Bloc à petites capitales : le titre, puis son contenu.
    private func section<Content: View>(_ title: String, detail: String? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.xs2) {
            HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
                Text(LocalizedStringKey(title)).sqKicker().accessibilityAddTraits(.isHeader)
                if let detail {
                    Spacer(minLength: 0)
                    Text(verbatim: detail).font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Se prononcer sur une panne, puis relire : les compteurs affichés doivent suivre le vote.
    ///
    /// Le refus est mis en mots par le CLIENT, sur le code applicatif : la phrase du serveur
    /// n'existe qu'en français.
    private func voteOnOutage(_ outageId: String, kind: String) async {
        // Un double appui envoyait deux voix (AF-CARTE-05).
        guard votingOutageId == nil else { return }
        votingOutageId = outageId
        defer { votingOutageId = nil }
        let here = services.location.cachedLocation()
        outageError = nil
        do {
            _ = try await services.communityOutages.vote(
                outageId: outageId,
                kind: kind,
                latitude: here?.coordinate.latitude,
                longitude: here?.coordinate.longitude,
                accuracyMeters: here.flatMap { $0.horizontalAccuracy > 0 ? $0.horizontalAccuracy : nil }
            )
            onOutageChanged?()
        } catch {
            // Une annulation n'est pas un refus : elle survient quand la fiche recharge sous nos
            // pieds (changement d'opérateur), et l'afficher accuserait l'utilisateur d'un échec
            // qui n'a pas eu lieu.
            if !error.isCancellation { outageError = OutageWriteError.message(for: error) }
        }
        await loadOutages()
    }

    /// L'auteur referme sa panne depuis la fiche du site.
    ///
    /// On relit ensuite plutôt que d'adopter la panne renvoyée : sans `includeClosed`, la lecture
    /// par site ne rend que les états VISIBLES (cf. `OUTAGE_VISIBLE_STATES` dans
    /// `/api/community-outages`), donc la panne refermée en sort d'elle-même et le bloc retombe
    /// sur son invitation à signaler.
    private func closeOutage(_ outage: CommunityOutage) async {
        guard closingOutageId == nil else { return }
        closingOutageId = outage.id
        outageError = nil
        defer { closingOutageId = nil }
        do {
            _ = try await services.communityOutages.close(outageId: outage.id)
            onOutageChanged?()
        } catch {
            if !error.isCancellation { outageError = OutageWriteError.message(for: error) }
        }
        await loadOutages()
    }

    /// Les deux lectures EN PARALLÈLE, jamais l'une après l'autre.
    ///
    /// Elles n'ont ni la même source (PostgreSQL contre CSV d'opérateurs), ni la même durée, ni
    /// la même autorité. Les enchaîner ferait attendre les signalements de la communauté qu'un
    /// fichier d'opérateur veuille bien répondre — et un flux en erreur suffirait à vider un bloc
    /// que rien ne menaçait. Chacune échoue seule, en silence : un bandeau rouge sur une fiche
    /// par ailleurs saine coûterait plus qu'il n'informe.
    private func loadOutages() async {
        let siteId = site.siteId ?? site.id
        // Pannes de la communauté : lues sous la clé où elles s'écrivent (SEC-31).
        let outageSiteId = site.writeSiteId
        let kind = outageTargetKind
        let market = market
        let operatorKey = selectedOperator
        let latitude = site.latitude
        let longitude = site.longitude
        let outageService = services.communityOutages
        let mapService = services.map

        // `nil` = lecture ratée : on garde alors ce qui est affiché plutôt que de le vider, sinon
        // une panne en cours disparaîtrait de la fiche (et l'invitation à la signaler
        // réapparaîtrait) sur un simple accroc réseau.
        async let community: [CommunityOutage]? = try? await outageService.outages(
            forSiteId: outageSiteId,
            targetKind: kind,
            marketCode: market,
            operatorKey: operatorKey
        )
        async let operatorSide: [SiteOperatorIncident]? = {
            // La route exige la position du site : c'est la seule chose qui rapproche vraiment le
            // référentiel de l'opérateur de celui de l'ANFR (les codes de site ne concordent pas).
            guard let latitude, let longitude else { return [] }
            return (try? await mapService.operatorIncidents(
                forSiteId: siteId,
                market: market,
                operatorName: operatorKey,
                latitude: latitude,
                longitude: longitude,
                territory: nil
            ))?.incidents
        }()

        if let loaded = await community { outages = loaded }
        if let loaded = await operatorSide { operatorIncidents = loaded }
    }

    /// Le registre du marché, pour nommer l'opérateur d'un incident.
    ///
    /// `registry()` ne lève jamais et sert son cache mémoire dès le deuxième appel : la charger
    /// ici ne coûte un aller-retour qu'à la toute première fiche ouverte de la session.
    private func loadMarketEntry() async {
        guard marketEntry == nil else { return }
        marketEntry = await services.markets.registry().market(forCode: market)
    }

    /// Un site relevé par un membre n'a pas la même autorité qu'un site publié
    /// par un régulateur : la fiche le dit, avec qui l'a posé et s'il a été
    /// confirmé sur le terrain.
    @ViewBuilder
    private var contributionBanner: some View {
        if isCustomSite {
            let validated = model.details?.core?.validationStatus?.caseInsensitiveCompare("validated") == .orderedSame
                || customSite?.isValidated == true
            HStack(alignment: .top, spacing: SQSpace.sm) {
                Image(systemName: validated ? "checkmark.seal.fill" : "clock.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(validated ? SQColor.success : SQColor.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text(validated
                         ? "Site relevé par un membre, confirmé sur le terrain"
                         : "Site relevé par un membre, pas encore confirmé")
                        .font(SQFont.body(13.5, .semibold))
                        .foregroundStyle(SQColor.label)
                    if let credit = contributionCredit {
                        Text(credit)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(SQSpace.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (validated ? SQColor.success : SQColor.warning).opacity(0.12),
                in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
            )
        }
    }

    /// L'auteur d'un site ajouté. Une fois la fiche chargée, c'est elle qui décide, absence
    /// comprise (#2023 : zone privée de l'auteur, compte supprimé) : un marqueur gardé en cache
    /// d'avant cette règle ne doit pas la contredire. Le marqueur ne sert qu'en attendant, et celui
    /// d'une tuile d'antennes (COMMUNITY-TILES r2) ne porte jamais l'auteur.
    static func contributionAuthor(core: AntennaCoreDetails?, marker: AndroidCustomSiteMarker?) -> String? {
        if let core, core.isCustomSite { return core.createdByDisplayName }
        return marker?.createdByDisplayName
    }

    /// « Ajouté par X le 22 juillet 2026 » — l'un ou l'autre suffit.
    private var contributionCredit: String? {
        let author = Self.contributionAuthor(core: model.details?.core, marker: customSite)
        let date = customSite?.createdAt.map { SignalFormatters.date($0) }
        switch (author, date) {
        case let (author?, date?): return String(localized: "Ajouté par \(author) le \(date)")
        case let (author?, nil): return String(localized: "Ajouté par \(author)")
        case let (nil, date?): return String(localized: "Ajouté le \(date)")
        default: return nil
        }
    }

    /// Vrai dès que l'une des deux sources le dit : le marqueur le sait tout de
    /// suite, la fiche seulement une fois chargée.
    private var isCustomSite: Bool {
        customSite != nil || model.details?.core?.isCustomSite == true
    }

    /// Un site relevé porte un nom donné par son auteur ; un site officiel n'en a pas : sa voie le
    /// désigne mieux que le numéro du registre, qui reste dans le détail (UI-10). La voie est remise
    /// en forme (« 10 b  r girié » devient « 10 B rue Girié ») ; sa localité passe sous le titre.
    private var headerTitle: String {
        siteName ?? addressParts?.title ?? locationLine ?? String(localized: "Site \(site.siteId ?? site.id)")
    }

    /// Le titre quand il quitte la fiche (itinéraire, signalement, visionneuse, partage) : seul, « Rue
    /// Victor Hugo » ne dit pas quelle ville ; la voie est suivie de sa commune.
    private var outgoingTitle: String {
        siteName ?? addressParts?.oneLine ?? headerTitle
    }

    private var siteName: String? {
        model.details?.core?.displayName ?? customSite?.name
    }

    /// Voie et localité de l'adresse, lisibles ; `nil` au Canada, dont l'adresse est déjà une ligne.
    private var addressParts: AntennaAddress? {
        guard market.uppercased() != "CA" else { return nil }
        let french = AntennaAddress.usesFrenchStreetRules(market: market)
        if let core = model.details?.core,
           let parts = AntennaAddress.make(street: core.address, postalCode: core.postalCode, commune: core.commune, french: french) {
            return parts
        }
        return AntennaAddress.parse(site.address, french: french)
    }

    /// Sous le titre : la localité quand le titre est la voie, l'adresse quand c'est un nom ; sans
    /// adresse, ce qu'est le site, en mots.
    private var headerPlace: String? {
        if siteName != nil { return addressParts?.oneLine ?? locationLine }
        if let parts = addressParts { return parts.street == nil ? nil : parts.locality }
        if locationLine != nil { return nil }
        return site.owner ?? String(localized: "Opérateurs inconnus")
    }

    /// Adresse lisible : celle de la fiche détaillée si elle est chargée, sinon
    /// celle portée par le marqueur.
    private var locationLine: String? {
        let candidate = model.details?.core?.fullAddress ?? site.address
        guard let candidate, !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return candidate
    }

    /// Le repérage tient en une ligne (boussole, distance, cap, verdict de vue)
    /// et ouvre son propre écran : c'est la première question qu'on se pose
    /// devant un pylône, mais le détail n'intéresse que sur le terrain.
    private var sightCard: some View {
        NavigationLink {
            sightView(.screen)
        } label: {
            sightView(.summary)
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityHint("Ouvre l'écran de repérage")
        .accessibilityIdentifier("antenna.sight.open")
    }

    private func sightView(_ style: AntennaSightCard.Style) -> AntennaSightCard {
        AntennaSightCard(
            site: site,
            details: model.details,
            fallbackAzimuths: operatorAzimuths,
            location: services.location,
            origin: sightOrigin,
            tint: operatorColor,
            terrain: services.terrain,
            style: style,
            subtitle: headerTitle,
            onRoute: siteCoordinate.map { coordinate in { openRoute(to: coordinate) } }
        )
    }

    /// Mini-carte du site. Non interactive : la carte principale est juste
    /// derrière, un pan ici ne ferait que voler des gestes au scroll de la fiche.
    @ViewBuilder
    private var miniMap: some View {
        if let coordinate = siteCoordinate {
            SQRegionMap(
                region: .constant(MKCoordinateRegion(
                    center: coordinate,
                    span: MKCoordinateSpan(latitudeDelta: 0.006, longitudeDelta: 0.006)
                )),
                items: [SQMapPin(coordinate: coordinate)],
                annotationContent: { pin in
                    MapAnnotation(coordinate: pin.coordinate) {
                        SQAntennaMarker(
                            azimuths: displayedAzimuths,
                            isSelected: true,
                            tint: operatorColor,
                            diameter: 30
                        )
                    }
                }
            )
            .accessibilityLabel("Carte du site")
            .frame(height: 150)
            .allowsHitTesting(false)
            .clipShape(RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
            .sqShadowCard()
            .overlay(alignment: .bottomTrailing) {
                if let originCoordinate = sightOrigin.coordinate(deviceLocation: services.location.cachedLocation()) {
                    let originLocation = CLLocation(latitude: originCoordinate.latitude, longitude: originCoordinate.longitude)
                    let siteLocation = CLLocation(
                        latitude: coordinate.latitude,
                        longitude: coordinate.longitude
                    )
                    let distance = originLocation.distance(from: siteLocation)
                    Text(SQUnits.distance(meters: distance))
                        .font(SQFont.archivo(12, .bold))
                        .foregroundStyle(SQColor.label)
                        .padding(.horizontal, SQSpace.sm)
                        .padding(.vertical, SQSpace.xs)
                        .sqSurface(SQColor.surface, in: Capsule(style: .continuous))
                        .padding(SQSpace.sm)
                        .accessibilityLabel(sightOrigin.label + ". " + SQUnits.distance(meters: distance))
                }
            }
        }
    }

    private var siteCoordinate: CLLocationCoordinate2D? {
        if let core = model.details?.core, core.lat != 0 || core.lng != 0 {
            return CLLocationCoordinate2D(latitude: core.lat, longitude: core.lng)
        }
        guard site.hasValidCoordinate, let latitude = site.latitude, let longitude = site.longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// Secteurs de l'opérateur affiché. Le repli n'est PAS `site.azimuths` : sur
    /// un support partagé, la tuile n'y met que ceux du premier opérateur
    /// fusionné, et la fiche montrait donc les secteurs de SFR sous l'étiquette
    /// d'Orange le temps que le détail réponde — à chaque bascule.
    private var displayedAzimuths: [Double] {
        // Système intérieur ou distribué : aucune direction à dessiner (IOS-032).
        guard !isDistributedSystem else { return [] }
        let core = model.details?.core?.azimuts ?? []
        return core.isEmpty ? operatorAzimuths : core
    }

    private var isDistributedSystem: Bool {
        model.details?.core?.isDistributedSystem == true
    }

    /// Partage du support, qui fixe l'ordre des cônes en base 1 : le détail d'abord, la tuile
    /// tant qu'il n'a pas répondu.
    private var sectorContext: SectorOrientation.Context {
        let core = model.details?.core
        return SectorOrientation.Context(
            operatorName: selectedOperator,
            sharingType: core?.sharingKind ?? site.sharingType,
            crozonLeader: core?.crozonLeader ?? site.crozonLeader,
            isZTD: core?.isZTD ?? site.isZTD
        )
    }

    private var operatorAzimuths: [Double] {
        site.azimuths(for: selectedOperator)
    }

    /// Technologies de l'opérateur affiché.
    ///
    /// Sur un site partagé, `site.technologies` n'est pas celle de l'opérateur
    /// affiché (celle du premier opérateur du support, puis leur union) : la
    /// fiche de Bouygues (5G seule ici) affichait « 5G 4G » parce qu'un voisin a
    /// de la 4G sur le même pylône. Le détail, lui, est déjà scopé opérateur ;
    /// tant qu'il n'a pas répondu, ou s'il échoue, la tuile ne sert que si elle
    /// est sûrement à lui (`technologies(attributedTo:)`), sinon rien : une
    /// fiche vide plutôt qu'une technologie prêtée, ici comme dans l'image de
    /// partage et la visionneuse photo.
    private var displayedTechnologies: [String] {
        let core = model.details?.core?.technologies ?? []
        if !core.isEmpty { return core }
        if let scoped = model.details?.technologies, !scoped.isEmpty { return scoped }
        return site.technologies(attributedTo: selectedOperator) ?? []
    }

    // MARK: Secteurs & azimuts

    /// Le rayonnement du site : technologies, bandes, et — seulement quand les
    /// secteurs diffèrent réellement — la grille qui montre où est l'écart.
    private func sectorContent(_ details: AntennaDetails) -> AntennaSectorGridView {
        // Canada : bandes et secteurs tirés des porteuses ISED (« LTE AWS », « 5G NR 3500 »).
        let carriers = market.uppercased() == "CA" ? (details.core?.radioCarriers ?? []) : []
        let isedBands = ISEDBandFamily.siteSystems(carriers)
        return AntennaSectorGridView(
            azimuths: displayedAzimuths,
            siteBands: !isedBands.isEmpty ? isedBands
                : (details.core?.frequencyBands ?? []).isEmpty ? details.bands : (details.core?.frequencyBands ?? []),
            // Système distribué : le détail par secteur porte lui aussi des azimuts, que la
            // rose dessinerait comme des directions (IOS-032).
            sectorSystems: isDistributedSystem ? []
                : !isedBands.isEmpty ? ISEDBandFamily.sectorSystems(carriers, azimuths: displayedAzimuths)
                : details.core?.sectorSystems ?? [],
            fhBeams: details.core?.fhBeams ?? [],
            technologies: (details.core?.technologies ?? []).isEmpty ? details.technologies : (details.core?.technologies ?? []),
            projectBands: details.core?.technologiesInProject ?? [],
            antennaHeightMeters: details.core?.siteInfo.radiatingHeightMeters,
            tint: operatorColor,
            isDistributedSystem: isDistributedSystem,
            listsBands: details.core?.frequencyBlocks?.bandRows.isEmpty ?? true
        )
    }

    /// « Antennes à 26 m », la hauteur d'émission déclarée.
    private func antennaHeightText(_ details: AntennaDetails) -> String? {
        details.core?.siteInfo.radiatingHeightMeters.map { String(localized: "Antennes à \(SQUnits.height(meters: $0.rounded()))") }
    }

    // MARK: Identifiants

    /// Le registre : identité radio par secteur, faits du site, porteuses.
    @ViewBuilder
    private func identifiersTab(_ details: AntennaDetails) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            if let core = details.core {
                section("Identifiants radio") {
                    factCard { radioIdentifiersContent(core) }
                }
                section("Site") {
                    factCard { siteContent(core) }
                }
                section("Bandes par opérateur") {
                    factCard { operatorBandsContent }
                }
                section("Technique") {
                    factCard { technicalContent(core) }
                }
                if !core.radioCarriers.isEmpty {
                    NavigationLink {
                        carriersPage(core)
                    } label: {
                        HStack(spacing: SQSpace.sm2) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(SQColor.labelSecondary)
                                .frame(width: 22)
                            Text("Porteuses (\(core.radioCarriers.count))")
                                .font(SQType.callout(.semibold))
                                .foregroundStyle(SQColor.label)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(SQColor.labelTertiary)
                        }
                        .frame(minHeight: 48)
                        .padding(.horizontal, SQSpace.md)
                        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .accessibilityIdentifier("antenna.detail.carriers")
                }
            } else {
                SQNotice(message: "Aucun identifiant publié pour ce site.")
            }
        }
    }

    /// Les porteuses intéressent peu de monde et allongeaient la fiche : elles
    /// ont leur propre page.
    @ViewBuilder
    private func carriersPage(_ core: AntennaCoreDetails) -> some View {
        if core.market?.uppercased() == "CA" {
            // Contrat ISED r1 : une carte par secteur, comme la fiche Web.
            ISEDCarriersPage(sheet: .make(carriers: core.radioCarriers, azimuths: core.azimuts,
                                          datasetPublishedAt: core.datasetPublishedAt,
                                          licences: core.licences, holder: core.rawLicenseeName))
        } else {
            genericCarriersPage(core)
        }
    }

    private func genericCarriersPage(_ core: AntennaCoreDetails) -> some View {
        ScrollView {
            factCard { carriersContent(core) }
                .padding(SQSpace.lg)
        }
        .background { SQPageSurface().ignoresSafeArea() }
        .navigationTitle(Text("Porteuses"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func officialContent(_ official: OfficialSiteDetails) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            detailRow("Classe de puissance", official.powerClassText())
            detailRow("Limite de l’installation", official.installationLimitText())
            detailRow("Installation", official.installationText)
            if official.adaptivePartial {
                detailRow("Exploitation", String(localized: "Partiellement adaptative"))
            }
            detailRow("Opérateurs sur cette position", official.operatorCount.map { $0.formatted() })
            if !official.isBrussels {
                Text("Une classe et une limite réglementaire, pas une mesure du champ.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(SQColor.label)
    }

    private func factCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(SQSpace.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }

    // MARK: Mesures

    private func measuresTab(_ details: AntennaDetails) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            communityContent(details)
            if !details.nearbySpeedtests.isEmpty {
                section("Speedtests proches") {
                    speedtestsContent(details)
                }
            }
            SQNotice(message: "Ces données radio viennent des mesures faites avec l’app Android et de sources publiques : un iPhone ne peut pas les relever.")
        }
    }

    private func communityContent(_ details: AntennaDetails) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: SQSpace.sm),
                            count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
        return VStack(alignment: .leading, spacing: SQSpace.md) {
            LazyVGrid(columns: columns, spacing: SQSpace.sm) {
                measureTile("Validations",
                            (details.validationsCount ?? (site.validationCount > 0 ? site.validationCount : nil)).map(String.init),
                            ink: true)
                measureTile("Mesures", details.signalStats.map { "\($0.measurementCount)" })
                measureTile("RSRP moyen", details.signalStats?.avgRsrp.map { "\(Int($0.rounded()))" }, unit: "dBm")
                measureTile("Speedtests", details.speedtestsCount.map(String.init))
            }
            // SITE-SIGNAL-1 : un support sans cellule rattachée renvoie count 0 et des moyennes
            // nulles ; sans ce garde, la carte resterait affichée vide.
            if let stats = details.signalStats, stats.measurementCount > 0 {
                factCard {
                    VStack(spacing: SQSpace.sm) {
                        detailRow("RSRQ moyen", SignalFormatters.db(stats.avgRsrq))
                        detailRow("SNR moyen", SignalFormatters.db(stats.avgSnr))
                        detailRow("TAC", stats.tac)
                        detailRow("Dernière mesure", SignalFormatters.date(stats.lastMeasurement, includingTime: true, relative: true))
                    }
                }
            }
        }
        .foregroundStyle(SQColor.label)
    }

    /// Tuile chiffrée ; la première (`ink`) est en encre, comme sur le web.
    private func measureTile(_ label: String, _ value: String?, unit: String? = nil, ink: Bool = false) -> some View {
        SQStatTile(label: label, value: value ?? "—", unit: value == nil ? nil : unit)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(SQSpace.sm2)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .environment(\.colorScheme, ink ? (colorScheme == .dark ? .light : .dark) : colorScheme)
            .sqSurface(ink ? SQColor.label : SQColor.surface,
                       in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }

    private func siteContent(_ core: AntennaCoreDetails) -> some View {
        VStack(alignment: .leading, spacing: 12) {
                copyableRow("Numéro du support", core.supId, id: "supId")
                // Le libellé suit le régulateur du marché : « Code ANFR » devant un
                // identifiant ISED ou OFCOM serait faux.
                copyableRow(core.registryLabel, core.anfrCode.isEmpty ? nil : core.anfrCode,
                            term: !core.isCustomSite && ["FR", "DROM"].contains(core.market?.uppercased() ?? "") ? .anfr : nil,
                            id: "registry")
                // N° de site ARCEP de chaque opérateur du support, à copier (demande d'Alexandre du 24/11) ;
                // seulement les numéros publiés, « non publié » reste lisible dans Radio et Bandes.
                ForEach(supportOperatorsActiveFirst, id: \.self) { op in
                    if case .some(.some(let number)) = operatorSiteNumber(op) {
                        copyableRow(String(localized: "N° ARCEP \(shortOperatorLabel(op))"), number, id: "arcep.\(op)")
                    }
                }
                // « France » plutôt que « FR ».
                detailRow("Marché", core.market.map { Locale.current.localizedString(forRegionCode: $0) ?? $0 })
                detailRow(core.localityLabel, core.localityValue)
                // Valeur du serveur (code INSEE), jamais déduite du code postal ; France et DROM seulement.
                if !core.isCustomSite, ["FR", "DROM"].contains(core.market?.uppercased() ?? "") {
                    detailRow("Département", core.department?.label)
                }
                detailRow("Adresse", core.address)
                detailRow("Partage", sharingDescription(core), term: .siteSharing)
                if leaderReport != nil {
                    // Demande d'Alexandre : l'opérateur porteur d'un site partagé se
                    // corrige depuis la fiche même, sans chercher le bon type.
                    Button {
                        Haptics.light()
                        if isGuest { return openSignIn() }
                        reportInitialType = .incorrectLeader
                        showReportSheet = true
                    } label: {
                        Label("Opérateur porteur erroné ? Le signaler", systemImage: "exclamationmark.bubble")
                            .font(SQType.caption)
                            .frame(minHeight: 44, alignment: .leading)
                    }
                    .tint(SQColor.accentInk)
                    .accessibilityIdentifier("antenna.report.leader")
                }
                coordinatesRow(core)
        }
        .foregroundStyle(SQColor.label)
    }

    /// Coordonnées copiables (IOS-037, comme Android) : « 46.94218, 2.47031 », point décimal et
    /// cinq décimales quelle que soit la langue, pour coller dans une autre app.
    private func coordinatesRow(_ core: AntennaCoreDetails) -> some View {
        copyableRow("Coordonnées", Self.posixCoordinates(lat: core.lat, lng: core.lng), id: "coordinates")
    }

    /// Ligne de la fiche qu'un appui copie : la valeur part dans le presse-papiers, l'icône passe à
    /// la coche deux secondes et VoiceOver annonce « Copié ». Le ⓘ du glossaire reste à part.
    @ViewBuilder
    private func copyableRow(_ label: String, _ value: String?, term: SQTerm? = nil, id: String) -> some View {
        let normalized = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !normalized.isEmpty, normalized != "—" {
            HStack(alignment: .firstTextBaseline, spacing: SQSpace.xs) {
                // Un geste plutôt qu'un `Button` : dans un bouton, la ligne coupait son libellé en deux.
                SQFactRow(label: label, value: normalized,
                          accessorySystemImage: copiedField == id ? "checkmark" : "doc.on.doc")
                    .contentShape(Rectangle())
                    .onTapGesture { copy(normalized, field: id) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { copy(normalized, field: id) }
                    .accessibilityHint(Text("Touche pour copier"))
                    .accessibilityIdentifier("antenna.detail.copy.\(id)")
                if let term {
                    SQInfoButton(term: term)
                }
            }
        }
    }

    private func copy(_ text: String, field: String) {
        Haptics.light()
        UIPasteboard.general.string = text
        copiedField = field
        UIAccessibility.post(notification: .announcement, argument: String(localized: "Copié"))
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copiedField == field { copiedField = nil }
        }
    }

    nonisolated static func posixCoordinates(lat: Double, lng: Double) -> String {
        String(format: "%.5f, %.5f", locale: Locale(identifier: "en_US_POSIX"), lat, lng)
    }

    /// Les dates du site, sans répétition.
    ///
    /// Quatre champs décrivent le même cycle de vie par deux chemins : la date de
    /// mise en service administrative de la station (`SUP_STATION`) et la date du
    /// premier émetteur allumé (observatoire ANFR) tombent presque toujours le
    /// même jour, ce qui affichait deux lignes identiques. On ne garde qu'une
    /// occurrence de chaque date, dans l'ordre chronologique du cycle.
    private func lifecycleDates(_ core: AntennaCoreDetails) -> [(String, String)] {
        let candidates: [(String, String?)] = [
            (String(localized: "Implantation"), core.siteInfo.implantationDate),
            (String(localized: "Mise en service"), core.siteInfo.commissioningDate ?? core.siteInfo.firstActivation),
            (String(localized: "Première activation"), core.siteInfo.firstActivation),
            (String(localized: "Dernière évolution"), core.siteInfo.lastCommissioned),
        ]
        var seen = Set<String>()
        var result: [(String, String)] = []
        for (label, raw) in candidates {
            guard let formatted = SignalFormatters.date(raw), seen.insert(formatted).inserted else { continue }
            result.append((label, formatted))
        }
        return result
    }

    private func technicalContent(_ core: AntennaCoreDetails) -> some View {
        VStack(alignment: .leading, spacing: 12) {
                detailRow("Technologies", networkVocabulary.labels(core.technologies).joined(separator: " / "))
                if !core.technologiesInProject.isEmpty {
                    // Déclaré à l'ANFR mais pas allumé : la distinction n'était
                    // visible que sur le site web.
                    detailRow("En projet", core.technologiesInProject.joined(separator: " · "))
                }
                detailRow("Bandes", core.frequencyBands.joined(separator: " / "), term: .band)
                // Une bande ajoutée par une correction se signale bande par bande (comme le Web).
                ForEach(core.corrections?.addedBands(operator: selectedOperator) ?? [], id: \.self) { band in
                    CorrectedBySignalQuestMark(band: band)
                }
                // Liste entière : une coupure muette faisait croire à moins de secteurs.
                detailRow("Azimuts", core.isDistributedSystem ? nil
                          : core.azimuts.map { "\(AntennaAzimuth.degrees($0))°" }.joined(separator: " · "), term: .azimuth,
                          corrected: corrected(core, operatorField: "azimuths"))
                detailRow("Support", core.siteInfo.supportType ?? core.technical.supportType,
                          corrected: core.corrections?.supportField("nature") == true)
                // `supportHeight` est une chaîne brute du registre (« 29,5 », « 4 ») :
                // l'afficher telle quelle donnait une hauteur sans unité.
                detailRow(
                    "Hauteur support",
                    core.siteInfo.displayedSupportHeightMeters.map { SQUnits.height(meters: $0) },
                    corrected: core.corrections?.supportField("height") == true
                )
                // Hauteur des antennes elles-mêmes, par génération (IOS-037, comme Android).
                detailRow("Hauteur antennes 4G", core.siteInfo.antennaHeight4g.map { SQUnits.height(meters: $0) },
                          corrected: corrected(core, operatorField: "antennaHeight"))
                detailRow("Hauteur antennes 5G", core.siteInfo.antennaHeight5g.map { SQUnits.height(meters: $0) },
                          corrected: corrected(core, operatorField: "antennaHeight"))
                detailRow("Types d'antennes", core.siteInfo.antennaTypes.joined(separator: " · "),
                          corrected: corrected(core, operatorField: "antennaTypes"))
                detailRow("Propriétaire", core.siteInfo.supportOwner ?? core.rawLicenseeName,
                          corrected: core.corrections?.supportField("owner") == true)
                detailRow("Secteurs", core.siteInfo.sectorCount.map(String.init), term: .sector)
                // « Oui » ne disait rien : ni combien, ni où. Quand le registre
                // publie les directions, on les donne ; sinon on garde le seul
                // fait connu, mais formulé — pas en booléen.
                detailRow(
                    "Faisceau hertzien",
                    core.fhBeams.isEmpty
                        ? core.technical.hasFh.map { $0 ? String(localized: "Oui, direction non publiée") : String(localized: "Aucun") }
                        : core.fhBeams.map { "\(AntennaAzimuth.degrees($0.azimuth))°" }.joined(separator: " · ")
                )
                detailRow("Statut", core.displayStatus, corrected: corrected(core, operatorField: "status"))
                ForEach(lifecycleDates(core), id: \.0) { label, value in
                    detailRow(label, value)
                }
                detailRow("Dernière mise à jour", SignalFormatters.date(core.siteInfo.lastUpdated, relative: true))
                // Belgique, Suisse : le régulateur publie la position et
                // l'opérateur, mais ni hauteur, ni secteurs, ni azimuts. Le dire
                // évite que la fiche passe pour un chargement raté.
                // Le registre canadien publie hauteurs, secteurs et azimuts (porteuses) :
                // la note ne vaut plus pour lui, sauf sur un site relevé par un membre.
                if !core.hasStructuralData,
                   core.market?.uppercased() != "CA" || core.isCustomSite || customSite != nil {
                    Text(registryCoverageNote(for: core))
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 2)
                }
        }
        .foregroundStyle(SQColor.label)
    }

    /// Note de couverture du registre, nommé quand on le connaît : « le régulateur »
    /// tout court laisserait croire à une limite de l'app.
    private func registryCoverageNote(for core: AntennaCoreDetails) -> String {
        // Un site relevé sur le terrain n'a pas de registre derrière lui : parler
        // du régulateur local ici serait faux.
        if core.isCustomSite || customSite != nil {
            return String(localized: "Site relevé sur le terrain par un membre : sa position et ses identifiants viennent d'un relevé, pas d'un registre. Hauteur, secteurs et azimuts ne sont donc pas connus.")
        }
        let registry: String
        switch core.market?.uppercased() {
        case "BE": registry = String(localized: "Le registre belge (BIPT)")
        case "CH": registry = String(localized: "Le registre suisse (OFCOM)")
        default: registry = String(localized: "Le registre de ce pays")
        }
        return String(localized: "\(registry) publie la position et l'exploitant, mais ni hauteur, ni secteurs, ni azimuts : ces lignes resteront vides tant que la source ne les donnera pas.")
    }

    private func radioIdentifiersContent(_ core: AntennaCoreDetails) -> some View {
        AntennaRadioIdentifiersView(
            identifiers: core.cellIdentifiers,
            azimuths: displayedAzimuths,
            tint: operatorColor,
            operatorName: selectedOperator,
            sectorContext: sectorContext
        )
        .foregroundStyle(SQColor.label)
    }

    private func carriersContent(_ core: AntennaCoreDetails) -> some View {
        VStack(alignment: .leading, spacing: 12) {
                        ForEach(core.radioCarriers) { carrier in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    SQEditorialTag(text: carrier.bandLabel ?? carrier.technology ?? String(localized: "Radio"), color: SQBrand.techColor(carrier.technology ?? ""))
                                    Spacer()
                                    Text(carrier.source ?? String(localized: "Officiel"))
                                        .font(SQType.micro)
                                        .foregroundStyle(SQColor.labelSecondary)
                                }
                                detailRow("Fréquences", [carrier.txFrequencyMhz.map { "\(AntennaRadioCarrier.number($0)) MHz TX" }, carrier.rxFrequencyMhz.map { "\(AntennaRadioCarrier.number($0)) MHz RX" }].compactMap { $0 }.joined(separator: " · "))
                                detailRow("Bande passante", carrier.bandwidthMhz.map { "\(AntennaRadioCarrier.number($0)) MHz" })
                                detailRow("Bande passante utile", carrier.effectiveDownlinkBandwidthMhz.map { "\(AntennaRadioCarrier.number($0)) MHz" })
                                detailRow("Part en réception", carrier.downlinkAllocationPercent.map { "\(Int($0.rounded())) %" })
                                detailRow("Puissance", carrier.txPowerDbm.map { "\(AntennaRadioCarrier.number($0)) dBm" })
                                detailRow("Secteur", [carrier.sectorAzimuthDeg.map { "\(AntennaAzimuth.degrees($0))°" }, carrier.sectorBeamwidthDeg.map { String(localized: "ouverture \(Int($0.rounded()))°") }, carrier.antennaType].compactMap { $0 }.joined(separator: " · "))
                                detailRow("Identifiants de cellule", carrier.cellIds.joined(separator: " · "), term: .cellIdentifiers)
                                detailRow("Identifiants physiques (PCI)", carrier.physicalIds.joined(separator: " · "))
                                detailRow("Mise à jour", SignalFormatters.date(carrier.dateLastChanged))
                            }
                            .padding(.vertical, 8)
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(SQColor.separator).frame(height: 1).opacity(0.5)
                            }
                        }
        }
        .foregroundStyle(SQColor.label)
    }

    /// Débit en gras, le reste en dessous, la technologie à droite.
    private func speedtestsContent(_ details: AntennaDetails) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(details.nearbySpeedtests.prefix(5).enumerated()), id: \.element.id) { index, speed in
                HStack(spacing: SQSpace.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(SQUnits.throughputValue(mbps: speed.downloadMbps))
                                .font(SQFont.display(17, .heavy))
                                .monospacedDigit()
                                .foregroundStyle(SQColor.label)
                            Text(SQUnits.throughputUnit(mbps: speed.downloadMbps))
                                .font(SQType.caption(.semibold))
                                .foregroundStyle(SQColor.labelSecondary)
                        }
                        Text(speedtestCaption(speed, hourPrecision: details.nearbySpeedtestsHourPrecision))
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let tech = speed.tech, !tech.isEmpty {
                        MapTechTag(technology: tech, label: tech)
                    }
                }
                .frame(minHeight: 50)
                .accessibilityElement(children: .combine)
                .overlay(alignment: .top) {
                    if index > 0 { Rectangle().fill(SQColor.separator).frame(height: 1) }
                }
            }
        }
        .padding(.horizontal, SQSpace.md)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }

    /// « ↑ 41 Mb/s · 22 ms · hier » sous le débit descendant.
    private func speedtestCaption(_ speed: NearbySpeedtest, hourPrecision: Bool) -> String {
        var parts: [String] = []
        if speed.uploadMbps != nil { parts.append("↑ " + SignalFormatters.speed(speed.uploadMbps)) }
        if speed.pingMs != nil { parts.append(SignalFormatters.ms(speed.pingMs)) }
        if hourPrecision, let date = speed.timestamp.flatMap(SQDateParsing.parse) {
            parts.append(SignalFormatters.approximateDate(date))
        } else if let date = SignalFormatters.date(speed.timestamp, includingTime: true, relative: true) {
            parts.append(date)
        }
        return parts.joined(separator: " · ")
    }

    /// « Ajouter une photo » en tête, puis la galerie en grille de trois.
    private func photosContent(_ details: AntennaDetails) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: SQSpace.xs2), count: 3)
        return VStack(alignment: .leading, spacing: SQSpace.md) {
            addPhotoContent
            if details.photos.isEmpty {
                SQNotice(message: "Aucune photo de ce site pour l’instant. La tienne sera la première.")
            } else {
                LazyVGrid(columns: columns, spacing: SQSpace.xs2) {
                    ForEach(details.photos) { photo in
                        Button {
                            Haptics.light()
                            viewerPhoto = photo
                        } label: {
                            Color.clear
                                .aspectRatio(1, contentMode: .fit)
                                .overlay {
                                    RemoteImage(url: photo.thumbnailUrl ?? photo.imageUrl, maxDimension: 240, contentMode: .fill, showsFailureUI: true) {
                                        SQColor.surfaceMuted
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Photo du site, toucher pour agrandir")
                    }
                }
            }
        }
        .foregroundStyle(SQColor.label)
    }

    /// « single », « crozon » et « zb » s'affichaient tels que le serveur les
    /// envoie (TRX-26).
    private func sharingDescription(_ core: AntennaCoreDetails) -> String? {
        switch core.sharingKind?.lowercased() {
        case "crozon":
            guard let leader = core.crozonLeader else { return String(localized: "Réseau partagé SFR et Bouygues Telecom (Crozon)") }
            return String(localized: "Réseau partagé SFR et Bouygues Telecom (Crozon), opéré par \(photoOperatorLabel(leader))")
        case "zb":
            guard let leader = core.zbLeader else { return String(localized: "Zone blanche partagée") }
            return String(localized: "Zone blanche partagée, opérée par \(photoOperatorLabel(leader))")
        case "mutualise":
            // Métro, tunnels, gares : une antenne pour plusieurs opérateurs,
            // chacun avec son propre eNB.
            let names = core.mutualiseOperators.map(photoOperatorLabel)
            guard !names.isEmpty else { return String(localized: "Antenne mutualisée entre opérateurs") }
            return String(localized: "Mutualisée : \(names.formatted(.list(type: .and)))")
        default:
            return Self.sharingLabel(kind: core.sharingKind)
        }
    }

    /// Types de partage sans opérateur porteur. Un type que l'app ne connaît pas encore ne
    /// s'affiche pas : la fiche montrait la valeur brute du serveur (« ztd_same_support », IOS-056).
    nonisolated static func sharingLabel(kind: String?) -> String? {
        switch kind?.lowercased() {
        case "single": return String(localized: "Non partagé")
        // Plusieurs opérateurs sur le même support, chacun avec ses antennes (pas de réseau partagé).
        case "same_support": return String(localized: "Même support, réseaux séparés")
        case "ztd_same_support": return String(localized: "Même support en zone très dense, réseaux séparés")
        default: return nil
        }
    }

    /// Ligne à points de conduite ; une valeur vide masque la ligne. `term` :
    /// ⓘ du glossaire à côté du libellé.
    @ViewBuilder
    private func detailRow(_ label: String, _ value: String?, term: SQTerm? = nil, corrected: Bool = false) -> some View {
        let normalized = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !normalized.isEmpty, normalized != "—" {
            if let term {
                HStack(alignment: .firstTextBaseline, spacing: SQSpace.xs) {
                    SQFactRow(label: label, value: normalized)
                    SQInfoButton(term: term)
                }
            } else {
                SQFactRow(label: label, value: normalized)
            }
            // Décision Q3 (25/11) : la valeur corrigée par l'équipe se signale sous sa rangée.
            if corrected {
                CorrectedBySignalQuestMark()
            }
        }
    }

    /// Un champ de l'opérateur affiché corrigé par l'équipe (`corrections.byOperator`).
    private func corrected(_ core: AntennaCoreDetails, operatorField field: String) -> Bool {
        core.corrections?.field(field, operator: selectedOperator) == true
    }
}

/// La mention discrète « corrigé par SignalQuest » (support-correction lot 2, décision Q3 du
/// 25/11, comme le Web) : sous la rangée corrigée, ou sous les bandes pour une bande ajoutée.
/// Un toucher dit d'où vient la valeur. Jamais le mot « ANFR ».
struct CorrectedBySignalQuestMark: View {
    var band: String? = nil
    @State private var explains = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// La coche suit la taille du texte (10 pt à la taille par défaut).
    @ScaledMetric(relativeTo: .caption) private var checkSize: CGFloat = 10

    var body: some View {
        let alignment: HorizontalAlignment = dynamicTypeSize.isAccessibilitySize ? .leading : .trailing
        VStack(alignment: alignment, spacing: SQSpace.xxs) {
            Button {
                explains.toggle()
            } label: {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: "checkmark")
                        .font(.system(size: checkSize, weight: .bold))
                }
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Cette valeur a été vérifiée et corrigée par l’équipe SignalQuest."))
            .accessibilityIdentifier("antenna.corrected")
            if explains {
                Text("Cette valeur a été vérifiée et corrigée par l’équipe SignalQuest.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
    }

    private var title: String {
        guard let band else { return String(localized: "corrigé par SignalQuest") }
        return String(localized: "\(band) corrigé par SignalQuest")
    }
}

/// Éventail des azimuts dessiné en Canvas : chaque secteur est un cône
/// orienté selon son azimut (0° = nord), coloré avec la couleur opérateur.
struct AzimuthFanView: View {
    let azimuths: [Double]
    /// Faisceaux hertziens : mêmes directions, tout autre métier. Un secteur
    /// arrose un quartier, un FH vise une seule antenne à des kilomètres. Les
    /// dessiner en cône coloré comme les autres laisserait croire à de la
    /// couverture ; les taire laissait un pylône dont on ne comprend pas la
    /// moitié des paraboles.
    var fhAzimuths: [Double] = []
    let color: Color

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2 - 20
            guard radius > 10 else { return }

            // Cercle boussole
            let circle = Path(ellipseIn: CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            ))
            context.stroke(circle, with: .color(color.opacity(0.25)), lineWidth: 1)

            // Repère nord (à l'intérieur du cercle pour ne pas gêner les étiquettes)
            context.draw(
                Text("N")
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundColor(Color.secondary),
                at: CGPoint(x: center.x, y: center.y - radius + 11)
            )

            // Secteurs : faisceau ~65°, même convention que les marqueurs carte
            // (azimut 0° = nord, sens horaire). Tous dessinés : le texte annonce leur nombre.
            for azimuth in azimuths {
                let halfBeam = 32.5
                let start = Angle.degrees(azimuth - 90 - halfBeam)
                let end = Angle.degrees(azimuth - 90 + halfBeam)
                var wedge = Path()
                wedge.move(to: center)
                wedge.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
                wedge.closeSubpath()
                context.fill(wedge, with: .color(color.opacity(0.18)))
                context.stroke(wedge, with: .color(color.opacity(0.6)), lineWidth: 1)

                // Trait central + étiquette d'angle au-delà du cercle
                let radians = (azimuth - 90) * .pi / 180
                var line = Path()
                line.move(to: center)
                line.addLine(to: CGPoint(
                    x: center.x + CGFloat(cos(radians)) * radius,
                    y: center.y + CGFloat(sin(radians)) * radius
                ))
                context.stroke(line, with: .color(color.opacity(0.9)), lineWidth: 1.4)
                context.draw(
                    Text("\(AntennaAzimuth.degrees(azimuth))°")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(color),
                    at: CGPoint(
                        x: center.x + CGFloat(cos(radians)) * (radius + 12),
                        y: center.y + CGFloat(sin(radians)) * (radius + 12)
                    )
                )
            }

            // Faisceaux hertziens : une aiguille, pas un cône. Un trait fin qui
            // part du centre, franchit le cercle — le lien continue bien au-delà
            // du site — et se termine par une courte barre perpendiculaire : la
            // parabole vue de côté. Aucune icône, juste la géométrie du bond.
            for azimuth in fhAzimuths {
                let radians = (azimuth - 90) * .pi / 180
                let dx = CGFloat(cos(radians))
                let dy = CGFloat(sin(radians))
                let tip = CGPoint(x: center.x + dx * (radius + 7), y: center.y + dy * (radius + 7))

                var needle = Path()
                needle.move(to: CGPoint(x: center.x + dx * 5, y: center.y + dy * 5))
                needle.addLine(to: tip)
                context.stroke(
                    needle,
                    with: .color(color.opacity(0.75)),
                    style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [3, 2.5])
                )

                // La barre du bout, perpendiculaire à l'axe : elle donne
                // l'échelle du trait et le distingue au premier coup d'œil.
                var dish = Path()
                dish.move(to: CGPoint(x: tip.x - dy * 4.5, y: tip.y + dx * 4.5))
                dish.addLine(to: CGPoint(x: tip.x + dy * 4.5, y: tip.y - dx * 4.5))
                context.stroke(
                    dish,
                    with: .color(color.opacity(0.85)),
                    style: StrokeStyle(lineWidth: 1.6, lineCap: .round)
                )
            }

            // Point central (le support)
            let dot = Path(ellipseIn: CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7))
            context.fill(dot, with: .color(color))
        }
        .accessibilityLabel(fhAzimuths.isEmpty
            ? Text("Éventail des azimuts des secteurs")
            : Text("Éventail des azimuts : \(azimuths.count) secteurs et \(fhAzimuths.count) faisceaux hertziens"))
    }
}

/// Les quatre onglets de la fiche antenne. La discussion d'un opérateur est une ligne de l'Essentiel.
enum AntennaDetailTab: Hashable, CaseIterable {
    case essential, identifiers, measures, photos
}

/// Où en est la fiche ouverte sur la carte : plier ou déplier l'iPhone la fait passer de la feuille au
/// panneau, donc la recrée ; elle reprend l'onglet et l'opérateur qu'on regardait.
@MainActor
final class AntennaSheetPlace {
    private(set) var siteId: String?
    var tab: AntennaDetailTab = .essential
    var operatorName: String?
    /// La fiche affichée est le panneau de côté, et non la feuille.
    var isInPanel = false

    /// Une autre fiche, ou plus aucune, repart de l'Essentiel ; la même garde sa place.
    func open(_ siteId: String?) {
        guard siteId != self.siteId else { return }
        self.siteId = siteId
        tab = .essential
        operatorName = nil
    }
}

/// Un fait du bloc « Ce que la communauté sait » et l'onglet qu'il ouvre.
struct AntennaCommunityFact: Equatable {
    enum Tab: Equatable {
        case identifiers, photos, measures

        fileprivate var detailTab: AntennaDetailTab {
            switch self {
            case .identifiers: return .identifiers
            case .photos: return .photos
            case .measures: return .measures
            }
        }

        var title: String {
            switch self {
            case .identifiers: return String(localized: "Identification")
            case .photos: return String(localized: "Photos")
            case .measures: return String(localized: "Mesures")
            }
        }

        var hint: String {
            switch self {
            case .identifiers: return String(localized: "Ouvre l’onglet Identifiants")
            case .photos: return String(localized: "Ouvre l’onglet Photos")
            case .measures: return String(localized: "Ouvre l’onglet Mesures")
            }
        }
    }

    /// La phrase entière, que lit VoiceOver.
    let text: String
    /// À droite du titre de sa ligne ; `nil` : la phrase entière.
    var value: String? = nil
    /// Identifié par la communauté : coche verte, comme la pastille du Web.
    let validated: Bool
    let tab: Tab
}

/// Historique ANFR complet d'un support, ouvert depuis la fiche (IOS-037, comme l'onglet
/// historique du Web) : la même frise que l'écran ANFR, sur les données déjà chargées.
struct AntennaAnfrHistorySheet: View {
    let history: ANFRSiteHistory
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(history.entries.enumerated()), id: \.element.id) { index, entry in
                        ANFRTimelineRow(entry: entry, isFirst: index == 0,
                                        isLast: index == history.entries.count - 1, isShownOnMap: false)
                    }
                }
                .padding(SQSpace.lg)
            }
            .background { SQPageSurface().ignoresSafeArea() }
            .navigationTitle("Historique des modifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }
}

/// Les liens de l'Essentiel en une carte : identification, photos, mesures, discussion et dernier
/// changement ANFR. Le titre à gauche, ce qu'on en sait à droite (dessous s'il n'y a pas la place).
struct AntennaLinksCard: View {
    let facts: [AntennaCommunityFact]
    let onOpenFact: (AntennaCommunityFact.Tab) -> Void
    /// `nil` : compteur pas encore lu, ou lecture en échec.
    let discussionCount: Int?
    /// `nil` : pas de discussion sans opérateur choisi.
    let onOpenDiscussion: (() -> Void)?
    let latestChange: String?
    /// Relevés de l'historique ANFR du support ; la ligne ne s'ouvre qu'au-delà d'un.
    let historyCount: Int
    let onOpenHistory: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                AntennaLinkRow(title: fact.tab.title, value: fact.value ?? fact.text, spoken: fact.text,
                               validated: fact.validated, hint: fact.tab.hint) { onOpenFact(fact.tab) }
            }
            if let onOpenDiscussion {
                AntennaLinkRow(title: String(localized: "antenna.tab.discussion"), value: Self.countText(discussionCount),
                               action: onOpenDiscussion)
                    .accessibilityIdentifier("antenna.detail.discussion")
            }
            if let latestChange {
                AntennaLinkRow(title: String(localized: "Dernier changement ANFR"), value: latestChange,
                               hint: historyCount > 1 ? String(localized: "Voir tout l’historique (\(historyCount) relevés)") : nil,
                               action: historyCount > 1 ? onOpenHistory : nil)
                    .accessibilityIdentifier("antenna.detail.latestChange")
            }
        }
        // Le filet du haut de la première ligne se confond avec le bord de la carte.
        .padding(.top, -1)
        .padding(.horizontal, SQSpace.md)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("antenna.detail.community")
    }

    /// « Aucun message », « 1 message », « 12 messages » ; rien tant que le nombre est inconnu : un
    /// échec de lecture n'écrit jamais « aucun message ».
    nonisolated static func countText(_ count: Int?) -> String? {
        guard let count else { return nil }
        switch count {
        case ..<1: return String(localized: "Aucun message")
        case 1: return String(localized: "\(count) message")
        default: return String(localized: "\(count) messages")
        }
    }
}

private struct AntennaLinkRow: View {
    let title: String
    let value: String?
    /// Ce que lit VoiceOver à la place de `value`.
    var spoken: String? = nil
    var validated = false
    var hint: String? = nil
    let action: (() -> Void)?

    var body: some View {
        if let action {
            Button {
                Haptics.selection()
                action()
            } label: { row }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityHint(Text(verbatim: hint ?? ""))
        } else {
            row
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: label))
        }
    }

    private var label: String { [title, spoken ?? value].compactMap { $0 }.joined(separator: ", ") }

    private var row: some View {
        HStack(spacing: SQSpace.sm) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: SQSpace.sm) {
                    titleText.lineLimit(1).fixedSize()
                    Spacer(minLength: SQSpace.sm)
                    valueLine.lineLimit(1).fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    titleText
                    valueLine
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if action != nil {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SQColor.labelTertiary)
            }
        }
        .padding(.vertical, SQSpace.sm)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .contentShape(Rectangle())
        .overlay(alignment: .top) { Rectangle().fill(SQColor.separator).frame(height: 1) }
    }

    private var titleText: some View {
        Text(verbatim: title).font(SQType.body).foregroundStyle(SQColor.label)
    }

    @ViewBuilder
    private var valueLine: some View {
        if let value {
            HStack(spacing: SQSpace.xs) {
                if validated {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(SQColor.success)
                }
                Text(verbatim: value)
                    .font(SQType.subhead)
                    .foregroundStyle(SQColor.labelSecondary)
                    .multilineTextAlignment(.leading)
            }
        }
    }
}

/// Points de conduite entre la génération et ses bandes (BANDES-OP).
private struct BandLeaderLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

/// Barre épinglée de la fiche antenne (lot 1e). Au repos, transparente : ses boutons tombent
/// à côté du titre, à la place qu'ils avaient dans l'en-tête. Quand le titre passe dessous,
/// elle prend le fond de la feuille, un petit titre et un fondu, comme la barre Halo des pages
/// (`SQTopBar`) ; la croix reste à droite, comme sur toutes les feuilles.
private struct AntennaPinnedBar<Actions: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sqUsesLiquidGlass) private var usesGlass
    @Environment(\.sqInSheet) private var inSheet
    let title: String
    @ObservedObject var state: SQPageBarState
    @ViewBuilder let actions: Actions

    /// Sur une feuille vitrée, un fond opaque ferait une bande noire : le contenu s'efface
    /// de lui-même sous la barre (`AntennaScrollEdges`).
    private var showsFill: Bool { state.titleIsUnderBar && !(usesGlass && inSheet) }

    var body: some View {
        HStack(spacing: SQSpace.sm) {
            // Posé seulement quand il se voit : masqué, il resterait un nœud lu par l'audit.
            if state.titleIsUnderBar {
                Text(verbatim: title)
                    .font(SQType.heading)
                    .foregroundStyle(SQColor.label)
                    .lineLimit(1)
                    .transition(.opacity)
                    // Le grand titre du contenu reste celui que lit VoiceOver.
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            actions
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.top, SQSpace.lg)
        .padding(.bottom, SQSpace.sm)
        .background {
            if showsFill {
                SQColor.bg
            } else if state.titleIsUnderBar {
                // Le contenu effacé sous la barre ne se touche pas.
                Color.clear.contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottom) {
            if showsFill {
                LinearGradient(colors: [SQColor.bg, SQColor.bg.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: SQTopBar<EmptyView>.fadeHeight)
                    .offset(y: SQTopBar<EmptyView>.fadeHeight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        // La barre commence en haut du défilement : sa hauteur suffit, dans le repère où
        // l'en-tête mesure son titre. En coordonnées d'écran, la feuille qui monte à l'ouverture
        // laissait une mesure périmée, et la barre se croyait défilée (retour d'Alexandre du 25/12).
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { state.update(barBottom: geo.size.height) }
                .onChangeCompat(of: geo.size.height) { _, height in state.update(barBottom: height) }
        })
        .animation(reduceMotion ? nil : SQMotion.snappy, value: state.titleIsUnderBar)
    }
}

/// Repère du défilement de la fiche et, sur une feuille vitrée, ses bords : le contenu s'efface
/// sous la barre du haut et sous celle du bas, sans fond posé sur le verre.
private struct AntennaScrollEdges: ViewModifier {
    @ObservedObject var state: SQPageBarState
    let bottomBarHeight: CGFloat
    @Environment(\.sqUsesLiquidGlass) private var usesGlass
    @Environment(\.sqInSheet) private var inSheet

    @ViewBuilder
    func body(content: Content) -> some View {
        if usesGlass && inSheet {
            content
                .coordinateSpace(name: AntennaDetailHeaderSpace.scroll)
                .mask { edges }
        } else {
            content.coordinateSpace(name: AntennaDetailHeaderSpace.scroll)
        }
    }

    private var edges: some View {
        VStack(spacing: 0) {
            if state.titleIsUnderBar {
                Color.clear.frame(height: state.barBottom)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: SQTopBar<EmptyView>.fadeHeight)
            }
            Color.black
            if bottomBarHeight > 0 {
                // Effacé avant les boutons : le contenu ne se lit pas coupé à leur bord.
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: SQSpace.xxl)
                Color.clear.frame(height: max(0, bottomBarHeight - SQSpace.sm))
            }
        }
        // Sans barre du bas, le contenu va jusqu'au bord de l'écran.
        .ignoresSafeArea(edges: bottomBarHeight > 0 ? [.top, .horizontal] : .all)
    }
}
