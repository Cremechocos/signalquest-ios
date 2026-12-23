import MapKit
import SwiftUI
import UIKit

private typealias M = RadioLogsMetrics
private typealias P = RadioLogsPalette

/// « Identifier ce site » — l'écran qui transforme un eNB/gNB non identifié en
/// identification confirmée.
///
/// L'app ne décide de rien : elle affiche la piste du serveur (quand il en a
/// une) et les antennes voisines, et c'est l'utilisateur qui tranche. Le mot
/// « automatique » n'a rien à faire ici — cette page VÉRIFIE, elle n'attribue pas.
/// Comme depuis la carte et la file, l'envoi passe par une confirmation qui dit
/// sur quel site, et que c'est public et retirable.
struct RadioLogIdentifySheet: View {
    let site: RadioLogSite
    @StateObject private var picker: RadioLogIdentifyPicker
    @Environment(\.dismiss) private var dismiss
    @State private var region: MKCoordinateRegion
    @State private var showsMapPicker = false
    @State private var showsConfirmation = false
    /// Renseigné dès que le serveur a accepté l'identification : l'écran bascule
    /// alors sur son résultat au lieu de se refermer sèchement. On vient de
    /// contribuer à une base publique, l'écran doit dire QUOI.
    @State private var identifiedSiteId: String?
    /// Ce que la dernière correction a fait, dit en tête de l'écran revenu au choix.
    @State private var correctionNote: String?
    @AccessibilityFocusState private var resultFocused: Bool
    private let antennas: AntennasServicing
    private let customSites: CustomSitesServicing?
    private let identify: IdentifyServicing
    let onIdentified: (String) -> Void
    /// L'identification a été retirée ou supprimée depuis « Corriger », avec la phrase qui le dit.
    let onWithdrawn: (String) -> Void

    init(
        site: RadioLogSite,
        service: RadioLogsServicing,
        identify: IdentifyServicing,
        antennas: AntennasServicing,
        customSites: CustomSitesServicing? = nil,
        identifiedSiteId: String? = nil,
        onIdentified: @escaping (String) -> Void,
        onWithdrawn: @escaping (String) -> Void = { _ in }
    ) {
        self.site = site
        self.antennas = antennas
        self.customSites = customSites
        self.identify = identify
        self.onIdentified = onIdentified
        self.onWithdrawn = onWithdrawn
        // Ouverte depuis une ligne déjà identifiée par le membre : directement sur sa correction.
        _identifiedSiteId = State(initialValue: identifiedSiteId)
        _picker = StateObject(
            wrappedValue: RadioLogIdentifyPicker(service: service, identify: identify, antennas: antennas)
        )
        _region = State(
            initialValue: MKCoordinateRegion(
                center: CLLocationCoordinate2D(
                    latitude: site.latitude ?? 46.6,
                    longitude: site.longitude ?? 2.5
                ),
                span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
            )
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: SQSpace.md) {
                    header
                    if let identifiedSiteId {
                        resultCard(siteId: identifiedSiteId)
                        IdentificationCorrectionBlock(
                            target: IdentificationCorrectionTarget(
                                siteId: identifiedSiteId,
                                kind: site.kind == .gnb ? .gnb : .enb,
                                node: site.node,
                                observedPcis: site.cells.compactMap(\.pci),
                                operatorName: site.operatorKey
                            ),
                            service: identify,
                            onOutcome: applyCorrection
                        )
                        .id(identifiedSiteId)
                    } else {
                        if let correctionNote {
                            SQNotice(message: correctionNote, tone: .success)
                                .accessibilityIdentifier("radioLogs.identify.correctionNote")
                        }
                        if let blocking = RadioLogIdentifyPicker.blockingReason(for: site) {
                            noticeBanner(blocking, systemImage: "exclamationmark.triangle.fill", tint: SQColor.warning, soft: SQColor.warningSoft)
                        } else {
                            map
                            candidateList
                        }
                    }
                    if identifiedSiteId == nil, let errorMessage = picker.errorMessage {
                        noticeBanner(errorMessage, systemImage: "exclamationmark.circle.fill", tint: SQColor.dangerInk, soft: SQColor.dangerSoft)
                        if picker.searchFailed {
                            Button("Réessayer") { Task { await picker.load(for: site) } }
                                .font(SQFont.body(14, .semibold))
                                .foregroundStyle(SQColor.accentInk)
                                .frame(minHeight: 44)
                        }
                    }
                    if identifiedSiteId == nil, RadioLogIdentifyPicker.blockingReason(for: site) == nil {
                        submitBlock
                    }
                }
                .padding(.horizontal, M.sheetPaddingH)
                .padding(.top, SQSpace.lg)
                .padding(.bottom, M.sheetPaddingBottom)
            }
            .background { SQPageSurface().ignoresSafeArea() }
            // En-tête fixe : titre compact à gauche, croix à droite.
            .sqSheetBar(
                Text(verbatim: identifiedSiteId == nil ? String(localized: "Identifier ce site") : String(localized: "Site identifié")),
                closeIdentifier: "radioLogs.identify.close"
            )
            .task { await picker.load(for: site) }
            .onChangeCompat(of: identifiedSiteId) { _, siteId in
                guard siteId != nil else { return }
                DispatchQueue.main.async {
                    resultFocused = true
                    UIAccessibility.post(notification: .announcement, argument: String(localized: "Site identifié"))
                }
            }
            .alert("Identifier ce site ?", isPresented: $showsConfirmation, presenting: picker.selectedCandidate) { _ in
                Button("Annuler", role: .cancel) {}
                Button("Identifier") {
                    Task {
                        if let siteId = await picker.submit(site: site) {
                            identifiedSiteId = siteId
                            onIdentified(siteId)
                        }
                    }
                }
            } message: { candidate in
                Text(RadioLogIdentifyPicker.confirmationMessage(
                    nodeLabel: site.nodeLabel,
                    siteId: candidate.siteId,
                    address: candidate.address,
                    caution: candidate.verificationCaution
                ))
            }
            .sqPresent(isPresented: $showsMapPicker) {
                RadioLogSiteMapPicker(site: site, picker: picker, antennas: antennas, customSites: customSites, onLeave: { dismiss() }) { siteId in
                    // On NE referme PAS : on revient ici pour dire à quel site le
                    // nœud est désormais rattaché. C'est la réponse à la question
                    // que l'écran posait.
                    identifiedSiteId = siteId
                    onIdentified(siteId)
                }
            }
            .operatorDeclarationPrompt(picker: picker, isActive: !showsMapPicker) { siteId in
                identifiedSiteId = siteId
                onIdentified(siteId)
            }
        }
    }

    /// Le bouton d'envoi, en bas comme sur les autres formulaires, avec ce qu'il
    /// engage écrit dessous.
    private var submitBlock: some View {
        VStack(spacing: SQSpace.sm) {
            GradientButton(
                primaryTitle,
                isBusy: picker.isSubmitting
            ) {
                showsConfirmation = true
            }
            .disabled(picker.selectedCandidate == nil || picker.isSubmitting)
            .accessibilityIdentifier("radioLogs.identify.submit")
            Text("Publique et attribuée à ton compte. Tu pourras la retirer dans « Mes identifications ».")
                .font(SQType.caption)
                .foregroundStyle(P.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, SQSpace.xs)
    }

    /// Une antenne retenue pour sa seule proximité n'« identifie » pas : le bouton
    /// invite à la vérifier, la confirmation qui suit le redit.
    private var primaryTitle: String {
        guard let candidate = picker.selectedCandidate else { return String(localized: "Identifier") }
        return candidate.needsVerification
            ? String(localized: "Vérifier le site \(candidate.siteId)")
            : String(localized: "Identifier sur le site \(candidate.siteId)")
    }

    /// Le résultat, une fois le serveur d'accord : quel nœud, sur quel site.
    private func resultCard(siteId: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RadioLogStatePill(state: .identified(siteId: siteId))
            Text("\(site.nodeLabel) est identifié sur le site \(siteId).")
                .font(SQFont.body(M.siteNameSize, .semibold))
                .foregroundStyle(P.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, SQSpace.md)
            Text("Cette identification est publique et attribuée à ton compte.")
                .font(SQFont.body(M.siteMetaSize))
                .foregroundStyle(P.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, M.siteMetaTop)
            if let notice = picker.declarationNotice {
                Text(notice)
                    .font(SQFont.body(M.siteMetaSize, .semibold))
                    .foregroundStyle(OutageTint.resolvedInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, M.siteMetaTop)
                    .accessibilityIdentifier("radioLogs.identify.declared")
            }
        }
        .padding(SQSpace.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqCardBackground(SQColor.surface, cornerRadius: SQRadius.lg, elevation: .rest)
        .accessibilityElement(children: .combine)
        .accessibilityFocused($resultFocused)
        .accessibilityIdentifier("radioLogs.identify.result")
    }

    /// Ce qu'une correction a changé : retirée, l'écran revient au choix de l'antenne ;
    /// déplacée, le résultat nomme le nouveau support.
    private func applyCorrection(_ outcome: IdentificationCorrectionOutcome) {
        switch outcome {
        case let .withdrawn(note):
            identifiedSiteId = nil
            picker.selectedId = nil
            correctionNote = note + " " + String(localized: "Tu peux identifier ce site à nouveau.")
            onWithdrawn(note)
        case let .moved(siteId):
            identifiedSiteId = siteId
            onIdentified(siteId)
        case .edited:
            break
        }
    }

    // MARK: Sous-vues

    private var header: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            HStack(spacing: SQSpace.sm) {
                Text(site.nodeLabel)
                    .font(.sqTechnical(M.siteIdSize, .semibold))
                    .tracking(M.siteIdTracking)
                    .foregroundStyle(P.ink)
                RadioLogTechBadge(label: site.techLabel)
                Spacer(minLength: 0)
            }
            Text(metaLine)
                .font(SQFont.body(M.siteMetaSize))
                .monospacedDigit()
                .foregroundStyle(P.muted)

            let pciLabels = site.distinctPciLabels
            if !pciLabels.isEmpty {
                FlowLayoutCompat(spacing: M.pillsGap) {
                    ForEach(pciLabels.prefix(6), id: \.self) { label in
                        RadioLogPill(label: label)
                    }
                }
            }
        }
    }

    private var metaLine: String {
        [site.operatorName ?? String(localized: "Opérateur inconnu"),
         site.compositionLabel,
         String(localized: "\(site.logCount) relevé")]
            .joined(separator: " · ")
    }

    @ViewBuilder
    private var map: some View {
        if site.hasCoordinate {
            SQRegionMap(region: $region, items: mapPins) { pin in
                MapAnnotation(coordinate: pin.coordinate) {
                    Image(systemName: pin.isOrigin ? "dot.scope" : "antenna.radiowaves.left.and.right")
                        .font(.system(size: pin.isOrigin ? 18 : 14, weight: .bold))
                        .foregroundStyle(pin.isSelected ? P.onAccent : (pin.isOrigin ? P.ink : P.accentInk))
                        .padding(6)
                        .background(
                            pin.isSelected ? AnyShapeStyle(P.accent) : AnyShapeStyle(P.card),
                            in: Circle()
                        )
                        .sqShadowSoft()
                }
            }
            .frame(height: M.chainMapHeight)
            .clipShape(RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
            .accessibilityHidden(true)
        }
    }

    private struct IdentifyPin: Identifiable {
        let id: String
        let coordinate: CLLocationCoordinate2D
        let isOrigin: Bool
        let isSelected: Bool
    }

    private var mapPins: [IdentifyPin] {
        var pins: [IdentifyPin] = []
        if let latitude = site.latitude, let longitude = site.longitude {
            pins.append(
                IdentifyPin(
                    id: "origin",
                    coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                    isOrigin: true,
                    isSelected: false
                )
            )
        }
        for candidate in picker.candidates {
            guard let latitude = candidate.latitude, let longitude = candidate.longitude else { continue }
            pins.append(
                IdentifyPin(
                    id: candidate.id,
                    coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                    isOrigin: false,
                    isSelected: candidate.id == picker.selectedId
                )
            )
        }
        return pins
    }

    @ViewBuilder
    private var candidateList: some View {
        if picker.isLoading {
            HStack(spacing: SQSpace.sm) {
                SQSpinner()
                Text("Recherche des antennes voisines…")
                    .font(SQType.caption)
                    .foregroundStyle(P.muted)
            }
            .padding(.vertical, SQSpace.lg)
        } else {
            RadioLogTaVisionSummaryView(state: picker.taVision, hasLocalRings: !picker.taRings.isEmpty)
            RadioLogCandidateCard(
                candidates: picker.candidates,
                selectedId: picker.selectedId,
                mapLabel: "Choisir une autre antenne sur la carte",
                hypothesisFailed: picker.hypothesisFailed,
                onRetryHypothesis: { Task { await picker.load(for: site) } },
                onSelect: { candidate in
                    guard candidate.isSelectable else { return }
                    picker.selectedId = candidate.id
                    if let latitude = candidate.latitude, let longitude = candidate.longitude {
                        region.center = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                    }
                },
                onOpenMap: { showsMapPicker = true }
            )
            RadioLogDeclarableSection(candidates: picker.declarables, site: site) { candidate in
                picker.offerDeclaration(for: candidate, site: site)
            }
        }
    }

    private func noticeBanner(_ message: String, systemImage: String, tint: Color, soft: Color) -> some View {
        Label(message, systemImage: systemImage)
            .font(SQType.caption)
            .foregroundStyle(tint)
            .padding(SQSpace.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(soft, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
    }
}

/// « Quelle antenne as-tu captée ? » — les candidats dans une seule carte, puis
/// l'échappatoire vers la carte : les propositions du serveur ne couvrent pas
/// tout, et forcer un choix dans une liste fausse serait pire que de ne rien
/// proposer.
struct RadioLogCandidateCard: View {
    let candidates: [RadioLogCandidate]
    let selectedId: String?
    let mapLabel: LocalizedStringKey
    /// File en chaîne : candidats numérotés comme leurs repères sur la carte, et
    /// « Le plus proche » sur l'antenne la plus proche des relevés.
    var numbered = false
    /// La piste du serveur n'a pas pu être demandée : on le dit, avec un nouvel essai.
    var hypothesisFailed = false
    var onRetryHypothesis: (() -> Void)?
    let onSelect: (RadioLogCandidate) -> Void
    let onOpenMap: () -> Void
    @State private var expanded = false

    /// Au-delà, « N autres antennes » (audit QA iOS, IOS-099) : sans anneaux, la zone de 3 km
    /// compte des centaines d'antennes en ville, et le choix sur la carte n'arrivait qu'après.
    nonisolated static let shownCandidates = 10

    /// Les candidats montrés et le nombre de cachés, comme `splitCandidates` du Web : les
    /// premiers (la piste du serveur est en tête), plus le choix en cours s'il est plus loin.
    nonisolated static func split(
        _ candidates: [RadioLogCandidate], selectedId: String?, expanded: Bool
    ) -> (shownIds: [String], hidden: Int) {
        guard !expanded, candidates.count > shownCandidates else { return (candidates.map(\.id), 0) }
        var shown = candidates.prefix(shownCandidates).map(\.id)
        if let selectedId, !shown.contains(selectedId), candidates.contains(where: { $0.id == selectedId }) {
            shown.append(selectedId)
        }
        return (shown, candidates.count - shown.count)
    }

    var body: some View {
        let split = Self.split(candidates, selectedId: selectedId, expanded: expanded)
        let shown = Set(split.shownIds)
        let lastShownId = candidates.last { shown.contains($0.id) }?.id
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text("Quelle antenne as-tu captée ?")
                .font(SQFont.display(17, .bold, relativeTo: .headline))
                .foregroundStyle(P.ink)
                .sqHeader()
            // TA-VISION : dire si l'ordre vient des anneaux, ou s'il n'y en a pas.
            if let first = candidates.first, first.vision != nil {
                Text(first.isRanked
                     ? String(localized: "Antennes classées par les anneaux")
                     : String(localized: "Antennes de la zone, sans classement"))
                    .sqKicker()
            }
            if hypothesisFailed {
                HStack(spacing: SQSpace.sm) {
                    Text("Piste du serveur indisponible.")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let onRetryHypothesis {
                        Button("Réessayer", action: onRetryHypothesis)
                            .font(SQFont.body(14, .semibold))
                            .foregroundStyle(SQColor.accentInk)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("radioLogs.identify.retryHypothesis")
                    }
                }
            }
            VStack(spacing: 0) {
                let nearestId = numbered ? RadioLogCandidate.nearestId(in: candidates) : nil
                // Positions prises dans la liste entière : les numéros restent ceux des repères.
                ForEach(Array(candidates.enumerated()).filter { shown.contains($0.element.id) }, id: \.element.id) { position, candidate in
                    RadioLogCandidateRow(
                        candidate: candidate,
                        isSelected: selectedId == candidate.id,
                        number: candidate.isRanked ? candidate.vision?.rank : (numbered ? position + 1 : nil),
                        isNearest: candidate.id == nearestId
                    ) {
                        onSelect(candidate)
                        Haptics.selection()
                    }
                    Rectangle().fill(SQColor.separator).frame(height: 1)
                        .padding(.leading, lastShownId == candidate.id ? SQSpace.md : 48)
                }
                if split.hidden > 0 {
                    Button {
                        expanded = true
                        Haptics.selection()
                    } label: {
                        Text(candidates.first?.isRanked == true
                             ? String(localized: "Voir \(split.hidden) autres antennes, moins compatibles")
                             : String(localized: "Voir \(split.hidden) autres antennes"))
                            .font(SQFont.body(14, .semibold))
                            .foregroundStyle(SQColor.accentInk)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, SQSpace.md)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("radioLogs.identify.moreCandidates")
                    Rectangle().fill(SQColor.separator).frame(height: 1)
                        .padding(.leading, SQSpace.md)
                }
                Button {
                    onOpenMap()
                    Haptics.selection()
                } label: {
                    HStack(spacing: SQSpace.md) {
                        SQIconPastille(systemImage: "map", size: 30, tint: SQColor.accentInk, fill: SQColor.accentSoft)
                            .accessibilityHidden(true)
                        Text(mapLabel)
                            .font(SQFont.body(15, .semibold))
                            .foregroundStyle(P.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(P.muted)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, SQSpace.md)
                    .padding(.vertical, SQSpace.sm)
                    .frame(minHeight: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("radioLogs.identify.mapChoice")
            }
            .clipShape(RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
            .sqCardBackground(SQColor.surface, cornerRadius: SQRadius.lg, elevation: .rest)
        }
    }
}

/// Une antenne candidate. La piste du serveur porte « Proposé » et dit sa
/// confiance ; les autres sont de simples voisines classées par distance.
struct RadioLogCandidateRow: View {
    let candidate: RadioLogCandidate
    let isSelected: Bool
    /// Numéro du repère sur la carte de la file ; nil dans la feuille unitaire.
    var number: Int? = nil
    var isNearest = false
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: SQSpace.md) {
                ZStack {
                    if let number {
                        Circle().fill(isSelected ? P.accent : P.chip)
                        Text(verbatim: "\(number)")
                            .font(SQFont.body(12, .bold))
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? P.onAccent : P.ink)
                    } else {
                        Circle()
                            .strokeBorder(isSelected ? P.accent : P.hairStrong, lineWidth: 2)
                        if isSelected {
                            Circle().fill(P.accent).frame(width: 10, height: 10)
                        }
                    }
                }
                .frame(width: 22, height: 22)
                .padding(.top, 1)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    if let vision = candidate.vision {
                        visionContent(vision)
                    } else {
                    HStack(spacing: SQSpace.sm) {
                        Text("Site \(candidate.siteId)")
                            .font(.sqTechnical(14, .semibold))
                            .foregroundStyle(P.ink)
                            .sqSingleLine()
                        if candidate.isServerHypothesis {
                            Text("Proposé")
                                .font(SQFont.body(11, .bold))
                                .foregroundStyle(P.accentInk)
                                .padding(.horizontal, M.techPaddingH)
                                .padding(.vertical, M.techPaddingV)
                                .background(P.accentSoft, in: Capsule(style: .continuous))
                        } else if isSelected, candidate.needsVerification {
                            // Texte réel, pas une icône : VoiceOver le lit avec la rangée.
                            Text("Proximité, à vérifier")
                                .font(SQFont.body(11, .bold))
                                .foregroundStyle(OutageTint.degradedInk)
                                .padding(.horizontal, M.techPaddingH)
                                .padding(.vertical, M.techPaddingV)
                                .background(SQColor.warningSoft, in: Capsule(style: .continuous))
                                .accessibilityIdentifier("radioLogs.identify.proximityBadge")
                        }
                        Spacer(minLength: 0)
                    }
                    if let address = candidate.address, !address.isEmpty {
                        Text(address)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    if let meta = Self.metaLine(candidate) {
                        // Deux lignes : le niveau de la piste allonge la ligne (« à vérifier · 55 % · sans TA »).
                        Text(meta)
                            .font(SQType.caption)
                            .monospacedDigit()
                            .foregroundStyle(P.muted)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    if isNearest {
                        // Un indice réel (la distance aux relevés), pas un score inventé.
                        Label("Le plus proche", systemImage: "location.fill")
                            .font(SQFont.body(11, .semibold))
                            .foregroundStyle(P.ink)
                            .padding(.horizontal, M.techPaddingH)
                            .padding(.vertical, M.techPaddingV)
                            .background(P.chip, in: Capsule(style: .continuous))
                            .padding(.top, 2)
                            .accessibilityIdentifier("radioLogs.identify.nearest")
                    }
                    }
                }
            }
            .padding(.horizontal, SQSpace.md)
            .padding(.vertical, SQSpace.sm)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .background(isSelected ? P.accentSoft : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!candidate.isSelectable)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("radioLogs.identify.candidate.\(candidate.siteId)")
    }

    /// Un candidat classé par les anneaux (TA-VISION) : lieu, origine, compatibilité avec
    /// les passages et raisons. Le score brut n'est jamais montré.
    @ViewBuilder
    private func visionContent(_ vision: RadioLogTaCandidates.Candidate) -> some View {
        Text(vision.label ?? (candidate.siteId.isEmpty ? String(localized: "Site estimé") : String(localized: "Site \(candidate.siteId)")))
            .font(SQFont.body(14, .semibold))
            .foregroundStyle(P.ink)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
        if let meta = visionMeta(vision) {
            Text(meta)
                .font(SQType.caption)
                .monospacedDigit()
                .foregroundStyle(SQColor.labelSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        if let match = RadioLogTaVisionText.matchLine(vision, ranked: candidate.isRanked) {
            Text(match)
                .font(SQFont.body(12, .bold))
                .foregroundStyle(vision.plausible ? OutageTint.resolvedInk : P.ink)
                .padding(.top, 2)
                .accessibilityIdentifier("radioLogs.identify.match")
        }
        if let reasons = RadioLogTaVisionText.reasonsLine(vision) {
            Text(reasons)
                .font(SQType.caption)
                .foregroundStyle(P.ink)
                .multilineTextAlignment(.leading)
        }
        if !candidate.isSelectable {
            Text(vision.kind == .estimated || vision.siteId == nil
                 ? String(localized: "Site estimé sans identifiant : rien à confirmer pour l’instant.")
                 : String(localized: "Ce site ne peut pas être confirmé pour l’instant."))
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .multilineTextAlignment(.leading)
        }
    }

    private func visionMeta(_ vision: RadioLogTaCandidates.Candidate) -> String? {
        var parts: [String] = []
        if let kind = RadioLogTaVisionText.kindLabel(vision.kind, market: candidate.market) { parts.append(kind) }
        let operators = candidate.operators.filter { $0.uppercased() != "ALL" }
        if !operators.isEmpty { parts.append(operators.joined(separator: ", ")) }
        if !vision.generations.isEmpty { parts.append(vision.generations.joined(separator: " ")) }
        if candidate.isRanked, let center = vision.distanceToZoneCenterMeters {
            parts.append(String(localized: "\(Self.unbreakable(SQUnits.distance(meters: center))) du centre de la zone"))
        } else if let nearest = vision.nearestReadingMeters {
            parts.append(String(localized: "\(Self.unbreakable(SQUnits.distance(meters: nearest))) de ton relevé le plus proche"))
        }
        if !vision.hasPosition { parts.append(String(localized: "position masquée")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// « 80 m » ne se coupe jamais entre le nombre et l'unité, même en très grande taille de texte.
    private static func unbreakable(_ distance: String) -> String {
        distance.replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    /// « à 240 m · possible · 60 % · sans TA · Orange » ; « confiance 60 % » sans niveau servi.
    static func metaLine(_ candidate: RadioLogCandidate) -> String? {
        var parts: [String] = []
        if let distanceLabel = candidate.distanceLabel {
            parts.append(HypothesisDisplayLevel.unbreakable(String(localized: "à \(distanceLabel)")))
        }
        if let level = candidate.hypothesisLevel {
            parts.append(HypothesisDisplayLevel.scoreText(level: level, score: candidate.confidenceScore, taCapped: candidate.taCapped))
        } else if let confidenceScore = candidate.confidenceScore {
            parts.append(String(localized: "confiance \(confidenceScore) %"))
        }
        let operators = candidate.operators.filter { $0.uppercased() != "ALL" }
        if !operators.isEmpty { parts.append(operators.joined(separator: ", ")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Aperçu cartographique d'un site du journal — le bouton « Carte » de la carte.
struct RadioLogSiteMapSheet: View {
    let site: RadioLogSite
    @State private var region: MKCoordinateRegion

    init(site: RadioLogSite) {
        self.site = site
        _region = State(
            initialValue: MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: site.latitude ?? 46.6, longitude: site.longitude ?? 2.5),
                span: MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.03)
            )
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SQRegionMap(region: $region, items: pins) { pin in
                    MapAnnotation(coordinate: pin.coordinate) {
                        Image(systemName: "dot.scope")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(P.accent)
                            .padding(6)
                            .background(P.card, in: Circle())
                            .sqShadowSoft()
                    }
                }
                Text("Position médiane des \(site.logCount) relevés de ce site — ce n'est pas la position de l'antenne.")
                    .font(SQType.caption)
                    .foregroundStyle(P.muted)
                    .multilineTextAlignment(.center)
                    .padding(SQSpace.lg)
            }
            .background { SQPageSurface().ignoresSafeArea() }
            .sqSheetBar(Text(site.nodeLabel), closeIdentifier: "radioLogs.siteMap.close")
        }
    }

    private var pins: [SQMapPin] {
        guard let latitude = site.latitude, let longitude = site.longitude else { return [] }
        return [SQMapPin(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude))]
    }
}

/// Ce que les anneaux TA permettent de dire, d'après le serveur (TA-VISION r1.2) — ou
/// pourquoi rien n'est classé. Le tracé local reste là hors ligne, présenté comme non classé.
struct RadioLogTaVisionSummaryView: View {
    let state: RadioLogIdentifyPicker.TaVisionState
    /// Des anneaux locaux sont tracés : hors ligne, on dit qu'ils restent visibles.
    var hasLocalRings = false

    var body: some View {
        switch state {
        case .loading:
            EmptyView()
        case let .served(response):
            let summary = RadioLogTaVisionText.summary(response)
            card(headline: summary.headline, detail: summary.detail, lines: summary.lines, tone: summary.tone)
        case .unavailable:
            card(
                headline: String(localized: "Classement indisponible pour l’instant."),
                detail: hasLocalRings
                    ? String(localized: "Les anneaux restent tracés, rien n’est trié.")
                    : nil,
                lines: [],
                tone: .neutral
            )
        case let .premiumRequired(message):
            card(headline: message, detail: nil, lines: [], tone: .neutral)
        }
    }

    private func card(headline: String, detail: String?, lines: [String], tone: RadioLogTaVisionText.Tone) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Label {
                Text(headline)
                    .font(SQFont.body(14, .bold))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: icon(for: tone))
                    .font(SQFont.body(13, .semibold))
            }
            .foregroundStyle(ink(for: tone))
            if let detail {
                Text(detail)
                    .font(SQType.caption)
                    .foregroundStyle(P.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .font(SQType.caption)
                    .monospacedDigit()
                    .foregroundStyle(P.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(SQSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(soft(for: tone), in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("radioLogs.identify.taVision")
    }

    private func icon(for tone: RadioLogTaVisionText.Tone) -> String {
        switch tone {
        case .good: return "scope"
        case .warning: return "exclamationmark.triangle.fill"
        case .neutral: return "info.circle"
        }
    }

    private func ink(for tone: RadioLogTaVisionText.Tone) -> Color {
        switch tone {
        case .good: return OutageTint.resolvedInk
        case .warning: return OutageTint.degradedInk
        case .neutral: return P.ink
        }
    }

    private func soft(for tone: RadioLogTaVisionText.Tone) -> Color {
        switch tone {
        case .good: return SQColor.successSoft
        case .warning: return SQColor.warningSoft
        case .neutral: return P.chip
        }
    }
}
