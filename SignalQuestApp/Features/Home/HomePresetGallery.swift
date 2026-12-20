import SwiftUI

/// La sélection reste dans la feuille jusqu’à « Utiliser cette disposition ».
/// Le bouton de fermeture et le balayage ne modifient jamais le brouillon.
struct HomePresetGallery: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selection: HomeLayout.Preset
    private let onPick: (HomeLayout.Preset) -> Void

    init(current: HomeLayout.Preset?, onPick: @escaping (HomeLayout.Preset) -> Void) {
        _selection = State(initialValue: current ?? .nearby)
        self.onPick = onPick
    }

    var body: some View {
        VStack(spacing: SQSpace.sm) {
            ScrollView {
                VStack(alignment: .leading, spacing: SQSpace.lg) {
                    Text("Choisis une base. Tu pourras ensuite la modifier.")
                        .font(SQType.callout)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if typeSize >= .xxLarge {
                        VStack(spacing: SQSpace.md) {
                            ForEach(HomeLayout.Preset.allCases) { choice($0) }
                        }
                    } else {
                        Grid(horizontalSpacing: SQSpace.md, verticalSpacing: SQSpace.md) {
                            GridRow { choice(.nearby); choice(.essential) }
                            GridRow { choice(.field); choice(.community) }
                        }
                    }
                }
                .padding(.horizontal, SQSpace.lg)
                .padding(.vertical, SQSpace.sm)
            }
            GradientButton("Utiliser cette disposition", allowsMultiline: true) {
                onPick(selection)
                dismiss()
            }
            .accessibilityIdentifier("home.presets.apply")
            .keyboardShortcut(.defaultAction)
            .padding(.horizontal, SQSpace.lg)
            .padding(.bottom, SQSpace.sm)
        }
        .sqSheetBar("Dispositions", closeIdentifier: "home.presets.close", closeLabel: "Annuler")
        .sqSheet(background: SQColor.bg)
    }

    private func choice(_ preset: HomeLayout.Preset) -> some View {
        let selected = selection == preset
        let shape = RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous)
        return Button {
            Haptics.selection()
            selection = preset
        } label: {
            VStack(alignment: .leading, spacing: SQSpace.sm2) {
                if !typeSize.isAccessibilitySize {
                    HomePresetMiniature(preset: preset)
                        .aspectRatio(182 / 158, contentMode: .fit)
                        .frame(maxWidth: 200)
                        .clipShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: SQSpace.xs) {
                        Text(verbatim: preset.title)
                            .font(SQType.callout(.bold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if selected {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 16, weight: .semibold))
                        }
                    }
                    .foregroundStyle(selected ? SQColor.accentInk : SQColor.label)
                    Text(verbatim: preset.summary)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, SQSpace.xs)
                .padding(.bottom, SQSpace.xs2)
            }
            .padding(SQSpace.sm)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(SQColor.surface, in: shape)
            .overlay {
                shape.strokeBorder(selected ? SQColor.brandRed : SQColor.separator, lineWidth: selected ? 2 : 1)
            }
            .contentShape(shape)
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: preset.title))
        .accessibilityValue(Text(verbatim: preset.summary))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("home.presets.\(preset.rawValue)")
    }
}

/// Illustrations à l’échelle de la tuile. Aucune localisation, donnée de compte ou
/// requête cartographique. Les traits figurent le contenu sans inventer de mesure.
private struct HomePresetMiniature: View {
    let preset: HomeLayout.Preset

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 182, y: size.height / 158)
            var page = MiniPage(draw: context)
            page.paint(preset)
        }
        .background(SQColor.fill)
    }

    /// Repère de dessin commun de 182 × 158, y compris pour la carte et les courbes.
    private struct MiniPage {
        var draw: GraphicsContext

        mutating func paint(_ preset: HomeLayout.Preset) {
            let paper = Path(roundedRect: CGRect(x: 15, y: 11, width: 152, height: 190), cornerRadius: 17)
            draw.fill(paper, with: .color(SQColor.bg))
            draw.stroke(paper, with: .color(SQColor.label.opacity(0.13)), lineWidth: 1)
            title(String(localized: "Accueil"), at: CGPoint(x: 26, y: 27), size: 10)
            symbol("magnifyingglass", x: 132, y: 27)
            symbol("bell", x: 149, y: 27)
            switch preset {
            case .nearby:
                map()
                row(104, icon: "exclamationmark.triangle", color: SQColor.warning)
                row(139, icon: "antenna.radiowaves.left.and.right", color: SQColor.brandRed)
            case .essential:
                card(38, height: 32)
                title("5G", at: CGPoint(x: 32, y: 54), size: 9)
                bar(54, 52, 37, SQColor.ink2)
                box(112, 45, 39, 18, radius: 9, color: SQColor.label)
                symbol("speedometer", x: 132, y: 54, color: SQColor.onInk)
                row(75, icon: "exclamationmark.triangle", color: SQColor.warning)
                graph()
            case .field:
                ranking()
                row(113, icon: "waveform.path.ecg", color: SQColor.success)
                row(148, icon: "antenna.radiowaves.left.and.right", color: SQColor.brandRed)
            case .community:
                avatars()
                row(82, icon: "antenna.radiowaves.left.and.right", color: SQColor.info)
                row(117, icon: "star", color: SQColor.warning)
                card(152, height: 26)
            }
        }

        private func title(_ text: String, at point: CGPoint, size: CGFloat, anchor: UnitPoint = .leading) {
            let label = Text(verbatim: text).font(SQFont.displayFixed(size)).foregroundColor(SQColor.label)
            draw.draw(label, at: point, anchor: anchor)
        }

        private func symbol(_ name: String, x: CGFloat, y: CGFloat, color: Color = SQColor.label) {
            var glyph = draw.resolve(Image(systemName: name))
            glyph.shading = .color(color)
            draw.draw(glyph, in: CGRect(x: x - 5, y: y - 5, width: 10, height: 10))
        }

        private func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat,
                         radius: CGFloat, color: Color) {
            let rect = CGRect(x: x, y: y, width: width, height: height)
            draw.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
        }

        private func card(_ y: CGFloat, height: CGFloat) {
            box(24, y, 134, height, radius: 9, color: SQColor.surface)
        }

        private func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ tint: Color) {
            box(x, y, width, 4, radius: 2, color: tint)
        }

        private func row(_ y: CGFloat, icon: String, color: Color) {
            card(y, height: 30)
            box(31, y + 6, 18, 18, radius: 6, color: color.opacity(0.15))
            symbol(icon, x: 40, y: y + 15, color: color)
            bar(55, y + 9, 69, SQColor.ink2)
            bar(55, y + 17, 47, SQColor.label.opacity(0.18))
        }

        private func map() {
            let tile = Path(roundedRect: CGRect(x: 24, y: 38, width: 134, height: 61), cornerRadius: 9)
            draw.drawLayer { layer in
                layer.clip(to: tile)
                layer.fill(tile, with: .color(SQColor.surfaceMuted))
                layer.fill(Path(ellipseIn: CGRect(x: 112, y: 23, width: 39, height: 31)),
                           with: .color(SQColor.success.opacity(0.23)))
                var streets = Path()
                for x in stride(from: 4, to: 171, by: 13) {
                    streets.move(to: CGPoint(x: x, y: 38))
                    streets.addLine(to: CGPoint(x: x + 17, y: 99))
                }
                for y in stride(from: 49, to: 130, by: 10) {
                    streets.move(to: CGPoint(x: 24, y: y))
                    streets.addLine(to: CGPoint(x: 158, y: y - 32))
                }
                layer.stroke(streets, with: .color(SQColor.label.opacity(0.13)), lineWidth: 3)
                var river = Path()
                river.move(to: CGPoint(x: 19, y: 82))
                river.addCurve(to: CGPoint(x: 159, y: 103),
                               control1: CGPoint(x: 65, y: 50), control2: CGPoint(x: 95, y: 97))
                layer.stroke(river, with: .color(SQColor.info.opacity(0.38)), lineWidth: 9)
                var roads = Path()
                roads.move(to: CGPoint(x: 17, y: 97))
                roads.addLine(to: CGPoint(x: 78, y: 53))
                roads.addLine(to: CGPoint(x: 169, y: 66))
                roads.move(to: CGPoint(x: 50, y: 19))
                roads.addLine(to: CGPoint(x: 120, y: 121))
                roads.move(to: CGPoint(x: 133, y: 29))
                roads.addLine(to: CGPoint(x: 77, y: 106))
                layer.stroke(roads, with: .color(SQColor.surface), lineWidth: 4)
            }
            for (x, y, tint, icon) in [(62, 61, SQColor.danger, "exclamationmark.triangle"),
                                       (119, 54, SQColor.brandRed, "antenna.radiowaves.left.and.right"),
                                       (110, 82, SQColor.success, "speedometer")] {
                box(CGFloat(x - 9), CGFloat(y - 9), 18, 18, radius: 9, color: SQColor.surface)
                box(CGFloat(x - 8), CGFloat(y - 8), 16, 16, radius: 8, color: tint)
                symbol(icon, x: CGFloat(x), y: CGFloat(y), color: SQColor.surface)
            }
            box(82, 61, 18, 18, radius: 9, color: SQColor.info.opacity(0.18))
            box(86, 65, 10, 10, radius: 5, color: SQColor.surface)
            box(87, 66, 8, 8, radius: 4, color: SQColor.info)
        }

        private func graph() {
            card(110, height: 38)
            symbol("arrow.down", x: 39, y: 129, color: SQColor.success)
            bar(49, 124, 32, SQColor.ink2)
            bar(49, 132, 22, SQColor.label.opacity(0.18))
            var curve = Path()
            curve.addLines([CGPoint(x: 91, y: 137), CGPoint(x: 99, y: 131), CGPoint(x: 106, y: 133),
                            CGPoint(x: 113, y: 124), CGPoint(x: 119, y: 128), CGPoint(x: 129, y: 122),
                            CGPoint(x: 139, y: 124), CGPoint(x: 147, y: 118)])
            draw.stroke(curve, with: .color(SQColor.brandRed), lineWidth: 1.8)
            curve.addLine(to: CGPoint(x: 147, y: 140))
            curve.addLine(to: CGPoint(x: 91, y: 140))
            curve.closeSubpath()
            draw.fill(curve, with: .color(SQColor.brandRed.opacity(0.10)))
            box(144, 115, 6, 6, radius: 3, color: SQColor.brandRed)
        }

        private func ranking() {
            card(38, height: 70)
            let carriers = ["Orange", "Free", "Bouygues", "SFR"]
            for (index, name) in carriers.enumerated() {
                let y = CGFloat(49 + index * 15)
                bar(32, y, CGFloat([30, 21, 33, 17][index]), SQColor.ink2)
                bar(72, y, CGFloat([56, 41, 34, 26][index]), SQBrand.operatorColor(name))
                bar(138, y, 13, SQColor.labelSecondary)
            }
        }

        private func avatars() {
            card(38, height: 39)
            let accents = [SQColor.warning, SQColor.info, SQColor.brandRed, SQColor.success]
            for (index, initial) in ["L", "S", "K", "N"].enumerated() {
                let x = CGFloat(45 + index * 31)
                let ring = Path(ellipseIn: CGRect(x: x - 12, y: 46, width: 24, height: 24))
                draw.stroke(ring, with: .color(SQColor.brandRed), lineWidth: 1)
                box(x - 10, 48, 20, 20, radius: 10, color: accents[index].opacity(0.25))
                title(initial, at: CGPoint(x: x, y: 58), size: 9, anchor: .center)
            }
        }
    }
}
