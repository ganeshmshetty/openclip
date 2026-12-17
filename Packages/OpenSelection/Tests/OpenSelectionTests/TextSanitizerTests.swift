import XCTest
@testable import OpenSelection

final class TextSanitizerTests: XCTestCase {

    func testEmptyAndNilAreNotSubstantial() {
        XCTAssertFalse(TextSanitizer.isSubstantial(nil))
        XCTAssertFalse(TextSanitizer.isSubstantial(""))
    }

    func testStandardWhitespaceIsNotSubstantial() {
        XCTAssertFalse(TextSanitizer.isSubstantial("   "))
        XCTAssertFalse(TextSanitizer.isSubstantial("\t\t"))
        XCTAssertFalse(TextSanitizer.isSubstantial("\n\r\n"))
        XCTAssertFalse(TextSanitizer.isSubstantial(" \t \n \r "))
    }

    func testInvisibleAndZeroWidthCharactersAreNotSubstantial() {
        XCTAssertFalse(TextSanitizer.isSubstantial("\u{0000}"))
        XCTAssertFalse(TextSanitizer.isSubstantial("\u{00A0}"))
        XCTAssertFalse(TextSanitizer.isSubstantial("\u{200B}"))
        XCTAssertFalse(TextSanitizer.isSubstantial("\u{200C}"))
        XCTAssertFalse(TextSanitizer.isSubstantial("\u{200D}"))
        XCTAssertFalse(TextSanitizer.isSubstantial("\u{2060}"))
        XCTAssertFalse(TextSanitizer.isSubstantial("\u{FEFF}"))
        XCTAssertFalse(TextSanitizer.isSubstantial("\u{200B}\u{00A0}\u{FEFF}   \n"))
    }

    func testSubstantialTextReturnsTrue() {
        XCTAssertTrue(TextSanitizer.isSubstantial("a"))
        XCTAssertTrue(TextSanitizer.isSubstantial("Hello World"))
        XCTAssertTrue(TextSanitizer.isSubstantial("  \u{200B}text\u{FEFF}  "))
        XCTAssertTrue(TextSanitizer.isSubstantial("123"))
        XCTAssertTrue(TextSanitizer.isSubstantial("🎯"))
    }

    func testSanitize() {
        XCTAssertNil(TextSanitizer.sanitize(nil))
        XCTAssertNil(TextSanitizer.sanitize(""))
        XCTAssertNil(TextSanitizer.sanitize("  \u{200B}\u{FEFF}  "))
        XCTAssertEqual(TextSanitizer.sanitize("  hello  "), "hello")
        XCTAssertEqual(TextSanitizer.sanitize("\u{200B}openclip\u{FEFF}"), "openclip")
    }
}
