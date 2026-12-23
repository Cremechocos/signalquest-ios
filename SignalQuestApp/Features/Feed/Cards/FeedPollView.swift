import SwiftUI

/// Sondage rendu dans une carte du fil.
///
/// Vue distincte de `PollBubble` (messagerie) : celle-ci vit sur une surface
/// claire et non dans une bulle brique, et son modèle diffère. Le langage visuel
/// reste le même — barre de proportion derrière le libellé, part en pourcentage
/// à droite — pour qu'un sondage se reconnaisse d'un écran à l'autre.
struct FeedPollView: View {
    let poll: FeedPoll
    let onVote: (FeedPoll.Option) -> Void
    /// Dans une carte du fil, que VoiceOver lit d'un bloc : un bouton imbriqué y
    /// perd son texte, les choix ne se lisaient pas (« Toucher pour voter » ×3)
    /// et on ne pouvait pas voter. Le sondage s'énonce alors en entier et chaque
    /// choix devient une action « Voter : … » (lot F, F-48).
    var speaksAsOneElement = false

    var body: some View {
        if speaksAsOneElement {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: spokenSummary))
                .accessibilityActions {
                    // À rebours : mesuré à la sonde, SwiftUI expose ces actions
                    // dans l'ordre inverse ; VoiceOver propose ainsi le premier choix d'abord.
                    if poll.isOpen {
                        ForEach(poll.orderedOptions.reversed()) { option in
                            Button(String(localized: "Voter : \(option.label)")) { onVote(option) }
                        }
                    }
                }
        } else {
            content
        }
    }

    /// « Question ? Orange 50 %, sélectionné, SFR 30 %, Free 20 %. 13 votes, Clos »
    /// (parts révélées seulement après le vote ou à la clôture, comme à l'écran).
    private var spokenSummary: String {
        let revealed = poll.hasVoted || poll.hasExpired
        let options = poll.orderedOptions.map { option -> String in
            guard revealed else { return option.label }
            var text = "\(option.label) \(poll.share(of: option).formatted(.percent.precision(.fractionLength(0))))"
            if option.votedByMe { text += ", " + String(localized: "sélectionné") }
            return text
        }
        var votes = String(localized: "\(poll.totalVotes) vote")
        if poll.hasExpired { votes += ", " + String(localized: "Clos") }
        return [poll.question ?? "", options.joined(separator: ", "), votes]
            .filter { !$0.isEmpty }
            .joined(separator: ". ")
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    private var content: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            if let question = poll.question, !question.isEmpty {
                Text(verbatim: question)
                    .font(SQType.body(.semibold))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(poll.orderedOptions) { option in
                optionRow(option)
            }

            HStack(spacing: SQSpace.xs) {
                Text("\(poll.totalVotes) vote")
                if poll.hasExpired {
                    Text("·")
                    Text("Clos")
                } else if let expiresAt = poll.expiresAt {
                    Text("·")
                    Text("Clôture le \(expiresAt.sqFormatted(date: .medium))")
                }
            }
            .font(SQType.caption)
            .foregroundStyle(SQColor.labelSecondary)
        }
        .padding(SQSpace.md)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }

    /// Barre de résultat : visible pour toutes les réponses (le fond de la ligne est déjà
    /// `chip`, une barre `fill` s'y confondait), carmin pour la tienne.
    static func barFill(votedByMe: Bool) -> Color {
        votedByMe ? SQColor.brandRed.opacity(0.30) : SQColor.dots
    }

    @ViewBuilder
    private func optionRow(_ option: FeedPoll.Option) -> some View {
        // Les résultats ne se révèlent qu'APRÈS avoir voté (ou à la clôture) :
        // afficher les scores avant biaiserait le vote suivant.
        let revealed = poll.hasVoted || poll.hasExpired
        let share = poll.share(of: option)

        Button {
            guard poll.isOpen else { return }
            Haptics.selection()
            onVote(option)
        } label: {
            ZStack(alignment: .leading) {
                GeometryReader { geometry in
                    if revealed {
                        RoundedRectangle(cornerRadius: SQRadius.sm, style: .continuous)
                            .fill(Self.barFill(votedByMe: option.votedByMe))
                            .frame(width: max(0, geometry.size.width * share))
                    }
                }
                HStack(spacing: SQSpace.sm) {
                    if option.votedByMe {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(SQColor.accentInk)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: option.label)
                        .font(SQType.callout(option.votedByMe ? .semibold : .regular))
                        .foregroundStyle(SQColor.label)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 4)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: SQSpace.sm)
                    if revealed {
                        Text(share.formatted(.percent.precision(.fractionLength(0))))
                            .font(SQType.subhead(.semibold))
                            .foregroundStyle(SQColor.label)
                            .monospacedDigit()
                    }
                }
                .padding(.horizontal, SQSpace.md)
                .padding(.vertical, SQSpace.sm + 1)
            }
            .frame(minHeight: 44)
            .sqSurface(SQColor.chip, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
            .sqAnimation(SQMotion.smooth, value: revealed)
            .sqAnimation(SQMotion.snappy, value: share)
        }
        .buttonStyle(SQPressButtonStyle())
        .disabled(!poll.isOpen)
        // Un seul élément énoncé d'un bloc : « Fibre, 42 %, sélectionné ».
        // Balayer trois textes par option rendrait un sondage à quatre choix
        // interminable au lecteur d'écran.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: option.label))
        .accessibilityValue(
            revealed
                ? Text(share.formatted(.percent.precision(.fractionLength(0))))
                : Text("Toucher pour voter")
        )
        .accessibilityAddTraits(option.votedByMe ? [.isButton, .isSelected] : .isButton)
    }
}
