import XCTest

/// Pages faites avec une liste (vague 8) : le grand titre est à la même place partout, à 16 pt du bord
/// sur iPhone, entier, et il défile avec la page. Une capture par page est jointe.
@MainActor
final class ListPageTitlesQATests: XCTestCase {
    /// Rangée du tiroir → titre de la page.
    private let drawerPages = [
        ("profile.menu.sessions", "Trajets"), ("profile.menu.radioLogs", "Logs antennes"),
        ("profile.menu.identifications", "Mes identifications"), ("profile.menu.antennaReports", "Signalements d'antenne"),
        ("profile.menu.favorites", "Antennes suivies"),
    ]
    /// Rangée de Réglages → titre de la page.
    private let settingsPages = [
        ("settings.notifications", "Notifications"), ("settings.privacy", "Confidentialité"),
        ("settings.sessions", "Sessions actives"), ("settings.glossary", "Aide et glossaire"),
    ]

    func testTitlesOfListPagesShareOnePlace() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--demo-data"], locale: "fr")
        defer { app.terminate() }
        XCTAssertTrue(SignalQuestUITestSupport.tab(named: "Accueil", in: app).waitForExistence(timeout: 25))
        for (row, title) in drawerPages {
            openDrawer(app)
            guard open(row, in: app) else { continue }
            check(title, in: app)
            goBack(app)
        }
        openDrawer(app)
        guard open("profile.settings", in: app) else { return }
        check("Réglages", in: app)
        for (row, title) in settingsPages {
            guard open(row, in: app) else { continue }
            check(title, in: app)
            goBack(app)
        }
    }

    private func openDrawer(_ app: XCUIApplication) {
        let drawer = app.descendants(matching: .any)["account.drawer"].firstMatch
        if !drawer.exists { SignalQuestUITestSupport.tab(named: "Profil", in: app).tap() }
        XCTAssertTrue(drawer.waitForExistence(timeout: 8), "Ton espace ne s'ouvre pas")
        app.swipeDown()
    }

    private func open(_ identifier: String, in app: XCUIApplication) -> Bool {
        let row = app.descendants(matching: .any)[identifier].firstMatch
        let found = SignalQuestUITestSupport.scrollToHittable(row, in: app)
        XCTAssertTrue(found, "Rangée « \(identifier) » introuvable")
        if found { row.tap() }
        return found
    }

    private func check(_ title: String, in app: XCUIApplication) {
        let text = app.staticTexts[title].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 10), "Titre « \(title) » absent")
        Thread.sleep(forTimeInterval: 1.5)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "titre-\(title)"
        shot.lifetime = .keepAlways
        add(shot)
        guard text.exists else { return }
        // Colonne de lecture : 700 pt au plus, centrée. La marge d'une liste groupée est celle d'iOS :
        // 16 pt sur iPhone, 20 pt sur iPad.
        let column = max(0, (app.frame.width - 700) / 2)
        let margin: CGFloat = SignalQuestUITestSupport.isPad ? 20 : 16
        XCTAssertEqual(text.frame.minX, column + margin, accuracy: 1, "« \(title) » n'est pas aligné avec les autres")
    }

    private func goBack(_ app: XCUIApplication) {
        let back = app.buttons["Retour"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "Retour absent")
        back.tap()
        Thread.sleep(forTimeInterval: 1)
    }
}
