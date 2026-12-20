import SwiftUI

/// Dans Photos les autres fils restent à portée. Le menu sous le titre conserve
/// la liste complète, dont Suivis et les préférences propres à chaque fil.
struct FeedMosaicNavigation: View {
    let select: (FeedTab) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: SQSpace.xs2) {
                forEachTab
            }
            .fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: .infinity, alignment: .leading)
            FlowRow(spacing: SQSpace.xs2) { forEachTab }
        }
        .padding(.bottom, SQSpace.xs)
    }

    @ViewBuilder private var forEachTab: some View {
        ForEach([FeedTab.forYou, .nearby, .photos, .saved]) { tab in
            let current = tab == .photos
            Button {
                if !current { select(tab) }
            } label: {
                Group {
                    if tab == .saved {
                        Image(systemName: "bookmark")
                    } else {
                        Text(LocalizedStringKey(tab.title))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(SQType.subhead(.semibold))
                .foregroundStyle(current ? SQColor.onInk : SQColor.label)
                .padding(.horizontal, tab == .saved ? SQSpace.sm : SQSpace.md)
                .padding(.vertical, SQSpace.sm)
                .frame(minWidth: 44, minHeight: 36)
                .background(current ? SQColor.label : SQColor.chip, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityLabel(Text(LocalizedStringKey(tab.title)))
            .accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityIdentifier("feed.mosaic.\(tab.rawValue)")
        }
    }
}
