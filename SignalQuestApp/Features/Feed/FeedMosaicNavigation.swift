import SwiftUI

/// Dans Photos les autres fils restent à portée. Le menu sous le titre conserve
/// la liste complète, dont Suivis et les préférences propres à chaque fil.
struct FeedMosaicNavigation: View {
    let select: (FeedTab) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: SQSpace.xs2) {
                ForEach([FeedTab.forYou, .nearby, .photos]) { option($0) }
                Spacer(minLength: SQSpace.xs)
                option(.saved)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: SQSpace.xs2) {
                    ForEach([FeedTab.forYou, .nearby, .photos, .saved]) { option($0) }
                }
            }
        }
        .padding(.bottom, SQSpace.xs)
    }

    private func option(_ tab: FeedTab) -> some View {
        let current = tab == .photos
        return Button {
            if !current { select(tab) }
        } label: {
            Group {
                if tab == .saved {
                    Image(systemName: "bookmark")
                } else {
                    Text(LocalizedStringKey(tab.title))
                        .fixedSize(horizontal: true, vertical: true)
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
