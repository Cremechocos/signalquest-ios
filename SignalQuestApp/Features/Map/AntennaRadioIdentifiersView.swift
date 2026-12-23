import SwiftUI
import UIKit

/// Les identifiants radio d'un site, rangés comme on les cherche sur le terrain :
/// l'identité du site d'abord (eNB / gNB), puis un bloc par secteur.
///
/// La version précédente empilait des lignes clé-valeur — « PCI », « Cell ID »,
/// huit valeurs à la suite — sans jamais dire quelle cellule appartenait à quel
/// secteur. C'est pourtant la seule question qu'on se pose devant un pylône :
/// *celui qui pointe vers moi, c'est lequel ?*
struct AntennaRadioIdentifiersView: View {
    let identifiers: AntennaCellIdentifiers
    /// Azimuts du site, pour donner son orientation à chaque secteur.
    let azimuths: [Double]
    let tint: Color
    /// Opérateur du site : sa convention dit quel azimut porte chaque numéro.
    var operatorName: String? = nil
    /// Partage du support : l'ordre des cônes en dépend en base 1 (`SectorOrientation`).
    var sectorContext = SectorOrientation.Context()

    @State private var expandedSector: Int?
    @State private var copiedValue: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.networkVocabulary) private var vocabulary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            siteIdentityRow
            ForEach(sectors) { sector in
                sectorCard(sector)
            }
            if !looseCells.isEmpty {
                looseCellsCard
            }
        }
    }

    // MARK: Identité du site

    private var siteIdentityRow: some View {
        HStack(spacing: 8) {
            if !identifiers.enb.isEmpty {
                identityTile(label: "eNB · \(vocabulary.label("4G"))", values: identifiers.enb, color: SQBrand.techColor("4G"))
            }
            if !identifiers.gnb.isEmpty {
                identityTile(label: "gNB · 5G", values: identifiers.gnb, color: SQBrand.techColor("5G"))
            }
            if identifiers.enb.isEmpty && identifiers.gnb.isEmpty {
                Text("Aucun identifiant de site connu pour cet opérateur.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func identityTile(label: String, values: [String], color: Color) -> some View {
        Button {
            copy(values.joined(separator: " "))
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Circle().fill(color).frame(width: 6, height: 6)
                    Text(label)
                        .font(SQType.micro)
                        .foregroundStyle(SQColor.labelSecondary)
                    Spacer(minLength: 0)
                    Image(systemName: copiedValue == values.joined(separator: " ") ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(SQColor.labelTertiary)
                }
                Text(values.prefix(2).map(Self.grouped).joined(separator: " · "))
                    .font(SQFont.archivo(17, .bold))
                    .monospacedDigit()
                    .foregroundStyle(SQColor.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(SQSpace.sm2)
            .sqSurface(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel("\(label), \(values.joined(separator: ", ")). Toucher pour copier.")
    }

    // MARK: Secteurs

    private func sectorCard(_ sector: RadioSector) -> some View {
        let isExpanded = expandedSector == sector.id
        return VStack(alignment: .leading, spacing: isExpanded ? 10 : 0) {
            Button {
                Haptics.light()
                withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) {
                    expandedSector = isExpanded ? nil : sector.id
                }
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: SQSpace.xs2) {
                        Text(sector.title)
                            .font(SQFont.archivo(13, .bold))
                            .foregroundStyle(SQColor.label)
                        Spacer(minLength: 0)
                        ForEach(sector.technologies, id: \.self) { tech in
                            Text(vocabulary.label(tech))
                                .font(SQFont.body(12, .bold))
                                .foregroundStyle(SQBrand.operatorBadgeForeground(for: SQBrand.techColor(tech), colorScheme: colorScheme))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(SQBrand.techColor(tech), in: Capsule(style: .continuous))
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(SQColor.labelTertiary)
                            .rotationEffect(.degrees(isExpanded ? 0 : -90))
                    }
                    if !sector.pcis.isEmpty {
                        FlowChips(items: sector.pcis.map { "PCI \($0.value)" }, tint: tint)
                    }
                    if !isExpanded, !sector.cells.isEmpty {
                        Text("\(sector.cells.count) cellule")
                            .font(SQType.micro)
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityHint(isExpanded ? "Toucher pour replier les cellules" : "Toucher pour voir les cellules")

            if isExpanded {
                ForEach(sector.cells) { cell in
                    cellRow(cell)
                }
                if sector.cells.isEmpty {
                    Text("Aucune cellule identifiée sur ce secteur.")
                        .font(SQType.micro)
                        .foregroundStyle(SQColor.labelSecondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SQSpace.md)
        .sqSurface(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
    }

    /// Une cellule : son identité en tête, ses caractéristiques radio en dessous.
    /// Un tap copie la valeur — sur le terrain, on la recopie dans un carnet ou
    /// un outil tiers, et retaper quinze chiffres est le meilleur moyen de se
    /// tromper.
    private func cellRow(_ cell: AntennaCellIdEntry) -> some View {
        Button {
            copy(cell.value)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: SQSpace.xs) {
                    Text(cell.ci.map { "CI \($0)" } ?? "ECI \(cell.value)")
                        .font(SQFont.archivo(13, .bold))
                        .monospacedDigit()
                        .foregroundStyle(SQColor.label)
                    Spacer(minLength: 0)
                    Image(systemName: copiedValue == cell.value ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(SQColor.labelTertiary)
                }
                if cell.ci != nil {
                    Text("ECI \(cell.value)")
                        .font(SQFont.body(12))
                        .monospacedDigit()
                        .foregroundStyle(SQColor.labelSecondary)
                }
                let facts = [
                    cell.band.map { SQUnits.band($0, technology: cell.tech) },
                    cell.frequency,
                    cell.earfcn.map { "EARFCN \($0)" },
                    cell.arfcn.map { "ARFCN \($0)" },
                    cell.pci.map { "PCI \($0)" }
                ].compactMap { $0 }
                if !facts.isEmpty {
                    FlowChips(items: facts, tint: SQColor.labelSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(SQSpace.sm)
            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.sm, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel("Cellule \(cell.value). Toucher pour copier.")
    }

    private var looseCellsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cellules non rattachées à un secteur")
                .font(SQFont.archivo(13, .bold))
                .foregroundStyle(SQColor.label)
            ForEach(looseCells) { cell in
                cellRow(cell)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SQSpace.md)
        .sqSurface(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
    }

    // MARK: Regroupement

    struct RadioSector: Identifiable {
        let id: Int
        let azimuth: Double?
        let pcis: [AntennaPciEntry]
        let cells: [AntennaCellIdEntry]

        var technologies: [String] {
            var seen: [String] = []
            for tech in pcis.compactMap(\.tech) + cells.compactMap(\.tech) where !seen.contains(tech) {
                seen.append(tech)
            }
            return seen.sorted(by: >) // 5G avant 4G
        }

        var title: String {
            guard let azimuth else { return String(localized: "Secteur \(id)") }
            return String(localized: "Secteur \(id) · \(AntennaAzimuth.degrees(azimuth))°")
        }
    }

    /// Un secteur par numéro connu. Une cellule sans secteur explicite est
    /// rattachée par son PCI : c'est le lien que le backend garantit, et sans lui
    /// la majorité des cellules resteraient orphelines.
    private var sectors: [RadioSector] {
        var pcisBySector: [Int: [AntennaPciEntry]] = [:]
        var sectorByPci: [String: Int] = [:]
        for entry in identifiers.pci {
            guard let sector = entry.sector else { continue }
            pcisBySector[sector, default: []].append(entry)
            sectorByPci[entry.value] = sector
        }
        var cellsBySector: [Int: [AntennaCellIdEntry]] = [:]
        for cell in identifiers.cellId {
            guard let sector = cell.sector ?? cell.pci.flatMap({ sectorByPci[$0] }) else { continue }
            cellsBySector[sector, default: []].append(cell)
        }
        let numbers = Set(pcisBySector.keys).union(cellsBySector.keys).sorted()
        let cones = SectorOrientation.numberedCones(azimuths, context: sectorContext)
        return numbers.map { number in
            RadioSector(
                id: number,
                azimuth: Self.azimuthIndex(forSector: number, operatorName: operatorName)
                    .flatMap { cones.indices.contains($0) ? cones[$0] : nil },
                pcis: pcisBySector[number] ?? [],
                cells: cellsBySector[number] ?? []
            )
        }
    }

    /// Rang de l'azimut d'un secteur, dans l'ordre publié par l'ANFR. SFR
    /// numérote à partir de 0, les autres opérateurs à partir de 1 ; en base 1
    /// (SECTOR-BASE-1), tous à partir de 1.
    static func azimuthIndex(forSector number: Int, operatorName: String?,
                             sectorBaseOne: Bool = SQFeatures.sectorBaseOne) -> Int? {
        let index = SectorNumbering.resolveMode(mccMnc: nil, operatorName: operatorName,
                                                sectorBaseOne: sectorBaseOne) == .zeroBased
            ? number : number - 1
        return index >= 0 ? index : nil
    }

    /// Ce qui n'a pu être rattaché à aucun secteur — affiché quand même, plutôt
    /// que perdu en silence.
    private var looseCells: [AntennaCellIdEntry] {
        var sectorByPci: [String: Int] = [:]
        for entry in identifiers.pci where entry.sector != nil {
            sectorByPci[entry.value] = entry.sector
        }
        return identifiers.cellId.filter { cell in
            cell.sector == nil && cell.pci.flatMap { sectorByPci[$0] } == nil
        }
    }

    // MARK: Copie

    private func copy(_ value: String) {
        UIPasteboard.general.string = value
        Haptics.success()
        UIAccessibility.post(notification: .announcement, argument: String(localized: "Copié"))
        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { copiedValue = value }
        Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            await MainActor.run {
                withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) {
                    if copiedValue == value { copiedValue = nil }
                }
            }
        }
    }

    /// Groupe les chiffres par trois — un eNB à six chiffres se lit et se recopie
    /// beaucoup plus sûrement ainsi.
    private static func grouped(_ value: String) -> String {
        guard value.count > 4, value.allSatisfy(\.isNumber) else { return value }
        var result = ""
        for (offset, character) in value.reversed().enumerated() {
            if offset > 0, offset % 3 == 0 { result.append(" ") }
            result.append(character)
        }
        return String(result.reversed())
    }
}

/// Puces qui passent à la ligne. `LazyVGrid` ne sait pas faire du flux libre, et
/// un `ScrollView` horizontal cacherait des valeurs qu'on cherche justement à
/// comparer d'un coup d'œil.
struct FlowChips: View {
    let items: [String]
    let tint: Color

    var body: some View {
        FlowLayout(spacing: 5) {
            ForEach(items, id: \.self) { item in
                // Encre sur la teinte : le cyan Bouygues ou l'orange sur leur propre
                // teinte restaient sous 4,5:1 (audit du 25/11).
                Text(item)
                    .font(SQFont.body(12, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(SQColor.label)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(tint.opacity(0.13), in: Capsule(style: .continuous))
            }
        }
    }
}

/// Disposition en flux : place les éléments de gauche à droite et passe à la
/// ligne quand la largeur est atteinte.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        Self.arrange(subviews.map { $0.sizeThatFits(.unspecified) },
                     maxWidth: proposal.width ?? .infinity, spacing: spacing).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // Les retours à la ligne viennent de la MÊME largeur que la mesure (la proposition),
        // pas de `bounds`, que SwiftUI arrondit au pixel : un dernier élément qui tenait au
        // point près passait à la ligne et chevauchait la vue suivante, mesurée pour une
        // seule ligne (IOS-046, bandes d'un site).
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let maxWidth = proposal.width ?? bounds.width
        for (index, origin) in Self.arrange(sizes, maxWidth: maxWidth, spacing: spacing).origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                                  proposal: ProposedViewSize(sizes[index]))
        }
    }

    /// Position de chaque élément et taille totale, pour une largeur donnée.
    static func arrange(_ sizes: [CGSize], maxWidth: CGFloat, spacing: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var width: CGFloat = 0
        for size in sizes {
            if x > 0, x + spacing + size.width > maxWidth {
                y += lineHeight + spacing
                x = 0
                lineHeight = 0
            }
            if x > 0 { x += spacing }
            origins.append(CGPoint(x: x, y: y))
            x += size.width
            lineHeight = max(lineHeight, size.height)
            width = max(width, x)
        }
        return (origins, CGSize(width: width, height: y + lineHeight))
    }
}
