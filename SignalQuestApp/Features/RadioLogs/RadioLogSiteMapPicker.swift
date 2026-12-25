import CoreLocation
import MapKit
import SwiftUI

private typealias M = RadioLogsMetrics
private typealias P = RadioLogsPalette

extension AndroidCommunitySiteMarker {
    /// Fabrique un marqueur à partir d'un relevé du journal, pour pré-remplir la création d'un
    /// site communautaire.
    ///
    /// Le type porte un `init(from decoder:)` sur mesure, donc Swift ne synthétise aucun
    /// initialiseur mémberwise — d'où celui-ci. Il ne renseigne QUE ce que le journal sait, et
    /// laisse le reste vide : inventer des statistiques d'observation ou une cellule précise
    /// ferait passer une déduction pour une mesure.
    ///
    /// La cellule reste volontairement absente : un nœud du journal en porte plusieurs, en
    /// choisir une serait arbitraire. Le serveur vérifie de toute façon la cohérence sur le
    /// NŒUD (eNB/gNB), pas sur le secteur.
    init(fromRadioLog site: RadioLogSite, latitude: Double, longitude: Double, operatorKey: String?) {
        self.init(
            id: "radiolog:\(site.id)",
            candidateKey: nil,
            candidateKind: "observed_cell",
            marketCode: nil,
            operatorKey: operatorKey,
            networkGroupKey: nil,
            radioNodeType: site.kind == .gnb ? "gnb" : "enb",
            enb: site.kind == .enb ? site.node : nil,
            gnb: site.kind == .gnb ? site.node : nil,
            cellId: nil,
            ci: nil,
            pci: nil,
            tac: nil,
            earfcn: site.earfcn,
            nrarfcn: nil,
            band: site.band,
            mcc: site.mcc.flatMap(Int.init),
            mnc: site.mnc.flatMap(Int.init),
            firstObservedAt: site.firstSeenAt,
            lat: latitude,
            lng: longitude,
            radiusMeters: nil,
            confidenceScore: nil,
            confidenceLevel: nil,
            observationCount: site.logCount,
            distinctUserCount: nil,
            medianAccuracyMeters: nil,
            lastObservedAt: site.lastSeenAt
        )
    }
}

/// « Choisir une autre antenne sur la carte ».
///
/// Les propositions du serveur couvrent le cas courant, pas tous les cas : un
/// site relevé depuis une position bruitée, une antenne récente absente des
/// validations, un relevé fait en mouvement. Cet écran ouvre le choix à
/// n'importe quelle antenne du référentiel, en demandant confirmation — parce
/// qu'une identification manuelle engage la base communautaire.
struct RadioLogSiteMapPicker: View {
    let site: RadioLogSite
    @ObservedObject var picker: RadioLogIdentifyPicker
    let antennas: AntennasServicing
    /// Création d'un site communautaire — le seul geste possible quand le référentiel ne
    /// connaît rien ici. `nil` retire simplement le bouton.
    var customSites: CustomSitesServicing?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var router: AppRouter

    @State private var region: MKCoordinateRegion
    @State private var visible: [AntennaSite] = []
    @State private var selected: AntennaSite?
    @State private var isLoading = false
    @State private var loadError: String?
    /// Vrai quand la requête elle-même a échoué (réseau, serveur) : « Réessayer » ne se propose
    /// ni pour un zoom trop large, ni pour un pays inconnu.
    @State private var loadFailed = false
    /// Avis de création (position officielle proche), affiché une fois la feuille refermée.
    @State private var createdNotice: String?
    /// Clé de la zone déjà chargée, arrondie : évite de recharger à chaque
    /// micro-déplacement de la carte.
    @State private var loadedKey: String?
    @State private var showsConfirmation = false
    /// Ne montrer que les antennes compatibles avec les anneaux TA. Actif d'emblée : c'est
    /// l'état utile — sans lui, les cercles se noient sous des dizaines d'épingles.
    @State private var showOnlyPlausible = true
    /// Les candidats affichés viennent-ils de la communauté plutôt que d'un référentiel
    /// officiel ? Ça change ce qu'on peut promettre : ces sites ont été placés à la main.
    @State private var isCommunityFallback = false
    @State private var showsCreateSite = false
    /// DISPUTED-SITE r1 : « Ce n'est pas le bon site » ramène ici, sur l'identification ; la
    /// création suivante du même nœud reprend la contestation.
    @State private var activeDispute: CustomSiteDispute?
    /// Le recadrage sur les anneaux n'a lieu qu'une fois : après, la carte appartient à
    /// l'utilisateur et la lui reprendre en pleine exploration serait insupportable.
    @State private var didFrameOnRings = false
    /// « Voir cette position » ouvre la carte : la feuille qui présente ce sélecteur se ferme aussi.
    private let onLeave: () -> Void
    /// Renseigné une fois l'écriture acceptée par le serveur.
    let onIdentified: (String) -> Void

    init(
        site: RadioLogSite,
        picker: RadioLogIdentifyPicker,
        antennas: AntennasServicing,
        customSites: CustomSitesServicing? = nil,
        onLeave: @escaping () -> Void,
        onIdentified: @escaping (String) -> Void
    ) {
        self.site = site
        self.picker = picker
        self.antennas = antennas
        self.customSites = customSites
        self.onLeave = onLeave
        self.onIdentified = onIdentified
        let aroundRecord = MKCoordinateRegion(
            center: CLLocationCoordinate2D(
                latitude: site.latitude ?? 46.6,
                longitude: site.longitude ?? 2.5
            ),
            span: MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.03)
        )
        // Les anneaux sont déjà calculés à l'ouverture : on cadre sur eux tout de
        // suite. Le `.onChange` ne se déclenchait jamais, et la carte iOS 17 ignore
        // un changement ultérieur de sa région de départ (AF-RAD-13).
        let framed = Self.regionCovering(picker.taRings)
        _region = State(initialValue: framed ?? aroundRecord)
        _didFrameOnRings = State(initialValue: framed != nil)
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                map
                VStack(spacing: SQSpace.sm) {
                    topBar
                    HStack {
                        Spacer()
                        plausibleToggle
                    }
                    Spacer()
                }
                .padding(.horizontal, SQSpace.md)
                .padding(.top, SQSpace.md)
                overlayCard
            }
            .background { SQPageSurface().ignoresSafeArea() }
            .toolbar(.hidden, for: .navigationBar)
            // Recadrage sur les anneaux, UNE FOIS. La fenêtre de départ tient 3 km autour du
            // RELEVÉ ; quand le TA annonce 5 km, le site est hors champ et l'écran cherche des
            // antennes là où il ne peut y en avoir. Les anneaux, eux, savent où regarder.
            .onChange(of: picker.taRings.count) { count in
                guard !didFrameOnRings, count >= 1 else { return }
                didFrameOnRings = true
                if let framed = Self.regionCovering(picker.taRings) { region = framed }
            }
            .task(id: regionKey) { await loadIfNeeded() }
            // Le site naît AU CENTRE DE LA CARTE, pas sur la position du relevé : les anneaux
            // sont sous les yeux, l'utilisateur a donc déjà cadré là où ils se croisent.
            .sqPresent(isPresented: $showsCreateSite) {
                if let customSites {
                    CreateSiteFromCellsView(
                        cells: [
                            AndroidCommunitySiteMarker(
                                fromRadioLog: site,
                                latitude: region.center.latitude,
                                longitude: region.center.longitude,
                                operatorKey: queriedOperatorKeys.first
                            )
                        ],
                        operatorLabel: { $0 },
                        service: customSites,
                        initialDispute: activeDispute,
                        onWrongSite: { dispute in
                            activeDispute = dispute
                            showsCreateSite = false
                        },
                        onNotice: { createdNotice = $0 },
                        onViewOfficial: { official in
                            showsCreateSite = false
                            dismiss()
                            onLeave()
                            // Laisser les feuilles se fermer avant de changer d'onglet.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                                router.route(toSite: official.siteKey, market: official.market)
                            }
                        },
                        onCreated: {
                            activeDispute = nil
                            showsCreateSite = false
                            // Forcer le rechargement : le site tout juste créé doit apparaître
                            // comme candidat, sinon on l'a posé sans pouvoir s'y rattacher.
                            loadedKey = nil
                            // La tâche est liée à la zone, qui ne change pas : sans cet
                            // appel, rien ne rechargeait et le site semblait absent (AF-RAD-14).
                            Task { await loadIfNeeded() }
                        }
                    )
                }
            }
            .alert("Identifier ce site ?", isPresented: $showsConfirmation) {
                Button("Annuler", role: .cancel) {}
                Button("Identifier") { Task { await confirm() } }
            } message: {
                Text(confirmationMessage)
            }
            .operatorDeclarationPrompt(picker: picker) { siteId in
                dismiss()
                onIdentified(siteId)
            }
        }
    }

    // MARK: Carte

    /// Carte de choix du site.
    ///
    /// ⚠️ DEUX RENDUS, ET CE N'EST PAS UN CAPRICE. Les anneaux TA sont des OVERLAYS, or
    /// `Map(coordinateRegion:annotationItems:)` — la seule API disponible en iOS 16 — n'en
    /// accepte aucun. La carte moderne (iOS 17+) les trace ; en dessous, l'écran reste celui
    /// d'avant, avec ses antennes et sans cercles. Aucun appareil ne perd de fonction.
    @ViewBuilder
    private var map: some View {
        if #available(iOS 17.0, *) {
            modernMap
        } else {
            legacyMap
        }
    }

    /// Carte iOS 17+ : les antennes ET les anneaux TA.
    @available(iOS 17.0, *)
    private var modernMap: some View {
        Map(initialPosition: .region(region)) {
            // TA-VISION : la zone où les anneaux se croisent, puis les relevés que le serveur a
            // écartés (pointillés gris, sans couronne) et les TA = 0 (disque pointillé, « à moins
            // de 400 m », affiché sans compter).
            if let zone = picker.taZone {
                MapCircle(center: CLLocationCoordinate2D(latitude: zone.latitude, longitude: zone.longitude), radius: zone.radiusMeters)
                    .foregroundStyle(SQColor.accentInk.opacity(0.12))
                    .stroke(SQColor.accentInk, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
            }
            ForEach(picker.taDiscardedRings) { ring in
                MapCircle(center: ring.coordinate, radius: ring.radiusMeters)
                    .foregroundStyle(.clear)
                    .stroke(SQColor.labelTertiary, style: StrokeStyle(lineWidth: 1.2, dash: [4, 6]))
            }
            ForEach(picker.taNearDiscs) { disc in
                MapCircle(center: disc.coordinate, radius: disc.radiusMeters)
                    .foregroundStyle(P.ink.opacity(0.04))
                    .stroke(P.ink.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [1, 5]))
            }
            // Les anneaux d'abord : ils sont un fond de raisonnement, les épingles se
            // lisent par-dessus.
            ForEach(picker.taRings) { ring in
                // La COURONNE dit l'incertitude — résolution du TA plus précision GPS. Un
                // trait seul prétendrait une précision qui n'existe pas.
                MapCircle(center: ring.coordinate, radius: ring.radiusMeters + ring.toleranceMeters)
                    .foregroundStyle(taRingTint.opacity(0.06))
                MapCircle(center: ring.coordinate, radius: ring.radiusMeters)
                    .foregroundStyle(.clear)
                    .stroke(taRingTint.opacity(0.85), lineWidth: 1.5)
            }
            ForEach(pins) { pin in
                Annotation("", coordinate: pin.coordinate) {
                    pinLabel(for: pin)
                }
            }
        }
        // ⚠️ SANS CECI, DÉPLACER LA CARTE NE CHARGE RIEN. `Map(initialPosition:)` ne renseigne
        // que la position de DÉPART : `region` restait donc figée sur la fenêtre initiale, et
        // comme le chargement est déclenché par `.task(id: regionKey)`, une seule requête
        // partait — sur une zone de 3 km autour du relevé. L'écran affichait « Aucune antenne
        // dans cette zone. Déplace la carte. », et déplacer la carte ne changeait rien.
        //
        // Le rendu iOS 16 (`legacyMap`) n'a jamais eu ce défaut : il reçoit `$region` en
        // liaison, donc il la met à jour lui-même.
        .onMapCameraChange(frequency: .onEnd) { context in
            region = context.region
        }
        .ignoresSafeArea(edges: [.bottom, .horizontal])
    }

    /// Des anneaux qui ne se croisent nulle part APPRENNENT quelque chose — handover, TA
    /// périmé, deux sites sous un même identifiant — mais ne doivent pas se faire passer
    /// pour une localisation. D'où deux couleurs, jamais un masquage.
    private var taRingTint: Color {
        picker.taAssessment == .divergent ? SQColor.dangerInk : SQColor.accentInk
    }

    @ViewBuilder
    private func pinLabel(for pin: PickerPin) -> some View {
        Button {
            if pin.isOrigin { return }
            selected = pin.antenna
            createdNotice = nil
            Haptics.selection()
        } label: {
            if pin.isOrigin {
                Image(systemName: "dot.scope")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(P.ink)
                    .padding(6)
                    .background(P.card, in: Circle())
                    .sqShadowSoft()
            } else {
                SQAntennaMarker(
                    azimuths: pin.azimuths,
                    isSelected: pin.isSelected,
                    diameter: pin.isSelected ? 38 : 32
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pin.isOrigin ? String(localized: "Position des relevés") : String(localized: "Antenne \(pin.antenna?.siteId ?? "")"))
    }

    private var legacyMap: some View {
        SQRegionMap(region: $region, items: pins) { pin in
            MapAnnotation(coordinate: pin.coordinate) {
                Button {
                    if pin.isOrigin { return }
                    selected = pin.antenna
                    createdNotice = nil
                    Haptics.selection()
                } label: {
                    if pin.isOrigin {
                        Image(systemName: "dot.scope")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(P.ink)
                            .padding(6)
                            .background(P.card, in: Circle())
                            .sqShadowSoft()
                    } else {
                        SQAntennaMarker(
                            azimuths: pin.azimuths,
                            isSelected: pin.isSelected,
                            diameter: pin.isSelected ? 38 : 32
                        )
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(pin.isOrigin ? String(localized: "Position des relevés") : String(localized: "Antenne \(pin.antenna?.siteId ?? "")"))
            }
        }
        .ignoresSafeArea(edges: [.bottom, .horizontal])
    }

    private struct PickerPin: Identifiable {
        let id: String
        let coordinate: CLLocationCoordinate2D
        let isOrigin: Bool
        let isSelected: Bool
        let antenna: AntennaSite?
        /// Orientation des secteurs, pour lire d'un coup d'œil vers où l'antenne
        /// émet — l'information qu'on va justement chercher sur le terrain.
        let azimuths: [Double]
    }

    /// Bascule « antennes compatibles » / « toutes ».
    ///
    /// Le COMPTE est le libellé, parce que c'est lui l'information : « 3 sur 40 » dit d'un
    /// coup d'œil ce que la géométrie a éliminé. Le bouton n'apparaît que si le filtre a
    /// quelque chose à dire — un bouton qui ne changerait rien est pire qu'un bouton absent.
    @ViewBuilder
    private var plausibleToggle: some View {
        if let plausible, !plausible.isEmpty {
            let shown = showOnlyPlausible ? plausible.count : visible.count
            Button {
                        withAnimation(SQMotion.resolve(.easeInOut(duration: 0.2), reduceMotion)) { showOnlyPlausible.toggle() }
                    } label: {
                        HStack(spacing: SQSpace.xs) {
                            Image(systemName: showOnlyPlausible
                                ? "scope"
                                : "antenna.radiowaves.left.and.right")
                                .font(SQFont.body(12, .semibold))
                            Text("\(shown)")
                                .font(SQFont.body(13, .bold))
                            Text(showOnlyPlausible
                                ? (plausible.count > 1 ? String(localized: "compatibles") : String(localized: "compatible"))
                                : String(localized: "antennes"))
                                .font(SQFont.body(12, .medium))
                        }
                        .padding(.horizontal, SQSpace.md)
                        .padding(.vertical, SQSpace.sm)
                        .foregroundStyle(showOnlyPlausible ? SQColor.bg : P.accentInk)
                        .background(
                            showOnlyPlausible ? AnyShapeStyle(P.accentInk) : AnyShapeStyle(P.card),
                            in: Capsule(style: .continuous)
                        )
                        .shadow(color: .black.opacity(0.14), radius: 8, y: 2)
                    }
                    // Le libellé complet dit le POURQUOI, que le compte seul ne porte pas.
                    .accessibilityLabel(showOnlyPlausible
                        ? String(localized: "\(plausible.count) antennes compatibles avec tes anneaux TA. Touche pour afficher les \(visible.count).")
                        : String(localized: "\(visible.count) antennes affichées. Touche pour ne garder que les \(plausible.count) compatibles avec tes anneaux TA."))
                    .accessibilityAddTraits(showOnlyPlausible ? [.isSelected] : [])
        }
    }

    /// L'en-tête flotte sur la carte : la carte est l'écran, une barre de navigation lui
    /// prendrait une bande entière pour deux boutons.
    private var topBar: some View {
        HStack(spacing: SQSpace.sm) {
            Button { dismiss() } label: {
                Text("Annuler")
                    .font(SQFont.body(15, .semibold))
                    .foregroundStyle(P.ink)
                    .padding(.horizontal, SQSpace.lg)
                    .frame(minHeight: 44)
                    .sqSurface(P.card, in: Capsule(style: .continuous))
                    .sqShadowSoft()
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityIdentifier("radioLogs.mapPicker.cancel")
            Spacer(minLength: 0)
            Text(operatorLabel)
                .font(SQFont.body(12.5, .semibold))
                .foregroundStyle(P.ink)
                .padding(.horizontal, SQSpace.md)
                .frame(minHeight: 32)
                .sqSurface(P.card, in: Capsule(style: .continuous))
                .sqShadowSoft()
                .accessibilityLabel("Antennes affichées : \(operatorLabel)")
        }
    }

    /// Fenêtre couvrant les points d'observation ET la zone où le site peut se trouver.
    ///
    /// On élargit du rayon MÉDIAN, pas du plus grand : un seul anneau lointain étirerait la
    /// vue sur des dizaines de kilomètres, où plus rien n'est lisible.
    private static func regionCovering(_ rings: [TaRingSelection.Ring]) -> MKCoordinateRegion? {
        guard !rings.isEmpty else { return nil }
        let lats = rings.map(\.latitude)
        let lons = rings.map(\.longitude)
        guard let minLat = lats.min(), let maxLat = lats.max(),
              let minLon = lons.min(), let maxLon = lons.max() else { return nil }

        let radii = rings.map(\.radiusMeters).sorted()
        let medianRadius = radii[radii.count / 2]
        let padLat = medianRadius / 111_320
        let centerLat = (minLat + maxLat) / 2
        let padLon = medianRadius / (111_320 * max(cos(centerLat * .pi / 180), 0.2))

        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerLat, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(
                // Plancher : deux relevés au même endroit donneraient un span nul.
                latitudeDelta: max(maxLat - minLat + padLat * 2, 0.02),
                longitudeDelta: max(maxLon - minLon + padLon * 2, 0.02)
            )
        )
    }

    // MARK: Sites plausibles

    /// Sites que la géométrie des anneaux retient. `nil` = le filtre s'abstient.
    ///
    /// ⚠️ RÉSERVÉ AUX GÉOMÉTRIES QUI CONVERGENT. Quand les cercles ne se croisent nulle part,
    /// le « meilleur » candidat n'est que le moins mauvais d'un tirage bruité : masquer les
    /// autres au nom de la géométrie fabriquerait une certitude qui n'existe pas.
    ///
    /// Calculé à la demande — quelques milliers de distances plates pour 400 antennes et 24
    /// anneaux, négligeable devant le rendu de la carte qui parcourt déjà la même liste.
    private var plausible: [TaPlausibility.Scored<AntennaSite>]? {
        guard picker.taAssessment == .convergent else { return nil }
        return TaPlausibility.filterPlausible(visible, rings: picker.taRings) { antenna in
            guard let latitude = antenna.latitude, let longitude = antenna.longitude else {
                return nil
            }
            return (latitude, longitude)
        }
    }

    /// Antennes réellement posées sur la carte, filtre appliqué s'il a quelque chose à dire.
    private var shownAntennas: [AntennaSite] {
        guard showOnlyPlausible, let plausible else { return visible }
        let keep = Set(plausible.map(\.item.id))
        return visible.filter { keep.contains($0.id) }
    }

    private var pins: [PickerPin] {
        var pins: [PickerPin] = []
        if let latitude = site.latitude, let longitude = site.longitude {
            pins.append(
                PickerPin(
                    id: "origin",
                    coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                    isOrigin: true,
                    isSelected: false,
                    antenna: nil,
                    azimuths: []
                )
            )
        }
        for antenna in shownAntennas {
            guard let latitude = antenna.latitude, let longitude = antenna.longitude else { continue }
            pins.append(
                PickerPin(
                    id: antenna.id,
                    coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                    isOrigin: false,
                    isSelected: selected?.id == antenna.id,
                    antenna: antenna,
                    azimuths: antenna.azimuths
                )
            )
        }
        return pins
    }

    // MARK: Carte d'information et action

    private var overlayCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Choisir l'antenne")
                .sqKicker()
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, SQSpace.xs)
            HStack(spacing: SQSpace.sm) {
                Text(site.nodeLabel)
                    .font(.sqTechnical(M.siteIdSize, .semibold))
                    .foregroundStyle(P.ink)
                RadioLogTechBadge(label: site.techLabel)
                Spacer(minLength: 0)
                if isLoading { SQSpinner().controlSize(.small) }
            }

            if let selected {
                Text("Site \(selected.siteId ?? selected.id)")
                    .font(.sqTechnical(13, .semibold))
                    .foregroundStyle(P.ink)
                    .padding(.top, M.siteNameTop)
                if let address = selected.address, !address.isEmpty {
                    Text(address)
                        .font(SQFont.body(M.siteNameSize))
                        .foregroundStyle(P.muted)
                        .lineLimit(2)
                        .padding(.top, 1)
                }
                if let meta = selectedMeta {
                    Text(meta)
                        .font(SQFont.body(M.siteMetaSize))
                        .monospacedDigit()
                        .foregroundStyle(P.muted)
                        .padding(.top, M.siteMetaTop)
                }
            } else if loadError == nil || !visible.isEmpty {
                Text(emptyHint)
                    .font(SQFont.body(M.siteMetaSize))
                    .foregroundStyle(P.muted)
                    .padding(.top, M.siteMetaTop)
            }

            if let loadError {
                Text(loadError)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.warning)
                    .padding(.top, M.siteMetaTop)
                if loadFailed {
                    RadioLogActionButton(label: "Réessayer", ghost: true) {
                        loadedKey = nil
                        Task { await loadIfNeeded() }
                    }
                    .padding(.top, M.ctaGap)
                }
            }

            if let createdNotice {
                Text(createdNotice)
                    .font(SQType.caption)
                    .foregroundStyle(P.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, M.siteMetaTop)
            }

            // L'échec de l'envoi (`submit`) se posait sur le sélecteur sans
            // jamais s'afficher ici (AF-RAD-12).
            if let submitError = picker.submitError, !picker.isSubmitting {
                SQInlineError(message: submitError)
                    .padding(.top, M.siteMetaTop)
            }

            // Ce que la géométrie permet de dire, et ce qu'on a écarté pour le dire. Des
            // anneaux qui divergent APPRENNENT quelque chose — handover, TA périmé, deux sites
            // sous un même identifiant — mais ne doivent pas passer pour une localisation. Et
            // sans la mention des écartés, l'élagage serait une décision invisible.
            if !picker.taRings.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: SQSpace.xs) {
                    Image(systemName: picker.taAssessment == .divergent
                          ? "exclamationmark.triangle.fill"
                          : "scope")
                        .font(SQFont.body(11, .semibold))
                    Text(taGeometrySummary)
                        .font(SQFont.body(M.siteMetaSize))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(picker.taAssessment == .divergent ? SQColor.warning : P.muted)
                .padding(.top, M.siteMetaTop)
                .accessibilityElement(children: .combine)
            }

            GradientButton("Identifier ici", isBusy: picker.isSubmitting) {
                showsConfirmation = true
            }
            .disabled(selected == nil || picker.isSubmitting)
            .padding(.top, M.ctaTop)
            .accessibilityIdentifier("radioLogs.mapPicker.identify")

            // Créer le site : la seule issue quand le référentiel ne connaît RIEN ici. Sans ce
            // geste, l'écran n'avait ni antenne à désigner, ni moyen d'en ajouter une — et les
            // anneaux TA, qui disent pourtant où elle se trouve, ne servaient à rien.
            if customSites != nil, hasEmptyAnswer {
                RadioLogActionButton(label: "Créer le site ici", ghost: true) {
                    showsCreateSite = true
                }
                .padding(.top, M.ctaGap)
            }
        }
        .padding(.horizontal, M.cardPaddingH)
        .padding(.vertical, M.cardPaddingV)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(P.card, in: RoundedRectangle(cornerRadius: M.cardRadius, style: .continuous))
        .sqShadowCard()
        .padding(SQSpace.md)
    }

    /// Une zone vide ne se conclut qu'après une réponse du serveur pour la zone affichée : un
    /// échec, un zoom trop large ou un pays inconnu ne disent rien des antennes qui s'y trouvent.
    static func isEmptyAnswer(
        visibleIsEmpty: Bool, isLoading: Bool, loadError: String?, loadedKey: String?, regionKey: String
    ) -> Bool {
        visibleIsEmpty && !isLoading && loadError == nil && loadedKey == regionKey
    }

    private var hasEmptyAnswer: Bool {
        Self.isEmptyAnswer(
            visibleIsEmpty: visible.isEmpty, isLoading: isLoading, loadError: loadError,
            loadedKey: loadedKey, regionKey: regionKey
        )
    }

    private var emptyHint: String {
        guard hasEmptyAnswer else { return String(localized: "Touche une antenne sur la carte pour la choisir.") }
        return customSites != nil
            ? String(localized: "Aucune antenne connue ici. Crée le site à l'endroit désigné par tes anneaux.")
            : String(localized: "Aucune antenne dans cette zone. Déplace la carte.")
    }

    /// Résumé de ce que les anneaux permettent de conclure — jamais un simple décompte.
    private var taGeometrySummary: String {
        // Le classement du serveur, quand il a répondu : la même phrase que la feuille.
        if let response = picker.taVision.response {
            return RadioLogTaVisionText.summary(response).headline
        }
        let count = picker.taRings.count
        var text: String
        switch picker.taAssessment {
        case .convergent:
            text = String(localized: "Tes \(count) passages se croisent ici : l’antenne se trouve probablement dans la zone commune des cercles.")
        case .divergent:
            text = String(localized: "Tes \(count) passages ne se croisent pas : des relevés sont peut-être à vérifier.")
        case .unusable:
            text = count > 1
                ? String(localized: "Tes \(count) passages sont trop rapprochés pour situer l’antenne.")
                : String(localized: "Un seul passage : il en faut au moins deux, écartés, pour situer l’antenne.")
        }
        if picker.taDiscardedCount > 0 {
            text += " "
            text += picker.taDiscardedCount > 1
                ? String(localized: "\(picker.taDiscardedCount) relevés incohérents écartés.")
                : String(localized: "1 relevé incohérent écarté.")
        }
        // Repli local : le serveur n'a pas classé ces anneaux.
        if picker.taVision == .unavailable {
            text += " " + String(localized: "Classement indisponible pour l’instant.")
        }
        return text
    }

    private var selectedMeta: String? {
        guard let selected else { return nil }
        var parts: [String] = []
        if let latitude = selected.latitude, let longitude = selected.longitude,
           let originLat = site.latitude, let originLng = site.longitude {
            let distance = CLLocation(latitude: originLat, longitude: originLng)
                .distance(from: CLLocation(latitude: latitude, longitude: longitude))
            parts.append(String(localized: "à \(SQUnits.distance(meters: distance))"))
        }
        let operators = selected.operators.filter { $0.uppercased() != "ALL" }
        if !operators.isEmpty { parts.append(operators.joined(separator: ", ")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var confirmationMessage: String {
        RadioLogIdentifyPicker.confirmationMessage(
            nodeLabel: site.nodeLabel,
            siteId: selected.map { $0.siteId ?? $0.id } ?? "?",
            address: selected?.address
        )
    }

    // MARK: Chargement

    /// Zone arrondie au centième de degré (~1 km) : la carte bouge en continu,
    /// pas la donnée. Sans cet arrondi, chaque image de l'animation de panoramique
    /// relancerait une requête.
    private var regionKey: String {
        String(
            format: "%.2f|%.2f|%.2f|%@",
            region.center.latitude,
            region.center.longitude,
            region.span.latitudeDelta,
            operatorKey
        )
    }

    private func loadIfNeeded() async {
        let key = regionKey
        guard loadedKey != key else { return }
        // Au-delà, la requête ramènerait des milliers d'antennes pour rien : on
        // demande plutôt de zoomer, plus honnête qu'une carte qui rame.
        guard region.span.latitudeDelta < 0.5 else {
            visible = []
            loadFailed = false
            loadError = String(localized: "Zoome pour afficher les antennes.")
            return
        }
        isLoading = true
        loadError = nil
        loadFailed = false
        defer { isLoading = false }

        guard let market = site.resolvedMarketCode else {
            visible = []
            loadError = String(localized: "Pays du relevé inconnu : impossible de charger une carte d’antennes fiable.")
            return
        }
        let bbox = BoundingBox(
            north: region.center.latitude + region.span.latitudeDelta / 2,
            south: region.center.latitude - region.span.latitudeDelta / 2,
            east: region.center.longitude + region.span.longitudeDelta / 2,
            west: region.center.longitude - region.span.longitudeDelta / 2
        )
        do {
            var merged: [AntennaSite] = []
            var seen = Set<String>()
            // Éventail EXPLICITE, une requête par opérateur.
            //
            // ⚠️ Ne PAS passer `operatorName: "ALL"` : en France, `AntennasService`
            // le développe en `["SFR", "BOUYGUES", "ALL"]` — Orange et Free en sont
            // absents. C'est cohérent pour la carte, où « ALL » désigne les sites
            // mutualisés et où l'utilisateur a son propre filtre opérateur ; ici ça
            // masquerait silencieusement la moitié du référentiel, sur un journal
            // qui est à 40 % Orange.
            for operatorKey in queriedOperatorKeys {
                let batch = try await antennas.list(
                    bbox: bbox, market: market, operatorName: operatorKey, technologies: []
                )
                for antenna in batch where antenna.hasValidCoordinate {
                    if seen.insert(antenna.writeSiteId).inserted { merged.append(antenna) }
                }
            }
            // REPLI COMMUNAUTAIRE. Dans les 40+ pays sans référentiel officiel, la boucle
            // ci-dessus ne peut RIEN ramener : le dataset de `/api/antennas` ne couvre que la
            // France, le Canada, les DROM et les pilotes européens. Là-bas, les antennes sont
            // les sites créés par la communauté — sans cet appel, l'écran restait vide pour
            // toujours, et le geste d'identification impossible.
            //
            // Déclenché sur le VIDE plutôt que sur une liste de marchés en dur : la règle
            // reste juste si un pays bascule un jour vers un référentiel officiel, et elle
            // rend service partout où l'officiel ne connaît rien.
            if merged.isEmpty {
                let community = try await antennas.listCommunitySites(
                    bbox: bbox, market: market, operatorName: queriedOperatorKeys.first
                )
                for site in community where site.hasValidCoordinate {
                    if seen.insert(site.writeSiteId).inserted { merged.append(site) }
                }
                isCommunityFallback = !merged.isEmpty
            } else {
                isCommunityFallback = false
            }
            visible = merged
            loadedKey = key
            // Une zone vide n'est PAS une erreur : la carte d'information le dit déjà, et
            // l'écrire ici affichait deux phrases pour le même fait. `loadError` reste réservé
            // à ce qui a réellement échoué.
            loadError = nil
        } catch {
            if !error.isCancellation {
                loadError = error.userFacingMessage
                loadFailed = true
            }
        }
    }

    /// Opérateur des antennes affichées — celui du LOG, et lui seul.
    ///
    /// Montrer les autres serait contre-productif : le serveur refuse un
    /// rattachement inter-opérateur (`IDENTIFY_OPERATOR_MISMATCH`), donc chaque
    /// antenne d'un autre réseau est un choix qui échouera.
    ///
    /// ⚠️ CAS « ZB » (zone blanche). Ce n'est pas un opérateur mais un
    /// dispositif : un site mutualisé du New Deal, exploité par plusieurs
    /// réseaux. Un log capté sur un site ZB porte le MNC de l'opérateur qui le
    /// dessert, alors que l'antenne est référencée « ZB » côté ANFR. Filtrer sur
    /// le seul opérateur du log masquerait donc précisément l'antenne cherchée :
    /// on interroge les deux.
    private var queriedOperatorKeys: [String] {
        let key = site.resolvedOperatorKey
        switch key {
        case "ZB": return ["ZB"]
        case let resolved?: return [resolved, "ZB"]
        case nil: return ["ALL"]
        }
    }

    /// Clé stable de la sélection d'opérateur, pour le cache de zone.
    private var operatorKey: String { queriedOperatorKeys.joined(separator: "+") }

    private var operatorLabel: String {
        let keys = queriedOperatorKeys
        if keys == ["ALL"] { return String(localized: "Toutes") }
        if keys.first == "ZB" { return String(localized: "Zone blanche") }
        // Le nom porte déjà sa casse (« SFR », « Orange ») : seule la clé brute en a besoin.
        return site.operatorName ?? (keys.first ?? "").capitalized
    }

    private func confirm() async {
        guard let selected else { return }
        picker.addManualChoice(selected, origin: site)
        guard let siteId = await picker.submit(site: site) else { return }
        // On se referme AVANT de prévenir : l'appelant peut avancer dans sa file
        // ou changer d'écran, et le faire pendant que la feuille est encore là
        // donnerait une transition qui se marche dessus.
        dismiss()
        onIdentified(siteId)
    }
}
