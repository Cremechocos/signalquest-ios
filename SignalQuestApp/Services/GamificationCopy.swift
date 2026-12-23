import Foundation

/// Noms, consignes et titres de niveau des badges en anglais. Le serveur les sert en français :
/// l'app les traduit par identifiant (contrat du 22/12 avec Backend, tables recopiées de
/// `gamification-copy-en.ts` et `gamification-copy.ts`). Un identifiant inconnu, par exemple un
/// badge créé plus tard, garde le texte servi.
enum GamificationCopy {
    /// Nom anglais d'un badge, par identifiant.
    static let badgeNamesEN: [String: String] = [
        "newcomer": "Newcomer",
        "explorer_bronze": "Novice Explorer",
        "explorer_silver": "Explorer",
        "explorer_gold": "Seasoned Explorer",
        "explorer_platinum": "Master Explorer",
        "departments_10": "Regional Cartographer",
        "all_departments": "Tour de France",
        "coverage_bronze": "Coverage Scout",
        "coverage_silver": "Network Tracer",
        "coverage_gold": "Drive Tester",
        "coverage_sessions_10": "Field Surveyor",
        "multi_cell_hunter": "Multi-cell Hunter",
        "tech_diversity": "Full Spectrum",
        "speedtester_bronze": "Novice Speedtester",
        "speedtester_silver": "Speedtester",
        "speedtester_gold": "Speedtest Expert",
        "speedtester_platinum": "Speedtest Master",
        "speed_demon": "Speed Demon",
        "validator_bronze": "Novice Validator",
        "validator_silver": "Validator",
        "validator_gold": "Senior Validator",
        "validator_platinum": "Expert Validator",
        "direct_identifier": "Direct Identifier",
        "offline_mapper": "Offline Mapper",
        "photographer_bronze": "Novice Photographer",
        "photographer_silver": "Photographer",
        "photographer_gold": "Expert Photographer",
        "reporter_bronze": "Field Lookout",
        "reporter_gold": "Quality Control",
        "bug_hunter_bronze": "Bug Hunter",
        "bug_hunter_silver": "Bug Exterminator",
        "bug_hunter_gold": "Master Debugger",
        "expert_5g_bronze": "5G Novice",
        "expert_5g_silver": "5G Expert",
        "expert_5g_gold": "5G Master",
        "expert_5g_platinum": "5G Legend",
        "streak_bronze": "Regular",
        "streak_silver": "Steady",
        "streak_gold": "Devoted",
        "early_adopter": "Pioneer",
        "grand_nord": "Far North"
    ]

    /// Ce qu'il faut faire pour chaque badge. « Mbps » est remplacé à la lecture par l'unité commune de l'app.
    static let badgeDescriptionsEN: [String: String] = [
        "newcomer": "Make a first useful contribution",
        "explorer_bronze": "Visit 5 different sites",
        "explorer_silver": "Visit 25 different sites",
        "explorer_gold": "Visit 100 different sites",
        "explorer_platinum": "Visit 500 different sites",
        "departments_10": "Contribute in 10 French departments",
        "all_departments": "Contribute in 20 French departments",
        "coverage_bronze": "Send 100 coverage measurements",
        "coverage_silver": "Send 1,000 coverage measurements",
        "coverage_gold": "Send 5,000 coverage measurements",
        "coverage_sessions_10": "Complete 10 coverage sessions",
        "multi_cell_hunter": "Capture 100 multi-cell measurements",
        "tech_diversity": "Contribute on 4 radio technologies",
        "speedtester_bronze": "Run 10 speedtests",
        "speedtester_silver": "Run 50 speedtests",
        "speedtester_gold": "Run 200 speedtests",
        "speedtester_platinum": "Run 1,000 speedtests",
        "speed_demon": "Reach 500+ Mbps download",
        "validator_bronze": "Validate 5 antennas",
        "validator_silver": "Validate 50 antennas",
        "validator_gold": "Validate 200 antennas",
        "validator_platinum": "Validate 1,000 antennas",
        "direct_identifier": "Make 25 reliable direct identifications",
        "offline_mapper": "Sync 25 offline validations",
        "photographer_bronze": "Post 5 approved photos",
        "photographer_silver": "Post 25 approved photos",
        "photographer_gold": "Post 100 approved photos",
        "reporter_bronze": "Report 5 useful corrections",
        "reporter_gold": "Report 50 useful corrections",
        "bug_hunter_bronze": "Have 1 bug report confirmed",
        "bug_hunter_silver": "Have 5 bug reports confirmed",
        "bug_hunter_gold": "Have 15 bug reports confirmed",
        "expert_5g_bronze": "Reach 100 XP",
        "expert_5g_silver": "Reach 500 XP",
        "expert_5g_gold": "Reach 2,000 XP",
        "expert_5g_platinum": "Reach 10,000 XP",
        "streak_bronze": "Sign in 7 days in a row",
        "streak_silver": "Sign in 30 days in a row",
        "streak_gold": "Sign in 100 days in a row",
        "early_adopter": "One of the first Signal Quest users",
        "grand_nord": "Find every Canadian easter egg"
    ]

    /// Titres de niveau anglais, par titre français : ceux de l'ancien palier, puis ceux du niveau
    /// affiché (profil, missions). Les clés sont comparées sans accent ni casse : le serveur a servi
    /// « Eclaireur RF » avant « Éclaireur RF ».
    private static let levelTitlesEN: [String: String] = {
        let pairs: [(String, String)] = [
            ("Légende Vivante", "Living Legend"),
            ("Maître Suprême", "Supreme Master"),
            ("Grand Maître", "Grand Master"),
            ("Expert Confirmé", "Confirmed Expert"),
            ("Expert", "Expert"),
            ("Professionnel", "Professional"),
            ("Expérimenté", "Experienced"),
            ("Intermédiaire", "Intermediate"),
            ("Débutant Motivé", "Motivated Beginner"),
            ("Novice", "Novice"),
            ("Observateur", "Observer"),
            ("Éclaireur RF", "RF Scout"),
            ("Cartographe", "Cartographer"),
            ("Analyste Spectre", "Spectrum Analyst"),
            ("Architecte Réseau", "Network Architect"),
            ("Légende Terrain", "Field Legend")
        ]
        return Dictionary(uniqueKeysWithValues: pairs.map { (folded($0.0), $0.1) })
    }()

    private static func folded(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isEnglish(_ language: String) -> Bool { !language.hasPrefix("fr") }

    /// Nom du badge dans la langue de l'app ; le texte servi quand l'identifiant est inconnu.
    static func badgeName(id: String?, served: String?, language: String = AccountLocaleSync.appLocale) -> String? {
        guard isEnglish(language), let id, let english = badgeNamesEN[id] else { return served }
        return english
    }

    /// Consigne du badge dans la langue de l'app ; le texte servi quand l'identifiant est inconnu.
    static func badgeDescription(id: String?, served: String?, language: String = AccountLocaleSync.appLocale) -> String? {
        guard isEnglish(language), let id, let english = badgeDescriptionsEN[id] else { return served }
        return english.replacingOccurrences(of: "Mbps", with: SQUnits.throughputUnit(mbps: 500))
    }

    /// Titre de niveau dans la langue de l'app ; le texte servi quand il est inconnu.
    static func levelTitle(_ served: String, language: String = AccountLocaleSync.appLocale) -> String {
        guard isEnglish(language) else { return served }
        return levelTitlesEN[folded(served)] ?? served
    }
}
