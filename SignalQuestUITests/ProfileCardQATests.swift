import XCTest

/// Tour de captures sur l'en-tête « carte de visite » du profil public.
///
/// Tourne en `--demo-data` : la composition à vérifier (identité, bio, Suivre +
/// Message, carte des mesures, une barre par réseau) ne dépend pas du compte. Le profil démo porte volontairement deux réseaux qui ne totalisent
/// PAS 100 %, pour que la piste résiduelle de la barre soit exercée.
@MainActor
final class ProfileCardQATests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    func testPublicProfileCard() throws {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--demo-data"])

        let community = SignalQuestUITestSupport.tab(named: "Communauté", in: app)
        XCTAssertTrue(community.waitForExistence(timeout: 25), "Onglet Communauté absent")
        community.tap()
        Thread.sleep(forTimeInterval: 2)

        // L'auteur du premier post démo ouvre son profil public.
        let first = app.descendants(matching: .any)["feed.item.demo-post-1"].firstMatch
        let author = first.staticTexts["Camille"].firstMatch
        XCTAssertTrue(author.waitForExistence(timeout: 15), "Auteur « Camille » absent du fil")
        author.tap()
        Thread.sleep(forTimeInterval: 3)
        snap(app, "profil-01-carte")

        // Identité : le pseudo et le pays sur la même ligne.
        XCTAssertTrue(app.staticTexts["@camille"].waitForExistence(timeout: 10), "Pseudo absent")
        // Abonnés / abonnements n'ont pas disparu : ils suivent l'identité,
        // en haut de l'écran — vérifiés avant de faire défiler.
        // Refonte « carte d'identité » (bdf7bc45) : « 128 abonnés · 87 abonnements » sur une ligne.
        let followers = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "128 abonnés")).firstMatch
        XCTAssertTrue(followers.exists, "« abonnés » manque — la refonte ne doit rien retirer")

        // Réseaux mesurés : le libellé de section et la légende chiffrée.
        // ⚠️ Le libellé ne doit JAMAIS dire « opérateur » : la répartition des
        // mesures n'établit pas un abonnement.
        XCTAssertTrue(
            // Le libellé reste entier, indépendamment de la casse du style de titre.
            SignalQuestUITestSupport.scrollToHittable(
                app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Réseaux mesurés")).firstMatch,
                in: app
            ),
            "Section « Réseaux mesurés » absente"
        )
        XCTAssertFalse(
            app.staticTexts["Opérateur"].exists,
            "Un libellé « Opérateur » s'est glissé dans l'en-tête"
        )
        // Chaque ligne de réseau est un élément d'accessibilité FUSIONNÉ :
        // son `accessibilityLabel` remplace le texte affiché, donc on interroge
        // ce libellé et non « Orange 52 % ».
        //
        // « SFR » et non « Sfr » : les noms d'opérateurs sont des sigles, ils
        // passent par le registre de marque.
        // Un MVNO porte SON nom, pas celui de son hôte — c'est ce que la personne
        // lit sur son téléphone. L'hôte n'est pas perdu : il passe dans le
        // libellé d'accessibilité, pour ne pas réserver l'information à qui sait
        // décoder une couleur.
        //
        // « Free 4 % » est là exprès : l'ancien plancher à 5 % masquait des
        // réseaux réellement mesurés sans le dire.
        // Depuis les noms complets d'opérateurs, VoiceOver lit « Free Mobile » ; la colonne
        // étroite des barres affiche, elle, le nom court (« Free »), le nom complet y était
        // tronqué en « Free Mo… » (audit du 26/11).
        for legend in [
            "Orange : 52 % des mesures",
            "SFR : 30 % des mesures",
            "Lebara, sur le réseau SFR : 8 % des mesures",
            "Free Mobile : 4 % des mesures"
        ] {
            XCTAssertTrue(
                app.otherElements[legend].exists || app.staticTexts[legend].exists,
                "Réseau « \(legend) » absent"
            )
        }

        // Les mesures de contribution, sur la carte.
        for label in ["Points", "Tests", "Validations"] {
            XCTAssertTrue(app.staticTexts[label].exists, "Mesure « \(label) » absente")
        }

        // Les deux actions côte à côte. Les deux boutons portent un
        // `accessibilityLabel` qui NOMME la personne (« Suivre Camille »,
        // « Envoyer un message à Camille ») : c'est ce libellé qui est
        // interrogeable, pas le titre affiché.
        XCTAssertTrue(app.buttons["Suivre Camille"].exists, "Bouton Suivre absent")
        XCTAssertTrue(
            app.buttons["Envoyer un message à Camille"].exists,
            "Bouton Message absent"
        )

        snap(app, "profil-02-pastilles")
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
