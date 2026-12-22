import XCTest
@testable import SignalQuest

final class PasswordPolicyTests: XCTestCase {
    func testAcceptsLetterAndDigitFromEightCharacters() {
        XCTAssertNil(PasswordPolicy.shortfall("abcdefg1"))
        XCTAssertTrue(PasswordPolicy.isValid("Monmotdepasse2026"))
    }

    func testRejectsPasswordWithoutDigit() {
        XCTAssertEqual(PasswordPolicy.shortfall("monmotdepasse"), .missingDigit)
        XCTAssertFalse(PasswordPolicy.isValid("monmotdepasse"))
    }

    func testRejectsPasswordWithoutLetter() {
        XCTAssertEqual(PasswordPolicy.shortfall("12345678"), .missingLetter)
        XCTAssertEqual(PasswordPolicy.shortfall("!!!!!!!!"), .missingLetterAndDigit)
    }

    func testLengthBounds() {
        XCTAssertEqual(PasswordPolicy.shortfall("abc1"), .tooShort)
        XCTAssertNil(PasswordPolicy.shortfall(String(repeating: "a", count: 99) + "1"))
        XCTAssertEqual(PasswordPolicy.shortfall(String(repeating: "a", count: 100) + "1"), .tooLong)
    }

    func testIssueMessageIsSilentWhenEmptyOrValid() {
        XCTAssertNil(PasswordPolicy.issueMessage(""))
        XCTAssertNil(PasswordPolicy.issueMessage("abcdefg1"))
        XCTAssertNotNil(PasswordPolicy.issueMessage("abcdefgh"))
    }
}
