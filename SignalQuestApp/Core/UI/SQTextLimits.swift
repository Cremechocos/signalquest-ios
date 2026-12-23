import Foundation

extension String {
    /// Début du texte tenant dans `limit` unités UTF-16, la façon dont le serveur compte.
    /// Coupe entre deux caractères, jamais au milieu d'un emoji.
    func sqPrefix(utf16 limit: Int) -> String {
        guard utf16.count > limit else { return self }
        var result = ""
        var units = 0
        for character in self {
            units += character.utf16.count
            if units > limit { break }
            result.append(character)
        }
        return result
    }
}
