import Foundation

/// Détecte le jeton `@…` ou `#…` en cours de frappe et applique le
/// remplacement.
///
/// Logique PURE, sans SwiftUI ni réseau : c'est la partie qui casse en silence.
/// Un jeton mal délimité insère la suggestion au mauvais endroit, découpe un mot
/// ou duplique le `@` — des défauts qu'aucune compilation ne signale et qu'un
/// test visuel rate une fois sur deux.
enum MentionAutocomplete {

    enum Kind: Equatable {
        case mention   // @pseudo
        case hashtag   // #tag

        var prefix: Character { self == .mention ? "@" : "#" }
    }

    struct Token: Equatable {
        let kind: Kind
        /// Texte saisi APRÈS le préfixe, sans le `@` ni le `#`.
        let query: String
        /// Plage du jeton complet, préfixe inclus.
        let range: Range<String.Index>
    }

    /// Longueur minimale avant d'interroger le serveur. Sous ce seuil, la
    /// requête ramènerait la moitié de la base pour rien.
    static let minimumQueryLength = 1

    /// Jeton actif à la position du curseur.
    ///
    /// `nil` dès que le curseur n'est plus dans un jeton — c'est ce qui ferme la
    /// liste de suggestions au bon moment. Un espace termine le jeton ; une
    /// adresse e-mail n'en ouvre pas (le `@` doit suivre un début de mot).
    static func activeToken(in text: String, cursor: String.Index) -> Token? {
        guard cursor <= text.endIndex else { return nil }
        var index = cursor
        var scanned = ""
        // Un pseudo peut contenir un point (« @jean.dupont », comme MENTION_PATTERN côté
        // serveur) ; un hashtag, non : « #5g. » est fini. On le sait au préfixe.
        var sawDot = false

        while index > text.startIndex {
            let previous = text.index(before: index)
            let character = text[previous]

            if character == "@" || character == "#" {
                // Le préfixe doit être en début de texte ou précédé d'une
                // séparation. Sans cette garde, « contact@site » proposerait des
                // mentions au milieu d'une adresse e-mail.
                let isStart = previous == text.startIndex
                let followsSeparator = !isStart && {
                    let before = text[text.index(before: previous)]
                    return before.isWhitespace || before.isNewline || before == "(" || before == "\n"
                }()
                guard isStart || followsSeparator else { return nil }
                if character == "#", sawDot { return nil }
                return Token(
                    kind: character == "@" ? .mention : .hashtag,
                    query: String(scanned.reversed()),
                    range: previous..<cursor
                )
            }

            // Un jeton ne franchit ni espace ni saut de ligne.
            if character.isWhitespace || character.isNewline { return nil }
            // Ni ponctuation terminale : « @nora, » a fini d'être saisi.
            if character == "," || character == ";" { return nil }
            if character == "." { sawDot = true }

            scanned.append(character)
            index = previous
            // Garde-fou : au-delà, ce n'est plus un pseudo mais du texte.
            if scanned.count > 40 { return nil }
        }
        return nil
    }

    /// Remplace le jeton par la valeur choisie et renvoie le texte + la nouvelle
    /// position du curseur.
    ///
    /// Une espace est ajoutée après l'insertion : sans elle, la frappe suivante
    /// rouvrirait immédiatement la liste sur le jeton qu'on vient de compléter.
    static func apply(
        _ replacement: String,
        to text: String,
        token: Token
    ) -> (text: String, cursorOffset: Int) {
        let inserted = "\(token.kind.prefix)\(replacement) "
        var updated = text
        updated.replaceSubrange(token.range, with: inserted)
        let offset = text.distance(from: text.startIndex, to: token.range.lowerBound) + inserted.count
        return (updated, offset)
    }

    // MARK: - Hashtags

    /// Un hashtag proposé pendant la frappe de `#…` : sans le `#`, avec son nombre de
    /// publications quand il vient des tendances.
    struct HashtagSuggestion: Equatable, Identifiable {
        let tag: String
        let postCount: Int?
        let isFollowed: Bool
        /// Tendance de la semaine (servie par la recherche, ou venue des tendances du fil).
        var isTrending = false
        var id: String { tag.lowercased() }
    }

    /// Suggestions tirées de la recherche servie (§A), dans l'ordre servi ; jamais les
    /// tendances ou les suivis locaux mêlés à une réponse du serveur (D-H1). Sans hashtag
    /// public, le serveur sert lui-même la liste de départ commune (D-H3, r2 §A-4) : une liste
    /// vide ne propose donc rien. Une entrée de départ n'a ni compteur ni badge.
    static func hashtagSuggestions(served: [HashtagSearchResult], query: String, limit: Int = 6) -> [HashtagSuggestion] {
        // Un tag déjà tapé en entier n'est pas reproposé, comme dans le repli local.
        let typed = fold(query.trimmingCharacters(in: CharacterSet(charactersIn: "# ")))
        return served.filter { fold($0.tag) != typed }.prefix(limit).map {
            HashtagSuggestion(tag: $0.tag, postCount: $0.isStarter ? nil : $0.postCount,
                              isFollowed: $0.isFollowed, isTrending: $0.isTrending && !$0.isStarter)
        }
    }

    /// Clé de comparaison des tags : sans casse ni accents (« Réseau » = « reseau »).
    static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
    }

    /// Repli quand la recherche servie échoue : la liste de départ du serveur, dans son ordre
    /// (D-H3), pour qu'une panne et le serveur proposent les mêmes mots.
    static let fallbackHashtags = ["speedtest", "5g", "4g", "fibre", "couverture", "panne"]

    /// Hashtags à proposer pour le jeton `#query`, comme sur les réseaux sociaux : les
    /// tendances d'abord (les plus utilisées en tête), puis ceux qu'on suit, puis le repli ;
    /// sans doublon de casse. Un `#` seul montre les tendances ; ensuite, seuls les tags qui
    /// COMMENCENT par la saisie, sans tenir compte des accents ni des majuscules.
    static func hashtagSuggestions(
        query: String,
        trending: [TrendingHashtag],
        followed: [String],
        limit: Int = 6
    ) -> [HashtagSuggestion] {
        func clean(_ raw: String) -> String {
            raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        }
        let followedKeys = Set(followed.map { fold(clean($0)) })
        var candidates: [HashtagSuggestion] = []
        var seen = Set<String>()
        func add(_ raw: String, count: Int?) {
            let tag = clean(raw)
            guard !tag.isEmpty, !tag.contains(where: \.isWhitespace), seen.insert(fold(tag)).inserted else { return }
            candidates.append(HashtagSuggestion(tag: tag, postCount: count, isFollowed: followedKeys.contains(fold(tag)),
                                                isTrending: count != nil))
        }
        for trend in trending.sorted(by: { $0.postCount > $1.postCount }) { add(trend.tag, count: trend.postCount) }
        for tag in followed { add(tag, count: nil) }
        for tag in fallbackHashtags { add(tag, count: nil) }
        let wanted = fold(clean(query))
        let matching = wanted.isEmpty ? candidates : candidates.filter { fold($0.tag).hasPrefix(wanted) && fold($0.tag) != wanted }
        return Array(matching.prefix(limit))
    }

    /// Extrait les pseudos mentionnés dans un texte finalisé, pour notifier les
    /// bonnes personnes à la publication.
    static func mentionedHandles(in text: String) -> [String] {
        var handles: [String] = []
        var current = ""
        var collecting = false
        var previous: Character?

        for character in text {
            if character == "@" {
                let atStart = previous == nil
                let afterSeparator = previous.map { $0.isWhitespace || $0.isNewline } ?? true
                collecting = atStart || afterSeparator
                current = ""
            } else if collecting {
                if character.isLetter || character.isNumber || character == "_" || character == "." || character == "-" {
                    current.append(character)
                } else {
                    if !current.isEmpty { handles.append(current) }
                    collecting = false
                    current = ""
                }
            }
            previous = character
        }
        if collecting, !current.isEmpty { handles.append(current) }
        // Dédoublonné en préservant l'ordre : mentionner deux fois la même
        // personne ne doit pas produire deux notifications.
        var seen = Set<String>()
        return handles.filter { seen.insert($0.lowercased()).inserted }
    }
}
