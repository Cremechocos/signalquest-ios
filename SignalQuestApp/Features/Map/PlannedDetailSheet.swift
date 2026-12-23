import CoreLocation
import SwiftUI

/// Fiche détaillée d'un site prévisionnel : statut d'activation (croisé ANFR),
/// technologies prévues vs en service, et métadonnées (code site, commune, dates).
/// Même squelette que `OutageDetailSheet` pour une cohérence visuelle.
struct PlannedDetailSheet: View {
    let site: PlannedSiteLive
    let operatorLabel: String
    let operatorAccent: Color
    /// Fiche ANFR du support apparié : c'est elle qui porte l'adresse postale,
    /// le flux prévisionnel n'en a pas.
    var antennas: AntennasServicing?

    @State private var anfr: AntennaCoreDetails?
    @State private var isLoadingAddress = false
    /// Repli sans support apparié : l'adresse approchée de la position du site.
    @State private var geocodedAddress: String?

    private var status: PlannedActivationStatus { site.activation?.status ?? .planned }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                header
                statusBanner
                addressSection
                if !plannedTechs.isEmpty { technologiesSection }
                infoSection
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.top, SQSpace.lg)
            .padding(.bottom, SQSpace.xl)
        }
        .background { SQPageSurface().ignoresSafeArea() }
        .sqSheetBar("Site prévisionnel", closeIdentifier: "planned.detail.close")
        .presentationDetents([.height(460), .medium, .large])
        .sqSheet(background: SQColor.bg)
        .task(id: site.id) { await loadAddress() }
    }

    // MARK: Adresse

    private var supId: String? { site.activation?.supId.flatMap { $0.isEmpty ? nil : $0 } }
    private var isProximityMatch: Bool { site.activation?.matchType == "proximity" }

    @ViewBuilder
    private var addressSection: some View {
        let anfrAddress = anfr?.fullAddress
        if anfrAddress != nil || geocodedAddress != nil || isLoadingAddress {
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text("Adresse")
                    .font(SQType.heading)
                    .foregroundStyle(SQColor.label)
                if let address = anfrAddress ?? geocodedAddress {
                    Text(verbatim: address)
                        .font(SQFont.body(15, .semibold))
                        .foregroundStyle(SQColor.label)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("planned.detail.address")
                    Text(verbatim: addressSource(isANFR: anfrAddress != nil))
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: SQSpace.sm) {
                        SQSpinner()
                        Text("Recherche de l'adresse…")
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                }
            }
            .padding(SQSpace.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sqCardBackground()
        }
    }

    /// D'où vient l'adresse : la même station ANFR, le support le plus proche (à
    /// vérifier), ou la seule position du site.
    private func addressSource(isANFR: Bool) -> String {
        guard isANFR else { return String(localized: "Adresse approchée d'après la position du site.") }
        if isProximityMatch, let distance = site.activation?.distanceM {
            return String(localized: "Adresse du support ANFR le plus proche, à \(SQUnits.distance(meters: distance)) : à vérifier.")
        }
        return String(localized: "Adresse du support ANFR de cette station.")
    }

    private func loadAddress() async {
        isLoadingAddress = true
        defer { isLoadingAddress = false }
        if let supId, let antennas, let operatorName = site.operator, !operatorName.isEmpty {
            let details = try? await antennas.details(
                id: supId,
                market: site.market ?? "FR",
                operatorName: operatorName,
                anfrCode: site.activation?.anfrStationId
            )
            if let core = details?.core, core.fullAddress != nil {
                anfr = core
                return
            }
        }
        guard let lat = site.lat, let lon = site.lon,
              let placemark = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: lat, longitude: lon)).first
        else { return }
        let street = [placemark.subThoroughfare, placemark.thoroughfare].compactMap { $0 }.joined(separator: " ")
        let city = [placemark.postalCode, placemark.locality].compactMap { $0 }.joined(separator: " ")
        let parts = [street, city].filter { !$0.isEmpty }
        if !parts.isEmpty { geocodedAddress = parts.joined(separator: ", ") }
    }

    /// L'opérateur en petites capitales, le code du site, puis le statut, en tête du contenu :
    /// le titre « Site prévisionnel » et la croix sont dans l'en-tête fixe.
    private var header: some View {
        HStack(alignment: .top, spacing: SQSpace.sm2) {
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                // La pastille de l'opérateur accompagne son nom : la couleur ne le porte pas seule.
                HStack(spacing: SQSpace.xs2) {
                    Circle().fill(operatorAccent).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(verbatim: operatorLabel).sqKicker()
                }
                Text(site.codeSite ?? site.idStation ?? String(localized: "Site prévisionnel"))
                    .font(SQType.title)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .sqHeader()
                HStack(spacing: SQSpace.xs) {
                    Image(systemName: statusGlyph)
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                    Text(statusLabel)
                        .font(SQFont.body(14.5, .semibold))
                }
                // L'encre, pas le hex du marqueur : l'ambre posé en texte tombe à ~2:1.
                .foregroundStyle(statusInk)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var statusBanner: some View {
        HStack(spacing: SQSpace.sm) {
            Image(systemName: statusGlyph)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(statusInk)
                .accessibilityHidden(true)
            Text(statusDescription)
                .font(SQType.subhead)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(SQSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(statusColor.opacity(0.12), in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
    }

    private var technologiesSection: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text("Technologies prévues")
                .font(SQType.heading)
                .foregroundStyle(SQColor.label)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(plannedTechs, id: \.self) { tech in
                    let state = techState(tech)
                    // Symbole ET valeur d'accessibilité : l'état d'une technologie ne tient plus à
                    // la seule couleur.
                    HStack(spacing: 4) {
                        Image(systemName: state.symbol)
                            .font(.caption2.weight(.bold))
                            .accessibilityHidden(true)
                        Text(tech)
                    }
                    .font(SQFont.body(12, .semibold))
                    .foregroundStyle(state.color)
                    .sqSingleLine()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(state.color.opacity(0.14), in: Capsule(style: .continuous))
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(state.label)
                }
            }
            HStack(spacing: SQSpace.md) {
                legendItem(.inService)
                legendItem(.pending)
                legendItem(.planned)
            }
            .font(SQType.micro)
            .foregroundStyle(SQColor.labelSecondary)
        }
    }

    private func legendItem(_ state: TechState) -> some View {
        HStack(spacing: 4) {
            Image(systemName: state.symbol)
                .font(.caption2.weight(.bold))
                .foregroundStyle(state.color)
                .accessibilityHidden(true)
            Text(verbatim: state.label)
        }
    }

    /// La commune en casse française (« Aix-en-Provence »), comme sur la fiche de panne : `capitalized`
    /// mettait une capitale aux petits mots.
    nonisolated static func communeName(_ raw: String?) -> String? {
        guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return ANFRText.city(name)
    }

    private var infoSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            infoRow("Opérateur", operatorLabel)
            infoRow("Code site", site.codeSite)
            infoRow("Station ANFR", site.activation?.anfrStationId ?? (site.activation?.matchType == "anfr" ? site.idStation : nil))
            infoRow("Support ANFR", supId)
            infoRow("Appariement ANFR", matchLabel)
            infoRow("Distance antenne", site.activation?.distanceM.map { SQUnits.distance(meters: $0) })
            infoRow("Commune", Self.communeName(site.commune ?? anfr?.commune))
            infoRow("Code postal", anfr?.postalCode)
            infoRow("Département", site.departement)
            infoRow("Code INSEE", site.insee)
            infoRow("Coordonnées", coordinatesLabel)
            infoRow("Support", nearestSupport(anfr?.siteInfo.supportType ?? anfr?.technical.supportType))
            infoRow("Hauteur du support", nearestSupport(anfr?.siteInfo.displayedSupportHeightMeters.map { SQUnits.height(meters: $0) }))
            infoRow("Propriétaire du support", nearestSupport(anfr?.siteInfo.supportOwner))
            infoRow("Activation 5G prévue", formattedDate(site.date5g, dayOnly: true))
            infoRow(String(localized: "Mise en service"), formattedDate(site.activation?.lastInServiceDate, dayOnly: true))
            infoRow("Mise à jour de l'opérateur", formattedDate(site.sourceUpdatedAt))
        }
        .padding(.vertical, SQSpace.xs)
        .sqCardBackground()
    }

    /// Appariement par proximité : ces trois lignes décrivent un autre support, voisin du site.
    private func nearestSupport(_ value: String?) -> String? {
        guard let value, !value.isEmpty, isProximityMatch else { return value }
        return String(localized: "\(value) (support le plus proche)")
    }

    private var matchLabel: String? {
        switch site.activation?.matchType {
        case "anfr": return String(localized: "Même station")
        case "proximity": return String(localized: "Support le plus proche")
        default: return nil
        }
    }

    private var coordinatesLabel: String? {
        guard let lat = site.lat, let lon = site.lon else { return nil }
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(5))
        return "\(lat.formatted(style)), \(lon.formatted(style))"
    }

    @ViewBuilder
    private func infoRow(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            HStack(alignment: .top) {
                Text(LocalizedStringKey(label))
                    .font(SQType.subhead)
                    .foregroundStyle(SQColor.labelSecondary)
                Spacer()
                Text(value)
                    .font(SQFont.body(14, .semibold))
                    .foregroundStyle(SQColor.label)
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, SQSpace.md)
            .padding(.vertical, SQSpace.sm + 1)
            Divider().overlay(SQColor.separator).padding(.leading, SQSpace.md)
        }
    }

    // MARK: Statut

    private var plannedTechs: [String] {
        let planned = site.activation?.plannedTechnologies ?? []
        return planned.isEmpty ? site.technologies : planned
    }

    private enum TechState {
        case inService, pending, planned

        var color: Color {
            switch self {
            case .inService: return SQColor.success
            case .pending: return SQColor.warning
            case .planned: return SQColor.labelSecondary
            }
        }

        var symbol: String {
            switch self {
            case .inService: return "checkmark.circle.fill"
            case .pending: return "clock.fill"
            case .planned: return "calendar"
            }
        }

        var label: String {
            switch self {
            case .inService: return String(localized: "En service")
            case .pending: return String(localized: "En attente")
            case .planned: return String(localized: "Prévue")
            }
        }
    }

    private func techState(_ tech: String) -> TechState {
        let active = site.activation?.activeTechnologies ?? []
        let confirmed = site.activation?.confirmedTechnologies ?? []
        let pending = site.activation?.pendingTechnologies ?? []
        if active.contains(tech) || confirmed.contains(tech) { return .inService }
        if pending.contains(tech) { return .pending }
        return .planned
    }

    private var statusLabel: String {
        switch status {
        case .active: return String(localized: "Site actif")
        case .upgradePending: return String(localized: "Upgrade en attente")
        case .declared: return String(localized: "Station déclarée")
        case .planned: return String(localized: "Site prévu")
        }
    }

    // Même source de vérité que la pastille sur la carte → fiche et marqueur
    // affichent toujours la même couleur de statut (déclaré = bleu, pas gris).
    private var statusColor: Color { MapExplorerView.plannedStatusColor(status) }
    /// La même lecture en version encre, pour le texte et les pictogrammes.
    private var statusInk: Color { MapExplorerView.plannedStatusInk(status) }

    private var statusGlyph: String {
        switch status {
        case .active: return "checkmark.seal.fill"
        case .upgradePending: return "arrow.up.circle.fill"
        case .declared: return "doc.text.fill"
        case .planned: return "clock.fill"
        }
    }

    private var statusDescription: String {
        let pending = site.activation?.pendingTechnologies ?? []
        switch status {
        case .active:
            return String(localized: "Site en service — toutes les technologies prévues émettent.")
        case .upgradePending:
            return pending.isEmpty
                ? String(localized: "Site en service, mise à niveau en cours.")
                : String(localized: "Site en service ; reste à activer : \(pending.formatted(.list(type: .and))).")
        case .declared:
            return String(localized: "Station enregistrée à l'ANFR, pas encore d'émetteur actif.")
        case .planned:
            return String(localized: "Site annoncé au prévisionnel, pas encore construit.")
        }
    }

    /// `dayOnly` : date du registre sans heure, lue à minuit UTC et dite en UTC (le fuseau de
    /// l'appareil afficherait la veille aux Antilles, en Guyane ou au Canada).
    private func formattedDate(_ date: Date?, dayOnly: Bool = false) -> String? {
        guard let date else { return nil }
        let out = DateFormatter()
        out.locale = Locale.autoupdatingCurrent
        out.dateStyle = .medium
        out.timeStyle = .none
        if dayOnly { out.timeZone = TimeZone(secondsFromGMT: 0) }
        return out.string(from: date)
    }
}
