import SwiftUI

enum ComposerFormat: String, CaseIterable {
    case photo, speedtest, observation

    var title: LocalizedStringKey {
        switch self {
        case .photo: "Photo"
        case .speedtest: "Test"
        case .observation: "Observation"
        }
    }

    var symbol: String {
        switch self {
        case .photo: "camera"
        case .speedtest: "speedometer"
        case .observation: "pencil.line"
        }
    }
}

/// Choix de la contribution. La sélection seule n'ouvre ni la caméra ni les photos.
struct ComposerFormatBar: View {
    let selection: ComposerFormat
    let busy: Bool
    let choose: (ComposerFormat) -> Void
    @Namespace private var selectionSpace
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let vertical = typeSize >= .xxLarge
        let layout = vertical ? AnyLayout(VStackLayout(spacing: SQSpace.xs))
                              : AnyLayout(HStackLayout(spacing: SQSpace.xs))
        layout {
            ForEach(ComposerFormat.allCases, id: \.self) { format in
                let selected = format == selection
                Button {
                    Haptics.selection()
                    choose(format)
                } label: {
                    let content = vertical ? AnyLayout(HStackLayout(spacing: SQSpace.sm))
                                           : AnyLayout(VStackLayout(spacing: SQSpace.xs))
                    content {
                        if busy && format == .speedtest {
                            SQSpinner().controlSize(.small)
                        } else {
                            Image(systemName: format.symbol)
                                .font(.system(size: 20, weight: .semibold))
                                .frame(height: 24)
                                .accessibilityHidden(true)
                        }
                        Text(format.title)
                            .font(SQType.caption(selected ? .bold : .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(selected ? SQColor.accentInk : SQColor.label)
                    .padding(.vertical, SQSpace.sm)
                    .frame(maxWidth: .infinity, minHeight: vertical ? 48 : 64)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
                                .fill(SQColor.surface)
                                .sqHaloShadowSoft()
                                .matchedGeometryEffect(id: "format", in: selectionSpace)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("composer.format.\(format.rawValue)")
            }
        }
        .padding(SQSpace.xs)
        .background(SQColor.chip, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        .sqAnimation(SQMotion.snappy, value: selection)
        .disabled(busy)
    }
}
