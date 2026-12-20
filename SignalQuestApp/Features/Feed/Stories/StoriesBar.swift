import SwiftUI

struct StoriesBar: View {
    let stories: [SocialStory]
    let currentUser: AuthUser?
    var onCompose: () -> Void
    var onSelect: (SocialStory) -> Void
    var onHide: ((SocialStory) -> Void)? = nil
    var viewedIds: Set<String> = []

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var columnWidth: CGFloat = 56

    var body: some View {
        // Le rail défile dans le ScrollView vertical du fil. Seul l'effet visuel
        // change en sortant par le haut, sans recueillir l'offset à chaque image.
        if #available(iOS 17, *), !reduceMotion {
            rail.scrollTransition(topLeading: .interactive.threshold(.visible(0.96)),
                                  bottomTrailing: .identity, axis: .vertical) { content, phase in
                content
                    .opacity(phase.isIdentity ? 1 : 0)
                    .scaleEffect(phase.isIdentity ? 1 : 0.94, anchor: .bottom)
            }
        } else {
            rail
        }
    }

    private var rail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: typeSize.isAccessibilitySize ? SQSpace.lg : SQSpace.xs2) {
                // Séparer le raccourci de création de la première story. Les
                // noms voisins doivent rester distincts, même au format compact.
                composeBubble.padding(.trailing, SQSpace.sm2)
                ForEach(stories) { story in
                    let viewed = story.viewedByMe == true || viewedIds.contains(story.id)
                    Button {
                        Haptics.light()
                        onSelect(story)
                    } label: {
                        StoryBubble(story: story, viewed: viewed, labelWidth: max(52, columnWidth))
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(SQElision.apply(String(localized: "Story de \(story.author.displayName)"), name: story.author.displayName))
                    .accessibilityInputLabels([Text(verbatim: story.author.displayName)])
                    .accessibilityValue(viewed ? "Déjà vue" : "Pas encore vue")
                    .accessibilityIdentifier("feed.story.\(story.id)")
                    .contextMenu {
                        if story.isMine != true, let onHide {
                            Button { onHide(story) } label: {
                                Label(SQElision.apply(String(localized: "Masquer les stories de \(story.author.displayName)"),
                                                      name: story.author.displayName), systemImage: "eye.slash")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.vertical, SQSpace.xxs)
        }
    }

    private var composeBubble: some View {
        Button {
            Haptics.light()
            onCompose()
        } label: {
            VStack(spacing: SQSpace.xs2) {
                Group {
                    if let currentUser, !currentUser.displayName.isEmpty {
                        SQAvatar(url: currentUser.avatarUrl, name: currentUser.displayName, size: StoryBubble.avatarSize)
                    } else {
                        Image(systemName: "person.fill")
                            .font(SQType.title)
                            .foregroundStyle(SQColor.chipInk)
                            .frame(width: StoryBubble.avatarSize, height: StoryBubble.avatarSize)
                            .background(SQColor.chip, in: SQAvatarShape())
                    }
                }
                .padding(StoryBubble.ringGap)
                .overlay { SQAvatarShape().strokeBorder(SQColor.separator, lineWidth: 2) }
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(SQColor.onInk)
                        .frame(width: 20, height: 20)
                        .background(SQColor.label, in: Circle())
                        .overlay { Circle().stroke(SQColor.bg, lineWidth: 2) }
                        .offset(x: 2, y: 2)
                }
                Text("Ta story")
                    .font(SQType.caption(.semibold))
                    .foregroundStyle(SQColor.label)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: max(56, columnWidth))
                    .accessibilityIdentifier("feed.story.name")
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel("Ta story")
        .accessibilityHint("Ajouter à ta story")
        .accessibilityIdentifier("feed.story.compose")
    }
}

struct StoryBubble: View {
    let story: SocialStory
    var viewed: Bool? = nil
    /// L'accueil conserve sa largeur de départ, le fil ajuste les colonnes au texte.
    var labelWidth: CGFloat = 68
    static let avatarSize: CGFloat = 42
    static let ringGap: CGFloat = 4

    var body: some View {
        let isViewed = viewed ?? (story.viewedByMe == true)
        VStack(spacing: SQSpace.xs2) {
            Group {
                if let url = story.author.avatarUrl {
                    SQAvatar(url: url, name: story.author.displayName, size: Self.avatarSize)
                } else {
                    Text(verbatim: String(story.author.displayName.prefix(1)).uppercased())
                        .font(SQType.callout(.bold))
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .foregroundStyle(SQColor.onInk)
                        .frame(width: Self.avatarSize, height: Self.avatarSize)
                        .background(SQColor.label, in: SQAvatarShape())
                }
            }
                .padding(Self.ringGap)
                .overlay {
                    if isViewed {
                        SQAvatarShape().strokeBorder(SQColor.separator, lineWidth: 2)
                    } else {
                        SQStoryRing(lineWidth: 2.5)
                    }
                }
                .sqAnimation(SQMotion.standard, value: isViewed)
                .accessibilityHidden(true)
            Text(verbatim: story.author.displayName)
                .font(SQType.caption(.semibold))
                .foregroundStyle(SQColor.label)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: labelWidth)
                .accessibilityIdentifier("feed.story.name")
        }
        .contentShape(Rectangle())
    }
}
