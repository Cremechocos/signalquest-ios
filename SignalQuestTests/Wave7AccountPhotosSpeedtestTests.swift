import UIKit
import XCTest
@testable import SignalQuest

/// Vague 7 : refus du serveur dits dans les deux langues, attente réelle, lecture VoiceOver des photos,
/// zone de flou posée sans glisser. Aucun test ne compare un texte traduit : seulement ce qui change.
@MainActor
final class Wave7AccountPhotosSpeedtestTests: XCTestCase {
    private let serverText = "Texte du serveur en français"

    // MARK: ACC-3, AG3-1, AG6-3, RID-3 : une phrase propre à chaque code

    func testServerCodesOfAccountParcoursHaveTheirOwnSentence() {
        let cases: [(Int, String)] = [
            (409, "APPLE_LINK_REQUIRES_VERIFIED_ACCOUNT"), (409, "APPLE_EMAIL_UNVERIFIED"), (400, "APPLE_EMAIL_MISSING"),
            (401, "APPLE_TOKEN_INVALID"), (403, "APPLE_TOKEN_INVALID"), (409, "APPLE_ALREADY_LINKED"),
            (403, "APPLE_IDENTITY_MISMATCH"), (403, "APPLE_NOT_LINKED"),
            (400, "CURRENT_PASSWORD_INVALID"), (403, "PASSWORD_INVALID"), (403, "PASSWORD_UNAVAILABLE"),
            (403, "EMAIL_CODE_INVALID"), (503, "EMAIL_REAUTH_UNAVAILABLE"), (503, "EMAIL_SEND_FAILED"), (500, "REAUTH_CHALLENGE_FAILED"),
            (400, "TWO_FACTOR_NOT_ENABLED"), (403, "PHOTO_BANNED"), (409, "IDENTIFY_PROXIMITY_NEEDS_POSITION"),
        ]
        for (status, code) in cases {
            for french in [true, false] {
                let message = APIError.userFacingMessage(status: status, code: code, serverMessage: serverText, appIsFrench: french)
                XCTAssertFalse(message.isEmpty, code)
                XCTAssertNotEqual(message, serverText, "\(code) : le texte du serveur ne passe pas tel quel")
                XCTAssertNotEqual(message, APIError.statusFallback(status), "\(code) : plus la phrase générale du statut")
            }
        }
    }

    // MARK: RID-3 : attente servie par le serveur

    func testWaitTextRoundsUpAndNeverInventsAShorterWait() {
        XCTAssertTrue(APIError.waitText(seconds: 30).contains("30"))
        XCTAssertTrue(APIError.waitText(seconds: 5 * 60).contains("5"))
        XCTAssertTrue(APIError.waitText(seconds: 5 * 60 + 1).contains("6"), "une minute entamée compte")
        XCTAssertTrue(APIError.waitText(seconds: 3600).contains("1"))
        XCTAssertFalse(APIError.waitText(seconds: 3600).contains("60"))
        XCTAssertEqual(APIError.waitText(seconds: 3599), APIError.waitText(seconds: 3600))
        XCTAssertNotEqual(APIError.waitText(seconds: 3600), APIError.waitText(seconds: 2 * 3600))
        XCTAssertTrue(APIError.waitText(seconds: 12_240).contains("4"), "3 h 24 : jamais « 3 h »")
    }

    /// Les écrans de correction disent la même attente que le reste de l'app.
    func testCorrectionQuotaSaysTheServedWait() {
        let error = APIError.http(status: 429, code: "RATE_LIMITED", message: "", requestId: nil, retryAfter: 2_400)
        XCTAssertTrue(IdentificationCorrectionText.failure(error).contains("40"), IdentificationCorrectionText.failure(error))
    }

    func testRateLimitSaysTheServedWaitInsteadOfAMoment() {
        for code in [nil, "RATE_LIMITED"] as [String?] {
            let waited = APIError.userFacingMessage(status: 429, code: code, serverMessage: "", appIsFrench: false, retryAfter: 600)
            let unknown = APIError.userFacingMessage(status: 429, code: code, serverMessage: "", appIsFrench: false, retryAfter: nil)
            XCTAssertTrue(waited.contains("10"), waited)
            XCTAssertFalse(unknown.contains(where: \.isNumber), "sans en-tête, aucune durée inventée")
            XCTAssertNotEqual(waited, unknown)
        }
        // Un autre refus 429 garde sa phrase.
        let other = APIError.userFacingMessage(status: 429, code: MessageRequestLimitError.code, serverMessage: "", appIsFrench: false, retryAfter: 600)
        XCTAssertFalse(other.contains("10"), other)
    }

    func testErrorDescriptionCarriesRetryAfter() {
        let error = APIError.http(status: 429, code: "RATE_LIMITED", message: "", requestId: nil, retryAfter: 1800)
        XCTAssertTrue((error.errorDescription ?? "").contains("30"))
    }

    func testSectorOutOfRangeGivesTheLargestAllowedSector() throws {
        let json = #"{"error":"Numéro de secteur trop élevé pour ce support.","code":"SECTORS_OUT_OF_RANGE","maxSector":7,"details":{"maxSector":7}}"#
        let decoded = try JSONDecoder().decode(BackendErrorResponse.self, from: Data(json.utf8))
        let message = APIError.userFacingMessage(status: 400, code: decoded.appCode, serverMessage: decoded.error ?? "", appIsFrench: true)
        XCTAssertTrue(message.contains("7"), message)
        let bare = APIError.userFacingMessage(status: 400, code: "SECTORS_OUT_OF_RANGE", serverMessage: "x", appIsFrench: true)
        XCTAssertFalse(bare.contains(where: \.isNumber))
        XCTAssertNotEqual(bare, message)
    }

    // MARK: SPD-11

    func testSpeedtestRateLimitMessageUsesRetryAfterOnly() {
        let hour = speedtestRateLimitedMessage(retryAfter: 3600)
        XCTAssertTrue(hour.contains(APIError.waitText(seconds: 3600)), hour)
        XCTAssertFalse(speedtestRateLimitedMessage(retryAfter: nil).contains(where: \.isNumber))
        XCTAssertFalse(speedtestRateLimitedMessage(retryAfter: 0).contains(where: \.isNumber))
        XCTAssertNotEqual(hour, speedtestRateLimitedMessage(retryAfter: nil))
    }

    func testRetryAfterHeaderReadsSecondsAndDates() {
        XCTAssertEqual(APIClient.retryAfterSeconds("3599"), 3599)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let later = now.addingTimeInterval(3600)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        XCTAssertEqual(APIClient.retryAfterSeconds(formatter.string(from: later), now: now), 3600)
        XCTAssertNil(APIClient.retryAfterSeconds(nil))
    }

    // MARK: AG2-4

    func testPhotoTileValueSaysPendingOperatorLikesAndComments() throws {
        func photo(approved: Bool) throws -> Photo {
            let json = #"{"id":"p1","approved":\#(approved),"operator":"ORANGE","likeCount":13,"commentCount":27}"#
            return try JSONDecoder().decode(Photo.self, from: Data(json.utf8))
        }
        let pending = PhotosView.tileAccessibilityValue(try photo(approved: false))
        let approved = PhotosView.tileAccessibilityValue(try photo(approved: true))
        XCTAssertNotEqual(pending, approved, "l'attente de vérification se lit")
        XCTAssertTrue(approved.contains("13") && approved.contains("27"))
        XCTAssertTrue(approved.localizedCaseInsensitiveContains("orange"))
        XCTAssertTrue(pending.hasSuffix(approved), "l'état vient avant le reste")
    }

    // MARK: DSG-7

    func testCenteredRegionIsInsideTheImageAndSuccessiveOnesDiffer() {
        let first = PhotoBlurCanvas.centeredRegion(existingCount: 0)
        XCTAssertEqual(first.midX, 0.5, accuracy: 0.0001)
        XCTAssertEqual(first.midY, 0.5, accuracy: 0.0001)
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        for count in 0..<12 {
            XCTAssertTrue(unit.contains(PhotoBlurCanvas.centeredRegion(existingCount: count)))
        }
        XCTAssertNotEqual(first, PhotoBlurCanvas.centeredRegion(existingCount: 1))
    }

    func testRegionResizeAndMoveStayInsideTheImage() {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let region = CGRect(x: 0.8, y: 0.8, width: 0.2, height: 0.2)
        XCTAssertTrue(unit.contains(PhotoBlurCanvas.resized(region, by: 0.9)))
        XCTAssertTrue(unit.contains(PhotoBlurCanvas.moved(region, dx: 0.5, dy: 0.5)))
        let tiny = PhotoBlurCanvas.resized(region, by: -1)
        XCTAssertGreaterThanOrEqual(tiny.width, PhotoBlurCanvas.minimumRegionSide)
        XCTAssertGreaterThan(PhotoBlurCanvas.resized(region, by: 0.05).width, region.width)
        XCTAssertLessThan(PhotoBlurCanvas.resized(region, by: -0.05).width, region.width)
        XCTAssertEqual(PhotoBlurCanvas.moved(CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), dx: 0.05, dy: 0).minX, 0.45, accuracy: 0.0001)
    }

    /// La zone posée au centre est brûlée dans l'image comme une zone dessinée : le centre change, le coin non.
    func testCenteredRegionIsBurnedIntoTheRenderedImage() throws {
        let size = 200
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let source = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { context in
            for x in stride(from: 0, to: size, by: 4) {
                for y in stride(from: 0, to: size, by: 4) {
                    ((x / 4 + y / 4) % 2 == 0 ? UIColor.black : UIColor.white).setFill()
                    context.fill(CGRect(x: x, y: y, width: 4, height: 4))
                }
            }
        }
        let region = PhotoBlurCanvas.centeredRegion(existingCount: 0)
        let rendered = PhotoBlur.render(source, regions: [region])
        let before = try luminances(source, size: size), after = try luminances(rendered, size: size)
        func spread(_ values: [Int], at points: [(Int, Int)]) -> Int {
            let picked = points.map { values[$0.1 * size + $0.0] }
            return (picked.max() ?? 0) - (picked.min() ?? 0)
        }
        let center = [(96, 96), (100, 96), (104, 96), (100, 100)]
        XCTAssertGreaterThan(spread(before, at: center), 200)
        XCTAssertLessThan(spread(after, at: center), spread(before, at: center) / 2, "le centre est flouté")
        let corner = [(4, 4), (8, 4), (12, 4), (8, 8)]
        XCTAssertEqual(spread(after, at: corner), spread(before, at: corner), "le coin reste net")
    }

    private func luminances(_ image: UIImage, size: Int) throws -> [Int] {
        let cgImage = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
        return (0..<(size * size)).map { Int(bytes[$0 * 4]) }
    }
}
