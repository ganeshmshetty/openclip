import XCTest
@testable import OpenClip

final class WebsitePatternDisplayTests: XCTestCase {
    func testShortPatternsPassThrough() {
        XCTAssertEqual(WebsitePatternDisplay.capped("leetcode.com"), "leetcode.com")
        XCTAssertEqual(WebsitePatternDisplay.capped(String(repeating: "a", count: 24)), String(repeating: "a", count: 24))
    }

    func testLongPatternsKeepBothEnds() {
        let capped = WebsitePatternDisplay.capped("developer.mozilla.org/en-US/docs")

        XCTAssertEqual(capped.count, WebsitePatternDisplay.maxLength)
        XCTAssertTrue(capped.hasPrefix("developer."), capped)
        XCTAssertTrue(capped.hasSuffix("docs"), capped)
        XCTAssertTrue(capped.contains("…"), capped)
        XCTAssertNotEqual(capped, "developer.mozilla.org/en-US/docs")
    }
}
