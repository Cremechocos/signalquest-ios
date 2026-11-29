import XCTest
@testable import SignalQuest

/// La détection du jeton est de la logique pure, et c'est là que tout se joue :
/// un jeton mal délimité insère la suggestion au mauvais endroit, découpe un mot
/// ou duplique le `@`. Aucun de ces défauts n'échoue à la compilation, et un
/// test visuel les rate une fois sur deux.
final class MentionAutocompleteTests: XCTestCase {

    private func token(_ text: String) -> MentionAutocomplete.Token? {
        MentionAutocomplete.activeToken(in: text, cursor: text.endIndex)
    }

    func testDetectsAMentionBeingTyped() {
        let t = token("Salut @nor")
        XCTAssertEqual(t?.kind, .mention)
        XCTAssertEqual(t?.query, "nor")
    }

    func testDetectsAHashtagBeingTyped() {
        XCTAssertEqual(token("Test en #5")?.kind, .hashtag)
        XCTAssertEqual(token("Test en #5")?.query, "5")
    }

    /// Le cas qui compte : une adresse e-mail ne doit PAS ouvrir la liste de
    /// mentions. C'est le faux positif le plus fréquent et le plus agaçant.
    func testAnEmailAddressDoesNotOpenMentions() {
        XCTAssertNil(token("écris à contact@signalquest"))
    }

    /// Un jeton terminé par une espace ou une ponctuation est FINI : garder la
    /// liste ouverte empêcherait de continuer à écrire.
    func testACompletedTokenClosesTheList() {
        XCTAssertNil(token("Salut @nora "))
        XCTAssertNil(token("Salut @nora,"))
        XCTAssertNil(token("Salut @nora;"))
        // Le point ne ferme plus une mention : un pseudo peut en contenir (« @jean.dupont »).
        XCTAssertNil(token("Salut #nora."))
    }

    func testPlainTextHasNoToken() {
        XCTAssertNil(token("Aucun jeton ici"))
        XCTAssertNil(token(""))
    }

    /// Le préfixe juste après une parenthèse ouvre bien un jeton — cas courant
    /// quand on cite quelqu'un entre parenthèses.
    func testAfterAnOpeningParenthesisIsValid() {
        XCTAssertEqual(token("(@no")?.query, "no")
    }

    /// L'insertion remplace le jeton ENTIER, préfixe compris — sinon on obtient
    /// « @@nora ».
    func testApplyReplacesTheWholeTokenAndAddsASpace() {
        let text = "Salut @nor"
        let t = try! XCTUnwrap(token(text))
        let result = MentionAutocomplete.apply("nora", to: text, token: t)
        XCTAssertEqual(result.text, "Salut @nora ")
        XCTAssertEqual(result.cursorOffset, result.text.count)
    }

    /// Insertion au MILIEU d'un texte : le reste ne doit pas être écrasé.
    func testApplyPreservesWhatFollows() {
        let text = "Salut @nor comment ça va"
        let cursor = text.index(text.startIndex, offsetBy: 10)
        let t = try! XCTUnwrap(MentionAutocomplete.activeToken(in: text, cursor: cursor))
        let result = MentionAutocomplete.apply("nora", to: text, token: t)
        XCTAssertEqual(result.text, "Salut @nora  comment ça va")
    }

    func testExtractsMentionedHandles() {
        let handles = MentionAutocomplete.mentionedHandles(in: "Merci @nora et @camille_2 !")
        XCTAssertEqual(handles, ["nora", "camille_2"])
    }

    /// Mentionner deux fois la même personne ne doit pas produire deux
    /// notifications.
    func testHandlesAreDeduplicatedCaseInsensitively() {
        let handles = MentionAutocomplete.mentionedHandles(in: "@Nora puis @nora encore")
        XCTAssertEqual(handles, ["Nora"])
    }

    /// Une adresse e-mail ne doit pas être extraite comme mention.
    func testEmailIsNotExtractedAsAMention() {
        XCTAssertTrue(MentionAutocomplete.mentionedHandles(in: "contact@signalquest.fr").isEmpty)
    }

    // MARK: Hashtags (26/11 : suggestions à la frappe de `#`, à la place des pastilles fixes)

    private func trend(_ tag: String, _ count: Int) -> TrendingHashtag {
        try! JSONDecoder().decode(TrendingHashtag.self, from: Data(#"{"tag":"\#(tag)","postCount":\#(count)}"#.utf8))
    }

    /// Un `#` seul montre les tendances, les plus utilisées en tête, puis les suivis et le
    /// repli, sans doublon de casse ni tag à espaces.
    func testBareHashOffersTrendsFirst() {
        let suggestions = MentionAutocomplete.hashtagSuggestions(
            query: "", trending: [trend("grenoble", 3), trend("#5g", 12), trend("deux mots", 40)],
            followed: ["Lyon", "5G"]
        )
        XCTAssertEqual(suggestions.map(\.tag), ["5g", "grenoble", "Lyon", "speedtest", "4g", "fibre"])
        XCTAssertEqual(suggestions.first?.postCount, 12)
        XCTAssertTrue(suggestions[0].isFollowed, "« 5G » suivi, quelle que soit la casse")
        XCTAssertNil(suggestions[2].postCount)
    }

    /// La saisie filtre par le début du tag, sans accents ni majuscules ; le tag déjà tapé
    /// en entier n'est pas reproposé.
    func testTypedPrefixFiltersWithoutAccents() {
        let trends = [trend("Réseau", 5), trend("rennes", 2), trend("5G", 9)]
        XCTAssertEqual(MentionAutocomplete.hashtagSuggestions(query: "re", trending: trends, followed: []).map(\.tag),
                       ["Réseau", "rennes"])
        XCTAssertEqual(MentionAutocomplete.hashtagSuggestions(query: "5g", trending: trends, followed: []).map(\.tag),
                       [], "« #5G » est complet")
        XCTAssertEqual(MentionAutocomplete.hashtagSuggestions(query: "", trending: [], followed: [], limit: 3).map(\.tag),
                       ["speedtest", "5g", "4g"], "repli sans tendances, celui du serveur (D-H3)")
    }

    /// Choisir un hashtag remplace le jeton entier, `#` compris, et ajoute une espace.
    func testApplyingAHashtagCompletesTheToken() throws {
        let text = "Super débit #spe"
        let t = try XCTUnwrap(MentionAutocomplete.activeToken(in: text, cursor: text.endIndex))
        XCTAssertEqual(t.kind, .hashtag)
        XCTAssertEqual(MentionAutocomplete.apply("speedtest", to: text, token: t).text, "Super débit #speedtest ")
    }

    /// Un pseudo peut contenir un point (règle commune avec le web et le serveur, 26/11) :
    /// « @jean.d » cherche « jean.d » et l'insertion garde le pseudo entier. Un hashtag, lui,
    /// s'arrête au point.
    func testDotBelongsToAHandleButEndsAHashtag() throws {
        let mention = try XCTUnwrap(token("Merci @jean.d"))
        XCTAssertEqual(mention.query, "jean.d")
        XCTAssertEqual(MentionAutocomplete.apply("jean.dupont", to: "Merci @jean.d", token: mention).text, "Merci @jean.dupont ")
        XCTAssertNil(token("Débit au top #5g."), "« #5g. » est fini")
        XCTAssertNil(token("Merci @nora,"), "la virgule termine encore une mention")
    }
}
