import XCTest
@testable import SignalQuest

/// Refonte des cartes de posts automatiques (04/11) : jauge de débit, mots des
/// étoiles et tracé coloré d'une session.
final class FeedAutomaticCardsRedesignTests: XCTestCase {
    private func contribution(text: String = "Toits de Montréal", visibility: String = "public",
                              precision: String = "city", place: String = "Montréal",
                              extra: String = "", attachments: String) throws -> UnifiedSocialFeedItem {
        let data = Data("""
        {"id":"p","kind":"post","sourceType":"post","sourceId":"p","author":{"id":"a","name":"Camille"},
         "text":"\(text)","visibility":"\(visibility)","locationPrecision":"\(precision)","status":"active",
         "placeLabel":"\(place)","attachments":[\(attachments)]\(extra)}
        """.utf8)
        return try JSONDecoder.signalQuest.decode(UnifiedSocialFeedItem.self, from: data)
    }

    private let image = #"{"id":"photo","kind":"image","url":"https://media.example.test/1.jpg","thumbnailUrl":"https://media.example.test/s.jpg","altText":"Antenne sur le toit"}"#

    @MainActor
    func testAlbumPreservesOrderAndPrefetchesOnlyTheFirstFullImage() throws {
        let second = #"{"id":"photo2","kind":"photo","thumbnailUrl":"https://media.example.test/2.jpg"}"#
        let post = try contribution(attachments: image + "," + second)
        let album = try XCTUnwrap(FeedPhotoAlbum(item: post))
        XCTAssertEqual(album.pages.map { $0.url.lastPathComponent }, ["1.jpg", "2.jpg"])
        XCTAssertEqual(album.pages.first?.label, "Antenne sur le toit")
        XCTAssertEqual(FeedItemCard.feedPrefetchImage(for: post)?.url, album.pages.first?.url)
        XCTAssertEqual(FeedPhotoMosaic.publicPlace(for: post), "Montréal")
    }

    @MainActor
    func testLongCaptionsAndMixedMediaKeepPhotosWithoutLosingTheirContent() throws {
        let note = #"{"id":"audio","kind":"audio","url":"https://media.example.test/voice.m4a"}"#
        let video = #"{"id":"video","kind":"video","url":"https://media.example.test/clip.mp4"}"#
        let mixed = try contribution(attachments: image + "," + note)
        XCTAssertEqual(FeedPhotoAlbum(item: mixed)?.pages.count, 1)
        XCTAssertEqual(mixed.attachments.count, 2)
        XCTAssertNotNil(FeedVoiceNote(item: mixed))
        XCTAssertTrue(FeedPhotoMosaic.hasPhotos([mixed]))
        let text = try contribution(text: String(repeating: "Description ", count: 15), attachments: image)
        XCTAssertEqual(FeedPhotoAlbum(item: text)?.caption, text.displayText.trimmingCharacters(in: .whitespaces))
        XCTAssertEqual(FeedPhotoAlbum(item: text)?.pages.count, 1)
        XCTAssertFalse(FeedPhotoMosaic.hasPhotos([try contribution(attachments: video + "," + note)]))
        let document = try contribution(attachments: image.replacingOccurrences(of: "1.jpg", with: "1.pdf"))
        XCTAssertNil(FeedPhotoAlbum(item: document))
        XCTAssertFalse(FeedPhotoMosaic.hasPhotos([document]))
        let pdf = #"{"id":"f","kind":"file","url":"https://media.example.test/f","metadata":{"contentType":"application/pdf"}}"#
        XCTAssertFalse(FeedPhotoMosaic.hasPhotos([try contribution(attachments: pdf)]))
    }

    @MainActor
    func testMosaicDoesNotRevealHiddenLocationsOrPrefetchPrivateImages() throws {
        for item in [
            try contribution(visibility: "friends", attachments: image),
            try contribution(extra: #","metadata":{"authorOnlyReason":"private_zone"}"#, attachments: image)
        ] {
            XCTAssertNil(FeedPhotoMosaic.publicPlace(for: item))
            XCTAssertNil(FeedItemCard.feedPrefetchImage(for: item))
            XCTAssertFalse(item.hasPublicFeedMedia)
        }
        let hidden = try contribution(precision: "none", attachments: image)
        XCTAssertNil(FeedPhotoMosaic.publicPlace(for: hidden))
        let exact = try contribution(place: "GPS 45.5019, -73.5674", attachments: image)
        XCTAssertNil(FeedPhotoMosaic.publicPlace(for: exact))
    }

    @MainActor
    func testSiteFallbackUsesOnlyTheVisibleMunicipalityAndAnExplicitLink() throws {
        func photo(precision: String, missing: Bool) throws -> UnifiedSocialFeedItem {
            let attachments = missing ? "" : image
            let data = Data("""
            {"id":"p","kind":"antenna_photo","sourceType":"post","sourceId":"p",
             "author":{"id":"a","name":"Camille"},"text":"","visibility":"public",
             "locationPrecision":"\(precision)","status":"active","placeLabel":"12345",
             "metadata":{"siteId":"12345","siteCommune":"Lyon"},"attachments":[\(attachments)]}
            """.utf8)
            return try JSONDecoder.signalQuest.decode(UnifiedSocialFeedItem.self, from: data)
        }
        let visible = try photo(precision: "city", missing: false)
        XCTAssertEqual(FeedPhotoMosaic.publicPlace(for: visible), "Lyon")
        XCTAssertEqual(visible.photoSiteLink, .site(id: "12345", market: nil, operatorKey: nil))
        let missing = try photo(precision: "city", missing: true)
        XCTAssertNil(FeedPhotoAlbum(item: missing))
        XCTAssertNil(FeedItemCard.feedPrefetchImage(for: missing))
        XCTAssertEqual(missing.photoSiteLink, visible.photoSiteLink)
        for missing in [true, false] {
            let hidden = try photo(precision: "none", missing: missing)
            XCTAssertNil(hidden.photoSiteLink)
            XCTAssertNil(FeedPhotoMosaic.publicPlace(for: hidden))
        }
    }

    @MainActor
    func testPhotoOnSiteAndTestIncludesTheRelatedRecord() throws {
        for target in ["custom_site", "speedtest"] {
            let item = try contribution(extra: #","targetType":"\#(target)""#, attachments: image)
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.signalQuest.encode(item)) as? [String: Any])
            object["kind"] = "validation"
            let post = try JSONDecoder.signalQuest.decode(UnifiedSocialFeedItem.self,
                                                           from: JSONSerialization.data(withJSONObject: object))
            XCTAssertEqual(post.cardKind, target == "speedtest" ? "speedtest" : "validation")
            XCTAssertEqual(FeedPhotoAlbum(item: post)?.pages.count, 1)
            XCTAssertNotNil(FeedItemCard.companionTitle(for: post))
            XCTAssertEqual(FeedItemCard.feedPrefetchImage(for: post)?.url.lastPathComponent, "1.jpg")
        }
    }

    func testSharePermissionAndRelativePhotoURLs() throws {
        let local = image.replacingOccurrences(of: "https://media.example.test/", with: "/media/")
        let item = try contribution(extra: #","permissions":{"canShare":false}"#, attachments: local)
        XCTAssertEqual(FeedPhotoAlbum(item: item)?.pages.first?.url.host, AppConfig.current.apiBaseURL.host)
        XCTAssertFalse(item.offersFeedShare)
        let hidden = try contribution(visibility: "private", attachments: image)
        XCTAssertFalse(hidden.offersFeedShare)
        let denied = image.replacingOccurrences(of: "https://media.example.test/", with: "file:///")
        XCTAssertNil(FeedPhotoAlbum(item: try contribution(attachments: denied)))
    }

    @MainActor
    func testRedactedPlaceIsNotReintroducedByTheCoverOrQuote() throws {
        for extra in [#","signal":{"detailsHidden":true,"city":"Montréal"}"#,
                      #","metadata":{"authorOnlyReason":"private_zone"}"#] {
            let item = try contribution(extra: extra, attachments: image)
            XCTAssertFalse(item.allowsFeedLocation)
            XCTAssertNil(item.visibleFeedPlace)
            XCTAssertNil(FeedPhotoMosaic.publicPlace(for: item))
        }
        let hidden = try contribution(precision: "none", attachments: image)
        XCTAssertFalse(hidden.allowsFeedLocation)
        XCTAssertNil(hidden.visibleFeedPlace)
        XCTAssertNil(FeedQuoteInset.metaLine(hidden))
    }

    // MARK: Jauge de débit

    func testSpeedScaleSitsOnTheTierBoundaries() {
        // Six paliers de largeur égale (v2) : chaque seuil du contrat tombe sur une frontière.
        for (index, threshold) in [10.0, 30, 100, 300, 1_000].enumerated() {
            XCTAssertEqual(FeedSpeedScale.position(mbps: threshold), Double(index + 1) / 6, accuracy: 1e-9, "\(threshold)")
        }
    }

    func testSpeedScaleKeepsRoomAboveOneGigabit() {
        // La 5G dépasse souvent 1 000 Mbit/s : le dernier palier va jusqu'à 3 000.
        XCTAssertEqual(FeedSpeedScale.position(mbps: 1_450), (5 + log(1.45) / log(3)) / 6, accuracy: 1e-9)
        XCTAssertLessThan(FeedSpeedScale.position(mbps: 2_000), 1)
        XCTAssertEqual(FeedSpeedScale.position(mbps: 3_000), 1, accuracy: 1e-9)
        XCTAssertEqual(FeedSpeedScale.position(mbps: 9_000), 1, accuracy: 1e-9)
        XCTAssertEqual(FeedSpeedScale.position(mbps: 118), (3 + log(1.18) / log(3)) / 6, accuracy: 1e-9)
        XCTAssertEqual(FeedSpeedScale.position(mbps: 0), 0)
    }

    func testSpeedScaleUsesTheMapColours() {
        // Les couleurs de la couche speedtest de la carte, du plus lent au plus rapide.
        XCTAssertEqual(FeedSpeedScale.tiers.map(\.hex),
                       [0xEF4444, 0xF97316, 0xEAB308, 0x84CC16, 0x22C55E, 0x15803D])
        XCTAssertEqual(FeedSpeedScale.tiers.map { SQNetworkColors.speedHex($0.lowerBoundMbps) }, FeedSpeedScale.tiers.map(\.hex))
    }

    // MARK: Note de signal

    func testStarsHaveWords() {
        let english = Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true
        let expected: [String?] = english
            ? [nil, "Very poor", "Rather poor", "Okay", "Rather good", "Very good", nil]
            : [nil, "Très mal", "Plutôt mal", "Correct", "Plutôt bien", "Très bien", nil]
        XCTAssertEqual((0...6).map { RatingCardView.starsWords($0) }, expected)
    }

    // MARK: Tracé d'une session (contrat session-signal-trace v1, #958)

    private typealias Vector = (name: String, points: [SessionSignalTrace.Point], states: [String], segments: [String], summary: (String, String)?)

    private let vectors: [Vector] = [
        ("deux points mesurés", [.init(technology: "4G", signalStrength: -85), .init(technology: "4G", signalStrength: -112)], ["good", "critical"], ["critical"], ("good", "critical")),
        ("point « Aucun » au milieu", [.init(technology: "4G", signalStrength: -95), .init(technology: "Aucun", signalStrength: -125), .init(technology: "5G", signalStrength: -78)], ["fair", "noService", "excellent"], ["noService", "excellent"], ("excellent", "fair")),
        ("signal à 0 : sentinelle", [.init(technology: "4G", signalStrength: -90), .init(technology: "4G", signalStrength: 0)], ["good", "unknown"], ["unknown"], ("good", "good")),
        ("−140 en RSRP : identité factice, pas une mesure", [.init(technology: "4G", signalStrength: -100), .init(technology: "4G", signalStrength: -140)], ["fair", "unknown"], ["unknown"], ("fair", "fair")),
        ("hors plage 3GPP : valeur invalide", [.init(technology: "4G", signalStrength: -85), .init(technology: "4G", signalStrength: -30)], ["good", "unknown"], ["unknown"], ("good", "good")),
        ("ancien « Aucun » d'iOS servi « Inconnu », alias LTE et 4G+", [.init(technology: "Inconnu", signalStrength: 0), .init(technology: "LTE", signalStrength: -80), .init(technology: "4G+", signalStrength: -101)], ["unknown", "excellent", "poor"], ["excellent", "poor"], ("excellent", "poor")),
        ("2G et 3G à leurs propres seuils, jamais à l'échelle LTE", [.init(technology: "2G", signalStrength: -70), .init(technology: "3G", signalStrength: -76)], ["excellent", "good"], ["good"], ("excellent", "good")),
        ("aucun point mesuré", [.init(technology: "Aucun", signalStrength: 0), .init(technology: "4G", signalStrength: 0)], ["noService", "unknown"], ["unknown"], nil),
        ("un seul point", [.init(technology: "4G", signalStrength: -85)], ["good"], [], ("good", "good")),
    ]

    func testTraceVectors() {
        XCTAssertEqual(vectors.count, 9)
        for vector in vectors {
            XCTAssertEqual(SessionSignalTrace.states(vector.points).map(\.contractKey), vector.states, vector.name)
            XCTAssertEqual(SessionSignalTrace.segments(vector.points).map(\.contractKey), vector.segments, vector.name)
            switch (SessionSignalTrace.summary(vector.points), vector.summary) {
            case (.none, nil): break
            case (.range(let best, let worst), let expected?):
                XCTAssertEqual(best.contractKey, expected.0, vector.name)
                XCTAssertEqual(worst.contractKey, expected.1, vector.name)
            case (let got, let expected):
                XCTFail("\(vector.name) : \(got) au lieu de \(String(describing: expected))")
            }
        }
    }

    /// Contrat v3 (21/11) : « Sans réseau » est un gris ardoise plein, plus hachuré.
    func testNoServiceIsPlainSlateAndUnknownIsGrey() {
        XCTAssertFalse(SQQualityScale.Signal.noService.isHatched)
        XCTAssertEqual(SQQualityScale.Signal.noService.hex, 0x64748B)
        XCTAssertEqual(SQQualityScale.Signal.unknown.hex, 0x9CA3AF)
    }

    func testSessionPointsDecodeTheirSignal() throws {
        let json = #"{"latitude":45.2,"longitude":5.72,"signalStrength":-95,"technology":"5G"}"#
        let point = try JSONDecoder().decode(SocialMapPoint.self, from: Data(json.utf8))
        XCTAssertEqual(point.signalStrength, -95)
        XCTAssertEqual(point.technology, "5G")
        let bare = try JSONDecoder().decode(SocialMapPoint.self, from: Data(#"{"latitude":1,"longitude":2}"#.utf8))
        XCTAssertNil(bare.technology)
    }

    // MARK: Carte d'une session (filtre tracé / points)

    private func sessionPoint(_ id: String, lat: Double, tech: String?, dbm: Double?) throws -> CoverageSessionPoint {
        var fields: [String: Any] = ["id": id, "latitude": lat, "longitude": 5.72]
        if let tech { fields["technology"] = tech }
        if let dbm { fields["signalStrength"] = dbm }
        return try JSONDecoder.signalQuest.decode(CoverageSessionPoint.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    func testSessionMapColoursEachPointByItsContractState() throws {
        let points = [
            try sessionPoint("a", lat: 45.20, tech: "4G", dbm: -75),
            try sessionPoint("b", lat: 45.21, tech: "Aucun", dbm: 0),
            try sessionPoint("c", lat: 45.22, tech: "3G", dbm: -100),
            try sessionPoint("d", lat: 45.23, tech: "Inconnu", dbm: -90)
        ]
        let overlay = SessionPointsOverlay(points: points, followsContract: true, connects: true)
        let expected: [SQQualityScale.Signal] = [.excellent, .noService, .weak, .unknown]
        XCTAssertEqual(overlay.dots.map(\.color), expected.map(\.uiColor.cgColor))
        XCTAssertEqual(overlay.dots.map(\.dashed), [false, false, false, false], "v3 : plus de pointillé sans réseau")
        // Contrat v1 : aucune coupure, même sur un trou de mesure.
        XCTAssertFalse(overlay.cutsGaps)
    }

    func testMyMeasurementsKeepTheirFormerRendering() throws {
        // Sans style, « Mes mesures » garde le RSRP seul et les coupures sur les trous.
        let point = try sessionPoint("a", lat: 45.2, tech: "3G", dbm: -100)
        let overlay = SessionPointsOverlay(points: [point])
        XCTAssertEqual(overlay.dots.first?.color, SessionRSRPColor.cg(-100))
        XCTAssertEqual(overlay.dots.first?.dashed, false)
        XCTAssertTrue(overlay.cutsGaps)
    }
}
