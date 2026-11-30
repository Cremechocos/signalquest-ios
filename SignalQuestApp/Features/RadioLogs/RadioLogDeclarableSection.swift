import SwiftUI

/// « À déclarer · SFR » (OP-DECL-1, planche commune validée par Alexandre le 25/11, comme le
/// Web) : sous les candidats ordinaires, même quand il n'y en a aucun, après un filet pointillé.
/// Lignes sans rang, anneau pointillé, aucune présélection ; trois visibles, puis « Voir N
/// autres ». Toucher une ligne propose de déclarer l'opérateur du relevé sur ce support.
struct RadioLogDeclarableSection: View {
    let candidates: [RadioLogDeclarableCandidate]
    let site: RadioLogSite
    let onPick: (RadioLogDeclarableCandidate) -> Void
    @State private var expanded = false
    /// L'anneau suit la taille du texte, comme la ligne qu'il précède.
    @ScaledMetric(relativeTo: .body) private var ringSize: CGFloat = 20

    private static let visibleCount = 3

    var body: some View {
        if let first = candidates.first {
            let name = RadioLogIdentifyPicker.operatorName(forKey: first.declarableOperator, site: site)
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                DeclarableDashLine()
                    .stroke(SQColor.labelSecondary.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                    .frame(height: 1.5)
                    .accessibilityHidden(true)
                Text("À déclarer · \(name)")
                    .sqKicker()
                    .sqHeader()
                Text("Le nœud de ton relevé est déjà identifié sur ces supports, mais \(name) n’y est pas encore connu.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(shown) { candidate in
                    row(candidate)
                }
                if hiddenCount > 0 {
                    Button {
                        expanded = true
                    } label: {
                        Text("Voir \(hiddenCount) autres supports à déclarer")
                            .font(SQFont.body(14, .semibold))
                            .foregroundStyle(SQColor.accentInk)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, SQSpace.sm)
            .accessibilityIdentifier("radioLogs.identify.declarable")
        }
    }

    private var shown: [RadioLogDeclarableCandidate] {
        expanded ? candidates : Array(candidates.prefix(Self.visibleCount))
    }

    private var hiddenCount: Int {
        expanded ? 0 : max(0, candidates.count - Self.visibleCount)
    }

    private func row(_ candidate: RadioLogDeclarableCandidate) -> some View {
        Button {
            onPick(candidate)
        } label: {
            HStack(alignment: .top, spacing: SQSpace.sm2) {
                Circle()
                    .stroke(SQColor.label, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                    .frame(width: ringSize, height: ringSize)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: SQSpace.xxs) {
                    Text(candidate.label ?? String(localized: "Support \(candidate.siteId)"))
                        .font(SQFont.body(14, .bold))
                        .foregroundStyle(SQColor.label)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(meta(candidate))
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, SQSpace.xs)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("radioLogs.identify.declarable.\(candidate.siteId)")
    }

    /// « eNB 812777 identifié pour Orange · 350 m » ; sans opérateur servi, « déjà identifié ici ».
    private func meta(_ candidate: RadioLogDeclarableCandidate) -> String {
        let node = site.nodeLabel
        let names = candidate.identifiedOperators.map { RadioLogIdentifyPicker.operatorName(forKey: $0, site: site) }
        let identified = names.isEmpty
            ? String(localized: "\(node) déjà identifié ici")
            : String(localized: "\(node) identifié pour \(names.formatted(.list(type: .and)))")
        guard let distance = candidate.distanceMeters else { return identified }
        return identified + " · " + SQUnits.distance(meters: distance)
    }
}

/// Un trait horizontal, pour le filet pointillé.
private struct DeclarableDashLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}
