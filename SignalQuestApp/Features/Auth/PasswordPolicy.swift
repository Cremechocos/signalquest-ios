import Foundation

/// Règle de mot de passe du serveur (inscription, réinitialisation, changement) :
/// 8 à 100 caractères, avec au moins une lettre et un chiffre. Une seule source pour
/// la ligne d'aide, la coche, l'erreur sous le champ et l'état du bouton.
enum PasswordPolicy {
    static let minLength = 8
    static let maxLength = 100

    enum Shortfall: Equatable {
        case tooShort
        case tooLong
        case missingLetter
        case missingDigit
        case missingLetterAndDigit
    }

    /// Ce qui manque, dans l'ordre où le membre peut le corriger ; `nil` si la règle est respectée.
    /// Longueur en unités UTF-16 et lettres/chiffres ASCII, comme le contrôle du serveur.
    static func shortfall(_ password: String) -> Shortfall? {
        let length = password.utf16.count
        if length < minLength { return .tooShort }
        if length > maxLength { return .tooLong }
        let hasLetter = password.unicodeScalars.contains { ("A"..."Z").contains($0) || ("a"..."z").contains($0) }
        let hasDigit = password.unicodeScalars.contains { ("0"..."9").contains($0) }
        switch (hasLetter, hasDigit) {
        case (true, true): return nil
        case (false, true): return .missingLetter
        case (true, false): return .missingDigit
        case (false, false): return .missingLetterAndDigit
        }
    }

    static func isValid(_ password: String) -> Bool { shortfall(password) == nil }

    /// Phrase d'aide affichée sous le champ, avant toute saisie.
    static var requirementHint: String { String(localized: "8 caractères minimum, avec une lettre et un chiffre") }

    /// Erreur à montrer pour un mot de passe non vide qui ne respecte pas la règle.
    static func issueMessage(_ password: String) -> String? {
        guard !password.isEmpty, let shortfall = shortfall(password) else { return nil }
        switch shortfall {
        case .tooShort: return String(localized: "Le mot de passe doit faire au moins 8 caractères.")
        case .tooLong: return String(localized: "Le mot de passe doit faire 100 caractères au plus.")
        case .missingLetter: return String(localized: "Ajoute au moins une lettre.")
        case .missingDigit: return String(localized: "Ajoute au moins un chiffre.")
        case .missingLetterAndDigit: return String(localized: "Ajoute au moins une lettre et un chiffre.")
        }
    }
}
