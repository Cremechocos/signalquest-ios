import Foundation
import SwiftUI

/// Les mots du pays du RÉSEAU pour ses technologies (décision d'Alexandre du 04/12, la même
/// que le site et Android) : au Canada, aux États-Unis et en Corée du Sud, la 4G se dit
/// « LTE », et « 4G » y a désigné le HSPA+ ; un Canadien lisait « 4G » sur un site Vidéotron
/// comme de la 3G. Le pays du réseau décide (MCC capté, sinon marché du site ou de la mesure),
/// jamais la langue ni le pays du lecteur ; inconnu, « 4G » reste. Seul le texte affiché change :
/// clés, filtres, couleurs, échelles et envois gardent « 4G ».
struct NetworkVocabulary: Equatable, Sendable {
    /// La 4G de ce réseau se dit « LTE ».
    let namesFourGLTE: Bool
    /// Sa 5G passe par n77/n78 (3,5 GHz), que les opérateurs canadiens vendent « 5G+ ».
    let hasAdvancedNR: Bool

    static let standard = NetworkVocabulary(namesFourGLTE: false, hasAdvancedNR: false)

    init(namesFourGLTE: Bool, hasAdvancedNR: Bool = false) {
        self.namesFourGLTE = namesFourGLTE
        self.hasAdvancedNR = namesFourGLTE && hasAdvancedNR
    }

    /// `mcc` : celui du réseau capté, qui l'emporte ; `marketCode` : le marché du site ou de la
    /// mesure ; `nrEvidence` : les bandes du site (« n78 », « 5G NR 3500 »), lues au Canada seulement.
    init(marketCode: String?, mcc: Int? = nil, nrEvidence: [String] = []) {
        let country = Self.networkCountry(marketCode: marketCode, mcc: mcc)
        self.init(namesFourGLTE: country.map(Self.lteCountries.contains) ?? false,
                  hasAdvancedNR: country == "CA" && Self.hasCanadianAdvancedNR(nrEvidence))
    }

    init(marketCode: String?, mcc: String?, nrEvidence: [String] = []) {
        let digits = mcc.map { String($0.filter(\.isNumber).prefix(3)) }
        self.init(marketCode: marketCode, mcc: digits.flatMap { $0.count == 3 ? Int($0) : nil }, nrEvidence: nrEvidence)
    }

    /// Libellé affiché d'une génération (« 4G », « 4G+ », « 5G ») ; toute autre valeur telle quelle.
    func label(_ generation: String) -> String {
        let value = generation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard namesFourGLTE else { return value }
        switch value.uppercased() {
        case "4G", "LTE", "4G LTE": return "LTE"
        case "4G+", "LTE+", "LTE-A", "4G CA": return "LTE+"
        case "5G", "5G+": return hasAdvancedNR ? "5G+" : "5G"
        default: return value
        }
    }

    /// Les libellés de plusieurs générations, sans doublon, dans leur ordre.
    func labels(_ generations: [String]) -> [String] {
        var seen = Set<String>()
        return generations.map(label).filter { seen.insert($0).inserted }
    }

    // MARK: Pays du réseau

    private static let lteCountries: Set<String> = ["CA", "US", "KR"]

    /// Le MCC décide (302 Canada, 310 à 316 États-Unis, 450 Corée), sinon le marché.
    private static func networkCountry(marketCode: String?, mcc: Int?) -> String? {
        if let mcc, (200...799).contains(mcc) {
            switch mcc {
            case 302: return "CA"
            case 310...316: return "US"
            case 450: return "KR"
            default: return "other"
            }
        }
        let code = marketCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        return code.isEmpty || code == "UNKNOWN" ? nil : code
    }

    /// Une 5G sur n77/n78, ou sur les familles ISED « 3500 » et « 3800 » qu'elles couvrent : seules
    /// les bandes 5G comptent, une LTE 3500 (accès fixe) n'en est pas.
    static func hasCanadianAdvancedNR(_ evidence: [String]) -> Bool {
        evidence.contains { token in
            let upper = token.uppercased()
            let isNR = upper.contains("5G") || upper.contains("NR") || upper.hasPrefix("N")
            guard isNR else { return false }
            return upper.range(of: #"(?<![A-Z0-9])(N\s*|NR\s*(BAND\s*)?|BAND\s*N?\s*)(77|78)(?![0-9])"#,
                               options: .regularExpression) != nil
                || upper.range(of: #"(?<![0-9])3[58]00([.,]0+)?(?![0-9])"#, options: .regularExpression) != nil
        }
    }
}

private struct NetworkVocabularyKey: EnvironmentKey {
    static let defaultValue = NetworkVocabulary.standard
}

extension EnvironmentValues {
    /// Les mots du pays du réseau affiché, posés par l'écran qui le connaît (fiche de site,
    /// statistiques d'un marché) ; « 4G » par défaut.
    var networkVocabulary: NetworkVocabulary {
        get { self[NetworkVocabularyKey.self] }
        set { self[NetworkVocabularyKey.self] = newValue }
    }
}
