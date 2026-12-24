import XCTest
import UIKit

/// En-tête Halo des feuilles (lot UI 1c) : plus de barre système ni de capsule de
/// verre, le titre à gauche et une croix ronde à droite qui ferme. Témoins :
/// « Partager l’image » du Bilan mensuel, ouverte d'emblée par le banc
/// `--qa-monthly-recap-share`, et « Signaler », par `--qa-e2ee-report`, sans réseau.
@MainActor
final class SheetHeaderQATests: XCTestCase {
    func testRecapShareSheetHasTheHaloHeaderInFrench() {
        run(locale: "fr", title: "Partager l’image", close: "Fermer")
    }

    func testRecapShareSheetHasTheHaloHeaderInEnglish() {
        run(locale: "en", title: "Share image", close: "Close")
    }

    /// Seconde moitié du lot : « Signaler », dont la croix était à gauche, dans le
    /// contenu, et partait au défilement. Banc `--qa-e2ee-report`, sans réseau.
    func testReportSheetClosesFromTheRightAndKeepsItsCloseWhenScrolled() {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--qa-e2ee-report"], locale: "fr")
        defer { app.terminate() }

        let send = app.buttons["report.send"]
        if !send.waitForExistence(timeout: 10) { app.buttons["report.qa.open"].tap() }
        XCTAssertTrue(send.waitForExistence(timeout: 10), "La feuille « Signaler » ne s'est pas ouverte")
        XCTAssertTrue(app.staticTexts["Signaler"].firstMatch.exists, "Le titre n'est pas dans l'en-tête")

        let cancel = app.buttons["report.cancel"].firstMatch
        XCTAssertTrue(cancel.isHittable, "La croix est hors d'atteinte")
        XCTAssertEqual(cancel.label, "Annuler")
        XCTAssertGreaterThan(cancel.frame.midX, app.frame.midX, "La croix n'est pas à droite")

        // En-tête fixe : la croix reste là quand le contenu défile.
        app.swipeUp()
        XCTAssertTrue(cancel.isHittable, "La croix part avec le défilement")

        cancel.tap()
        XCTAssertTrue(send.waitForNonExistence(timeout: 5), "La croix ne ferme pas la feuille")
    }

    /// Lot 1d : une page de réglages garde son retour dans la barre Halo fixe ; avec
    /// l'ancien en-tête maison, le retour défilait avec le contenu et disparaissait.
    /// Puis la barre posée sur une `List` laissait les rangées passer sous le retour.
    func testSettingsBackStaysReachableWhenScrolled() {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: "fr")
        defer { app.terminate() }

        let profile = SignalQuestUITestSupport.tab(named: "Profil", in: app)
        XCTAssertTrue(profile.waitForExistence(timeout: 20))
        profile.tap()
        let settings = app.buttons["profile.settings"].firstMatch
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(settings, in: app), "Entrée « Réglages » introuvable")
        settings.tap()

        let back = app.buttons["settings.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10), "Page Réglages absente")
        XCTAssertTrue(back.isHittable)
        // Glissé au milieu de l'écran : un `swipeUp()` de l'app peut partir du dock, qui suit le doigt.
        for _ in 0..<2 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)))
        }
        // Le retour reste à sa place, et aucune rangée de la liste passée sous la barre ne le
        // recouvre pour l'accessibilité : XCTest le dit atteignable, VoiceOver le trouve.
        XCTAssertTrue(back.exists, "Le retour part avec le défilement")
        XCTAssertEqual(back.frame.minY, 66, accuracy: 30, "Le retour a bougé avec le contenu")
        // La liste commence sous la barre : un toucher sur le retour ne peut plus atteindre une
        // rangée (le cadre d'une cellule à cheval dépasse, mais la liste ne s'étend plus dessous).
        let list = app.collectionViews.firstMatch
        XCTAssertGreaterThanOrEqual(list.frame.minY, back.frame.maxY, "La liste passe sous la barre")
        XCTAssertTrue(back.isHittable, "Le retour est recouvert par le contenu")
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 5), "Le retour ne quitte pas la page Réglages")
    }

    /// Sélecteurs des Réglages (lot UI 3c, choix d'Alexandre du 16/12) : la rangée
    /// « valeur › » ouvre une feuille Halo à coches, plus un menu système en verre ;
    /// choisir referme la feuille et met la valeur à jour. « Fond de carte » : réglage
    /// local, rien n'est écrit sur le serveur ; la valeur de départ est remise à la fin.
    func testSettingsChoiceOpensACheckmarkSheet() {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: "fr")
        defer { app.terminate() }

        let profile = SignalQuestUITestSupport.tab(named: "Profil", in: app)
        XCTAssertTrue(profile.waitForExistence(timeout: 20))
        profile.tap()
        let settings = app.buttons["profile.settings"].firstMatch
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(settings, in: app), "Entrée « Réglages » introuvable")
        settings.tap()
        XCTAssertTrue(app.buttons["settings.back"].firstMatch.waitForExistence(timeout: 10), "Page Réglages absente")

        let basemap = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Fond de carte")).firstMatch
        for _ in 0..<4 where !basemap.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32)))
        }
        XCTAssertTrue(basemap.isHittable, "Rangée « Fond de carte » introuvable")
        let start = basemap.label
        basemap.tap()

        let close = app.buttons["choice.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "La rangée n'ouvre pas la feuille de choix")
        XCTAssertTrue(app.staticTexts["Fond de carte"].firstMatch.exists, "Titre de la feuille absent")
        // Lot UI 4c : la feuille prend la hauteur de ses quatre options (iOS 18 et plus), au
        // lieu d'une demi-page dont le bas restait vide. Sur iPad la feuille est centrée : la mesure
        // ne vaut que pour l'iPhone.
        if #available(iOS 18.0, *), !SignalQuestUITestSupport.isPad {
            XCTAssertGreaterThan(close.frame.minY, app.frame.height * 0.55, "La feuille de choix reste à une demi-page")
        }
        XCTAssertTrue(app.buttons["OpenStreetMap"].firstMatch.waitForExistence(timeout: 5), "Options absentes")
        let originalLabel = start.contains("OpenStreetMap") ? "OpenStreetMap" : "Plan Apple"
        let other = start.contains("OpenStreetMap") ? "Plan Apple" : "OpenStreetMap"
        app.buttons[other].firstMatch.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "Choisir ne referme pas la feuille")
        XCTAssertTrue(basemap.label.contains(other), "La valeur affichée n'a pas suivi : \(basemap.label)")

        basemap.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        app.buttons[originalLabel].firstMatch.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(basemap.label.contains(originalLabel), "Valeur de départ non remise : \(basemap.label)")
    }

    /// Feuilles d'actions et de confirmation Halo (lot UI 4a, choix d'Alexandre du 16/12) :
    /// le « ⋯ » du centre de notifications ouvre une feuille titrée, avec sa croix, au lieu
    /// d'un menu système en verre ; « Tout supprimer » ouvre ensuite la confirmation une fois
    /// la première feuille fermée, et son « Annuler », toujours visible, ne supprime rien.
    /// Démo locale : rien n'est écrit sur le serveur.
    func testNotificationsMenuOpensHaloActionAndConfirmationSheets() {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--demo-data"], locale: "fr")
        defer { app.terminate() }

        // La cloche de l'Accueil, ou celle de l'en-tête commun une fois l'Accueil passé dessus.
        let bell = app.buttons.matching(NSPredicate(format: "identifier IN %@",
                                                    ["home.notifications", "header.notifications"])).firstMatch
        XCTAssertTrue(bell.waitForExistence(timeout: 20), "Cloche introuvable")
        bell.tap()
        XCTAssertTrue(app.buttons["notifications.back"].firstMatch.waitForExistence(timeout: 10), "Centre de notifications absent")
        let firstItem = app.staticTexts["Nouveau message"].firstMatch
        XCTAssertTrue(firstItem.waitForExistence(timeout: 10), "Notification de démo absente")

        app.buttons["Options"].firstMatch.tap()
        let close = app.buttons["actionSheet.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "Le « ⋯ » n'ouvre pas la feuille d'actions")
        XCTAssertTrue(app.buttons["Tout marquer comme lu"].firstMatch.exists, "Action « Tout marquer comme lu » absente")
        app.buttons["Tout supprimer"].firstMatch.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "La feuille d'actions ne se ferme pas")

        let cancel = app.buttons["confirmation.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "La confirmation ne s'ouvre pas après la feuille d'actions")
        XCTAssertTrue(app.staticTexts["Supprimer toutes les notifications ?"].firstMatch.exists, "Titre de la confirmation absent")
        XCTAssertTrue(cancel.isHittable, "« Annuler » n'est pas visible")
        XCTAssertEqual(cancel.label, "Annuler")
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5), "« Annuler » ne ferme pas la confirmation")
        XCTAssertTrue(firstItem.exists, "« Annuler » a supprimé les notifications")
    }

    /// Menus d'actions Halo (lot UI 4b) : le « ⋯ » de la liste des messages ouvre sa feuille
    /// d'actions ; « Mode focus » la ferme puis ouvre la feuille du mode focus. Un `Menu`
    /// n'était pas une présentation : sans l'action différée, la seconde feuille serait
    /// refusée par SwiftUI. Rien n'est écrit : la feuille du mode focus se ferme sans choix.
    /// Page Messages allégée (16/12) : « Mode focus » est dans la feuille « Toutes ⌄ » ; la feuille
    /// du focus s'ouvre une fois la première refermée.
    func testMessagesListMenuOpensTheFocusSheetAfterItCloses() {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--demo-data"], locale: "fr")
        defer { app.terminate() }

        SignalQuestUITestSupport.openMessages(in: app)
        let unlockCancel = app.buttons["Annuler"].firstMatch
        if unlockCancel.waitForExistence(timeout: 3) { unlockCancel.tap() }
        let menu = app.buttons["messages.mode"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 15), "« Toutes ⌄ » de la liste introuvable")
        menu.tap()

        let close = app.buttons["messages.choices.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "« Toutes ⌄ » n'ouvre pas la feuille de la liste")
        XCTAssertTrue(app.buttons["messages.filter.unread"].firstMatch.exists, "Filtre « Non lues » absent")
        XCTAssertTrue(app.buttons["messages.folders.manage"].firstMatch.exists, "« Gérer les dossiers » absent")
        let focus = app.buttons["messages.focus.open"].firstMatch
        XCTAssertTrue(focus.exists, "Entrée du mode focus absente")
        focus.tap()

        let focusClose = app.buttons["focus.close"]
        XCTAssertTrue(focusClose.waitForExistence(timeout: 5), "La feuille du mode focus ne s'ouvre pas après la feuille de la liste")
        XCTAssertFalse(close.exists, "La feuille de la liste est restée ouverte")
        focusClose.tap()
        XCTAssertTrue(focusClose.waitForNonExistence(timeout: 5), "La feuille du mode focus ne se ferme pas")
    }

    /// Page Messages allégée (choix d'Alexandre du 16/12) : ni puces, ni tuiles, ni champ de recherche
    /// à l'ouverture ; la loupe ouvre le champ, « Annuler » le referme ; « Toutes ⌄ » ouvre la feuille,
    /// et choisir « Non lues » la referme et change le libellé.
    func testMessagesPageIsLightAndFiltersFromTheSheet() {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--demo-data"], locale: "fr")
        defer { app.terminate() }

        SignalQuestUITestSupport.openMessages(in: app)
        // L'invite de déverrouillage, jamais l'« Annuler » de la recherche.
        let unlockCancel = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@",
                                                            "Annuler", "messages.search.cancel")).firstMatch
        if unlockCancel.waitForExistence(timeout: 3) { unlockCancel.tap() }
        let mode = app.buttons["messages.mode"].firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 15), "« Toutes ⌄ » introuvable")
        XCTAssertFalse(app.buttons["messages.filter.all"].exists, "Les puces de filtre sont encore sur la page")
        XCTAssertFalse(app.buttons["messages.friends"].exists, "La tuile Amis est encore sur la page")
        XCTAssertFalse(app.descendants(matching: .any)["messages.search"].exists, "Le champ de recherche est ouvert d'office")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "messages-light-page"
        shot.lifetime = .keepAlways
        add(shot)

        app.buttons["messages.search.open"].firstMatch.tap()
        let field = app.descendants(matching: .any)["messages.search"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "La loupe n'ouvre pas le champ")
        app.buttons["messages.search.cancel"].firstMatch.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "« Annuler » ne referme pas le champ")

        mode.tap()
        let unread = app.buttons["messages.filter.unread"].firstMatch
        XCTAssertTrue(unread.waitForExistence(timeout: 5), "Filtre « Non lues » absent de la feuille")
        XCTAssertTrue(app.buttons["messages.calls"].firstMatch.exists, "« Appels » absent de la feuille")
        unread.tap()
        XCTAssertTrue(app.buttons["messages.choices.close"].waitForNonExistence(timeout: 5), "La feuille ne se ferme pas")
        XCTAssertEqual(app.buttons["messages.mode"].firstMatch.value as? String, "Non lues")
    }

    /// Recherche unique (lot 3, 16/12) : la loupe de l'Accueil ouvre « Rechercher » ; un nom de
    /// conversation la trouve, et la toucher ouvre Messages en refermant la recherche. La loupe du
    /// tiroir ouvre la même feuille.
    func testHomeSearchFindsAConversationAndOpensMessages() {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--demo-data"], locale: "fr")
        defer { app.terminate() }

        let search = app.buttons["home.search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 20), "Loupe de l'Accueil absente")
        search.tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "La loupe n'ouvre pas la recherche")
        XCTAssertTrue(app.staticTexts["Rechercher"].firstMatch.exists, "Titre « Rechercher » absent")
        field.tap()
        field.typeText("Hugo")
        let conversation = app.buttons["search.conversation"].firstMatch
        XCTAssertTrue(conversation.waitForExistence(timeout: 10), "La conversation « Hugo Lemaire » n'est pas trouvée")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "unified-search-conversation"
        shot.lifetime = .keepAlways
        add(shot)
        conversation.tap()
        XCTAssertTrue(conversation.waitForNonExistence(timeout: 10), "La recherche reste ouverte")
        // La conversation s'ouvre dans Messages : son en-tête porte le nom, la barre est masquée.
        XCTAssertTrue(app.staticTexts["Hugo Lemaire"].firstMatch.waitForExistence(timeout: 10),
                      "La conversation « Hugo Lemaire » ne s'ouvre pas")
        XCTAssertFalse(app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH %@", "Membre")).firstMatch.exists,
                       "La recherche reste ouverte")
    }

    /// L'écran poussé dans le tiroir peut déjà exister pendant son expansion.
    /// Retour d'Alexandre du 17/12 : le titre d'un onglet était trop haut au-dessus de son mode
    /// (« Tester » / « Débit »), et l'avatar tombait entre les deux. Le mode se colle au titre et
    /// l'avatar se centre sur la ligne du titre ; le mode garde 44 pt au doigt.
    func testTabTitleSitsRightAboveItsModeWithTheAvatarOnItsLine() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--qa-demo-friends"], locale: "fr")
        defer { app.terminate() }
        let dock = app.descendants(matching: .any)["main.navigation"].firstMatch
        XCTAssertTrue(dock.waitForExistence(timeout: 20), "Barre absente")
        for (tab, titleID, modeID) in [("Tester", "speedtest.title", "speedtest.mode"),
                                       ("Communauté", "feed.header", "feed.mode"),
                                       ("Messages", "messages.title", "messages.mode")] {
            dock.buttons[tab].firstMatch.tap()
            let title = app.descendants(matching: .any)[titleID].firstMatch
            let mode = app.buttons[modeID].firstMatch
            let avatar = app.buttons["header.account"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 10), "Titre absent : \(tab)")
            XCTAssertTrue(mode.waitForExistence(timeout: 10), "Mode absent : \(tab)")
            Thread.sleep(forTimeInterval: 0.6)
            let gap = mode.frame.midY - title.frame.maxY
            XCTAssertLessThanOrEqual(gap, 16, "\(tab) : le mode flotte sous le titre (\(title.frame) / \(mode.frame))")
            XCTAssertGreaterThan(gap, 0, "\(tab) : le mode remonte sur le titre")
            XCTAssertGreaterThanOrEqual(mode.frame.height, 43.99, "\(tab) : le mode doit garder 44 pt au doigt")
            XCTAssertEqual(avatar.frame.midY, title.frame.midY, accuracy: 2,
                           "\(tab) : l'avatar n'est pas sur la ligne du titre (\(avatar.frame) / \(title.frame))")
        }
    }

    /// L'avatar et le titre au même endroit sur les quatre onglets, et le titre à la même taille
    /// (retour d'Alexandre du 17/12 : Messages décalé de 4 pt, Communauté 8 pt plus haut, titres de
    /// 30, 26 ou 22 pt selon la place).
    func testTabHeadersSitAtTheSamePlaceOnEveryTab() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--qa-demo-friends"], locale: "fr")
        defer { app.terminate() }
        let dock = app.descendants(matching: .any)["main.navigation"].firstMatch
        XCTAssertTrue(dock.waitForExistence(timeout: 20), "Barre absente")
        var reference: (avatar: CGRect, title: CGRect)?
        for (tab, titleID) in [("Accueil", "home.greeting"), ("Tester", "speedtest.title"),
                               ("Communauté", "feed.header"), ("Messages", "messages.title")] {
            dock.buttons[tab].firstMatch.tap()
            let title = app.descendants(matching: .any)[titleID].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 10), "Titre absent : \(tab)")
            Thread.sleep(forTimeInterval: 0.6)
            // Les onglets déjà visités restent en vie derrière celui qui s'affiche : l'avatar visible.
            guard let avatar = app.buttons.matching(identifier: "header.account").allElementsBoundByIndex
                .first(where: { $0.isHittable })?.frame else {
                XCTFail("Avatar absent : \(tab)")
                continue
            }
            guard let reference else {
                reference = (avatar, title.frame)
                continue
            }
            // iPad : l'en-tête suit la colonne de sa page (cartes larges de l'Accueil, liste de Messages).
            // L'écart entre l'avatar et le titre, lui, reste le même.
            let shift = SignalQuestUITestSupport.isPad ? avatar.minX - reference.avatar.minX : 0
            XCTAssertEqual(avatar.minX, reference.avatar.minX + shift, accuracy: 0.5, "\(tab) : avatar décalé (\(avatar))")
            XCTAssertEqual(avatar.minY, reference.avatar.minY, accuracy: 0.5, "\(tab) : avatar décalé (\(avatar))")
            XCTAssertEqual(title.frame.minX, reference.title.minX + shift, accuracy: 0.5, "\(tab) : titre décalé (\(title.frame))")
            XCTAssertEqual(title.frame.minY, reference.title.minY, accuracy: 0.5, "\(tab) : titre décalé (\(title.frame))")
            XCTAssertEqual(title.frame.height, reference.title.height, accuracy: 0.5,
                           "\(tab) : titre d'une autre taille (\(title.frame) / \(reference.title))")
        }
    }

    private func waitForSettingsPage(_ app: XCUIApplication) {
        let back = app.buttons["settings.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        let page = app.descendants(matching: .any)["account.drawer"].firstMatch
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if page.exists, abs(page.frame.width - app.frame.width) < 1,
               back.frame.minX >= 0, back.frame.minX < 50 { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTFail("Le tiroir n’a pas fini d’afficher les réglages")
    }

    /// La barre et le début du formulaire doivent appartenir au même dégradé.
    /// Mesure avant tout défilement, sur la marge vide au-dessus du grand titre.
    func testGlassSettingsBackgroundContinuesAcrossBackBar() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Liquid Glass exige iOS 26") }
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: [
            "--mock-auth", "--demo-data", "-sq_liquidGlass_enabled", "YES",
            "-sq_fieldMode_enabled", "NO", "-app_pure_black", "NO"
        ], locale: "fr")
        defer { app.terminate() }
        let drawer = SignalQuestUITestSupport.tab(named: "Profil", in: app)
        XCTAssertTrue(drawer.waitForExistence(timeout: 20))
        drawer.tap()
        let settings = app.buttons["profile.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        waitForSettingsPage(app)
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        let back = app.buttons["settings.back"].firstMatch
        let edge = list.frame.minY - app.frame.minY
        XCTAssertGreaterThanOrEqual(list.frame.minY, back.frame.maxY)
        let screenshot = try XCTUnwrap(app.screenshot().image.cgImage)
        let scale = CGFloat(screenshot.height) / app.frame.height
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        func pixel(_ y: CGFloat) throws -> [Int] {
            var bytes = [UInt8](repeating: 0, count: 4)
            let context = try XCTUnwrap(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let width = CGFloat(screenshot.width)
            let height = CGFloat(screenshot.height)
            context.draw(screenshot, in: CGRect(x: -(width / 3).rounded(), y: (y * scale).rounded() - height + 1,
                                                width: width, height: height))
            return bytes.prefix(3).map { Int($0) }
        }
        let above = try pixel(edge - 3)
        let below = try pixel(edge + 3)
        for (a, b) in zip(above, below) {
            XCTAssertLessThanOrEqual(abs(a - b), 3, "Démarcation à l’ouverture des Réglages \(above) / \(below)")
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)))
        XCTAssertTrue(back.isHittable)
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 5))
    }

    /// Réglage Liquid Glass dans Réglages › Apparence sur iOS 26 et plus. Il
    /// s'active d'un toucher et la barre reste là.
    func testLiquidGlassToggleLivesInSettings() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Pas de valeur au lancement : elle primerait sur le sélecteur, qui ne pourrait plus changer.
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--demo-data"], locale: "fr")
        defer { app.terminate() }
        let drawer = SignalQuestUITestSupport.tab(named: "Profil", in: app)
        XCTAssertTrue(drawer.waitForExistence(timeout: 20))
        drawer.tap()
        let settings = app.buttons["profile.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "Réglages absent du pied du tiroir")
        settings.tap()
        waitForSettingsPage(app)
        let toggle = app.buttons["settings.liquidGlass"].firstMatch
        guard #available(iOS 26.0, *) else {
            XCTAssertFalse(toggle.waitForExistence(timeout: 5), "avant iOS 26, pas de réglage Liquid Glass")
            return
        }
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(toggle, in: app), "Réglage Liquid Glass absent")
        let halo = app.buttons["settings.halo"].firstMatch
        halo.tap()
        XCTAssertTrue(halo.isSelected)
        toggle.tap()
        XCTAssertTrue(toggle.isSelected)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "settings-liquid-glass-on"
        shot.lifetime = .keepAlways
        add(shot)
        halo.tap()
        XCTAssertTrue(halo.isSelected)
        XCTAssertFalse(toggle.isSelected)
        Thread.sleep(forTimeInterval: 1)
    }

    /// Parcours en Liquid Glass (lot 4b, 16/12) : le réglage activé, l'Accueil, la Carte, Messages
    /// et une feuille restent utilisables (barre, loupe, filtre, feuille), puis le réglage est
    /// rendu désactivé pour les autres tests.
    func testLiquidGlassTourKeepsTheAppUsable() throws {
        continueAfterFailure = false
        guard #available(iOS 26.0, *) else { throw XCTSkip("Liquid Glass : iOS 26 et plus") }
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--demo-data"], locale: "fr")
        defer { app.terminate() }
        let toggle = app.buttons["settings.liquidGlass"].firstMatch
        func setGlass(_ on: Bool) {
            let drawer = SignalQuestUITestSupport.tab(named: "Profil", in: app)
            XCTAssertTrue(drawer.waitForExistence(timeout: 20))
            drawer.tap()
            let settings = app.buttons["profile.settings"].firstMatch
            XCTAssertTrue(settings.waitForExistence(timeout: 10))
            settings.tap()
            waitForSettingsPage(app)
            XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(toggle, in: app), "Réglage Liquid Glass absent")
            let choice = on ? toggle : app.buttons["settings.halo"].firstMatch
            choice.tap()
            XCTAssertTrue(choice.isSelected)
            app.buttons["settings.back"].firstMatch.tap()
            // Retour dans « ton espace » : on le referme.
            let closeDrawer = app.buttons["account.close"].firstMatch
            if closeDrawer.waitForExistence(timeout: 5) { closeDrawer.tap() }
        }
        setGlass(true)
        defer { setGlass(false); Thread.sleep(forTimeInterval: 1) }
        func snap(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        let dock = app.descendants(matching: .any)["main.navigation"].firstMatch
        XCTAssertTrue(dock.waitForExistence(timeout: 10), "Barre absente en verre")
        XCTAssertTrue(app.buttons["home.search"].firstMatch.isHittable, "Loupe de l'Accueil hors d'atteinte en verre")
        snap("glass-home")
        dock.buttons["Carte"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 3)
        snap("glass-map")
        SignalQuestUITestSupport.openMessages(in: app)
        let mode = app.buttons["messages.mode"].firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 10), "« Toutes ⌄ » absent en verre")
        XCTAssertTrue(app.buttons["messages.new"].firstMatch.isHittable, "Pilule « Nouveau message » hors d'atteinte en verre")
        mode.tap()
        let close = app.buttons["messages.choices.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5), "La feuille ne s'ouvre pas en verre")
        snap("glass-sheet")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        dock.buttons["Accueil"].firstMatch.tap()
    }

    /// Menus de choix Halo (lot UI 4c) : le mois du bilan mensuel s'ouvre en feuille d'actions,
    /// une coche sur le mois affiché, les mois sans activité grisés et précisés ; choisir un
    /// autre mois referme la feuille et l'affiche. Banc `--qa-monthly-recap-full`, sans réseau.
    func testRecapMonthMenuIsAHaloChecklist() {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--qa-monthly-recap-full"], locale: "fr")
        defer { app.terminate() }

        let menu = app.buttons["recap.month.menu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 20), "Menu du mois introuvable")
        let before = menu.label
        menu.tap()

        let close = app.buttons["actionSheet.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "Le mois ne s'ouvre pas en feuille d'actions")
        let month = NSPredicate(format: "label MATCHES %@", "^\\p{Lu}\\p{Ll}+ 20[0-9]{2}.*")
        let rows = app.buttons.matching(month)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5), "Aucun mois dans la feuille")
        XCTAssertTrue(rows.matching(NSPredicate(format: "selected == true")).firstMatch.exists, "Aucun mois coché")
        let empty = rows.matching(NSPredicate(format: "label CONTAINS %@", "Sans activité")).firstMatch
        XCTAssertTrue(empty.exists, "Mois sans activité non précisé")
        XCTAssertFalse(empty.isEnabled, "Un mois sans activité reste choisissable")

        let other = rows.matching(NSPredicate(format: "selected == false AND enabled == true")).firstMatch
        XCTAssertTrue(other.exists, "Aucun autre mois disponible")
        let chosen = String(other.label.prefix { $0 != "," })
        other.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "Choisir ne referme pas la feuille")
        let after = app.buttons["recap.month.menu"].firstMatch
        XCTAssertTrue(after.waitForExistence(timeout: 10))
        XCTAssertNotEqual(after.label, before, "Le mois affiché n'a pas changé")
        XCTAssertTrue(after.label.contains(chosen), "Le mois affiché n'est pas celui choisi : \(after.label)")
    }

    /// Fiche antenne (lot 1e) : en grand, suivre, partager et fermer restent épinglés en haut
    /// quand on fait défiler. Avant, l'en-tête partait avec le contenu et il ne restait que le
    /// glissé pour fermer la feuille.
    func testAntennaSheetCloseStaysPinnedWhenScrolled() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SQ_QA_PAN_TO"] = "48.857,2.352,14"
        // En invité : la démo (`--mock-auth`) ne reçoit aucune antenne sur la carte.
        SignalQuestUITestSupport.launch(app, arguments: ["--reset-auth", "--start-map", "--reset-map", "--qa-open-antenna"],
                                        locale: "fr")
        defer { app.terminate() }
        let later = app.buttons["login.continueGuest"]
        XCTAssertTrue(later.waitForExistence(timeout: 20), "Écran de connexion absent")
        later.tap()
        let map = SignalQuestUITestSupport.tab(named: "Carte", in: app)
        XCTAssertTrue(map.waitForExistence(timeout: 20), "Dock absent")
        map.tap()

        let scroll = app.scrollViews["antenna.detail.scroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 40), "La fiche d'antenne ne s'est pas ouverte")
        let close = app.buttons["antenna.detail.close"].firstMatch
        let firstTab = app.buttons["antenna.detail.tab.essential"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10) && firstTab.waitForExistence(timeout: 10))
        // Premier glissé : la feuille passe en grand. Puis le contenu défile.
        drag(app)
        Thread.sleep(forTimeInterval: 1)
        let tabTop = firstTab.frame.minY
        let closeTop = close.frame.minY
        drag(app)
        drag(app)
        Thread.sleep(forTimeInterval: 1)
        snap(app, "antenna-sheet-scrolled")
        // Le contenu a bien défilé (les onglets sont montés), la croix n'a pas bougé.
        XCTAssertLessThan(firstTab.exists ? firstTab.frame.minY : -.infinity, tabTop - 100, "Le contenu n'a pas défilé")
        XCTAssertTrue(close.exists, "La croix part avec le défilement")
        XCTAssertEqual(close.frame.minY, closeTop, accuracy: 4, "La croix a bougé avec le contenu")
        XCTAssertTrue(close.isHittable, "La croix est recouverte")
        close.tap()
        XCTAssertTrue(scroll.waitForNonExistence(timeout: 5), "La croix ne ferme pas la fiche")
    }

    private func drag(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func run(locale: String, title: String, close: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--qa-monthly-recap-share"], locale: locale)
        defer { app.terminate() }

        let send = app.buttons["recap.share.send"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 20), "La feuille « \(title) » ne s'est pas ouverte")
        XCTAssertTrue(app.staticTexts[title].firstMatch.exists, "Le titre n'est pas dans l'en-tête de la feuille")
        XCTAssertFalse(app.navigationBars[title].exists, "La feuille garde la barre système")

        let closeButton = app.buttons["recap.share.close"].firstMatch
        XCTAssertTrue(closeButton.isHittable, "La croix de l'en-tête est hors d'atteinte")
        XCTAssertEqual(closeButton.label, close)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "sheet-header-recap-share-\(locale)"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        closeButton.tap()
        XCTAssertTrue(send.waitForNonExistence(timeout: 5), "La croix ne ferme pas la feuille")
    }
}
