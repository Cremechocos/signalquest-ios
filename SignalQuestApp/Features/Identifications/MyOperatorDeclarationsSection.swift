import SwiftUI

/// Une ligne de « Mes déclarations » (OP-DECL-1 §2, comme le Web `MyOperatorDeclarations`) :
/// l'opérateur au contour pointillé, le support, les nœuds, le statut ; « Retirer » sur une
/// déclaration active seulement.
struct MyOperatorDeclarationRow: View {
    let declaration: MyOperatorDeclaration
    let isWithdrawing: Bool
    let onWithdraw: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Text(verbatim: MyOperatorDeclarationText.operatorName(declaration.operatorKey))
                .font(SQType.callout(.bold))
                .foregroundStyle(SQColor.label)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(SQColor.label, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                )
            Text(verbatim: MyOperatorDeclarationText.siteLine(declaration))
                .font(SQType.callout(.semibold))
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
            if let nodes = MyOperatorDeclarationText.nodesLine(declaration) {
                Text(verbatim: nodes)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle()
                    .fill(MyOperatorDeclarationText.statusTint(declaration.status))
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(verbatim: MyOperatorDeclarationText.statusLine(declaration))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if declaration.status == .supersededOfficial {
                Text("\(MyOperatorDeclarationText.operatorName(declaration.operatorKey)) figure maintenant dans les données officielles.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if declaration.status == .active {
                Button(action: onWithdraw) {
                    HStack(spacing: SQSpace.xs) {
                        if isWithdrawing { ProgressView().controlSize(.small) }
                        Text("Retirer")
                            .font(SQFont.body(14, .semibold))
                            .foregroundStyle(SQColor.dangerInk)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isWithdrawing)
                .accessibilityLabel(Text(MyOperatorDeclarationText.withdrawLabel(declaration)))
                .accessibilityIdentifier("identifications.declaration.withdraw.\(declaration.id)")
            }
        }
        .padding(.vertical, SQSpace.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("identifications.declaration.\(declaration.id)")
    }
}

/// Les textes de « Mes déclarations », à part pour être vérifiés sans écran.
enum MyOperatorDeclarationText {
    /// « Bouygues Telecom » ; la clé telle quelle pour un opérateur que l'app ne connaît pas.
    nonisolated static func operatorName(_ key: String) -> String {
        let brand = SQBrand.operatorColors(key)
        return brand.name != SQBrand.defaultOperator.name ? brand.name : key
    }

    /// « Support 900001 · Lyon » ; sans commune, le support seul.
    nonisolated static func siteLine(_ declaration: MyOperatorDeclaration) -> String {
        let site = String(localized: "Support \(declaration.siteId)")
        guard let commune = declaration.commune else { return site }
        return site + " · " + commune
    }

    /// « 4G · eNB 812777 » ; plusieurs nœuds séparés par des virgules.
    nonisolated static func nodesLine(_ declaration: MyOperatorDeclaration) -> String? {
        let nodes = declaration.nodes.compactMap { node -> String? in
            guard let kind = node.kind, let id = node.identifier else { return nil }
            return node.tech.isEmpty ? "\(kind) \(id)" : "\(node.tech) · \(kind) \(id)"
        }
        return nodes.isEmpty ? nil : nodes.joined(separator: ", ")
    }

    /// « Active · déclarée le 30 nov. 2026 » ; « relue le … » après un rejet.
    nonisolated static func statusLine(_ declaration: MyOperatorDeclaration) -> String {
        var parts: [String] = []
        switch declaration.status {
        case .active: parts.append(String(localized: "Active"))
        case .rejected: parts.append(String(localized: "Rejetée par la modération"))
        case .withdrawn: parts.append(String(localized: "Retirée"))
        case .supersededOfficial: parts.append(String(localized: "Inscrite officiellement"))
        case .unknown: break
        }
        if let declared = declaration.declaredAt {
            parts.append(String(localized: "déclarée le \(day(declared))"))
        }
        if declaration.status == .rejected, let reviewed = declaration.reviewedAt {
            parts.append(String(localized: "relue le \(day(reviewed))"))
        }
        return parts.joined(separator: " · ")
    }

    nonisolated static func withdrawLabel(_ declaration: MyOperatorDeclaration) -> String {
        String(localized: "Retirer \(operatorName(declaration.operatorKey)) du support \(declaration.siteId)")
    }

    static func statusTint(_ status: MyOperatorDeclaration.Status) -> Color {
        switch status {
        case .active: return SQColor.success
        case .rejected: return SQColor.dangerInk
        case .withdrawn, .unknown: return SQColor.labelTertiary
        case .supersededOfficial: return SQColor.label
        }
    }

    private nonisolated static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}

/// Un opérateur déclaré par la communauté dans le bloc Radio de la fiche (OP-DECL-1 §2, comme le
/// Web `SheetCommunityOperators`) : contour pointillé, sans couleur ni « officiel ». Hors zone
/// blanche, ni secteur ni fréquence inventés : le contrat ne fournit que les nœuds.
struct CommunityOperatorRow: View {
    let entry: CommunityOperator
    let operatorLabel: String
    /// Nom du leader de la zone blanche ; nil hors zone blanche ou leader inconnu.
    let leaderLabel: String?

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: operatorLabel)
                    .font(SQType.callout(.bold))
                    .foregroundStyle(SQColor.label)
                Text(verbatim: Self.badge(entry, leaderLabel: leaderLabel))
                    .font(SQType.caption(.semibold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(SQColor.label, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            )
            ForEach(entry.nodes, id: \.self) { node in
                Text(verbatim: Self.nodeLine(node, declaredAt: entry.declaredAt))
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Sur une zone blanche, les secteurs et les bandes sont ceux du leader, déjà dans la fiche.
            if !entry.isZoneBlanche {
                Text("Secteurs et fréquences pas encore connus.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, SQSpace.sm2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("antenna.detail.communityOperator.\(entry.operatorKey)")
    }

    /// « Déclaré par la communauté » ; sur une zone blanche, « Zone blanche · antennes d'Orange · … ».
    nonisolated static func badge(_ entry: CommunityOperator, leaderLabel: String?) -> String {
        guard entry.isZoneBlanche else { return String(localized: "Déclaré par la communauté") }
        guard let leaderLabel, !leaderLabel.isEmpty else {
            return String(localized: "Zone blanche · Déclaré par la communauté")
        }
        return SQElision.apply(String(localized: "Zone blanche · antennes de \(leaderLabel) · Déclaré par la communauté"),
                               name: leaderLabel)
    }

    /// « Nœud 4G eNB 1044071 · déclaré le 26 nov. 2026 ».
    nonisolated static func nodeLine(_ node: OperatorDeclarationNode, declaredAt: Date?) -> String {
        let kind = node.kind ?? ""
        let id = node.identifier ?? ""
        guard let declaredAt else { return String(localized: "Nœud \(node.tech) \(kind) \(id)") }
        let date = declaredAt.formatted(.dateTime.day().month(.abbreviated).year())
        return String(localized: "Nœud \(node.tech) \(kind) \(id) · déclaré le \(date)")
    }
}
