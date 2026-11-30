import XCTest
@testable import Core

final class WebsitePatternTests: XCTestCase {
    private func url(_ string: String) -> URL {
        URL(string: string)!
    }

    func testHostPatternMatchesHostAndSubdomains() {
        XCTAssertTrue(WebsitePattern.matches(url("https://google.com/maps"), pattern: "google.com"))
        XCTAssertTrue(WebsitePattern.matches(url("https://www.google.com/maps"), pattern: "google.com"))
        XCTAssertTrue(WebsitePattern.matches(url("https://maps.google.com/"), pattern: "google.com"))
        XCTAssertFalse(WebsitePattern.matches(url("https://notgoogle.com/"), pattern: "google.com"))
        XCTAssertFalse(WebsitePattern.matches(url("https://google.com.evil.test/"), pattern: "google.com"))
    }

    func testPathPatternMatchesAtSlashBoundary() {
        XCTAssertTrue(WebsitePattern.matches(url("https://www.google.com/maps"), pattern: "google.com/maps"))
        XCTAssertTrue(WebsitePattern.matches(url("https://www.google.com/maps/@37.7,-122.4,15z"), pattern: "google.com/maps"))
        XCTAssertFalse(WebsitePattern.matches(url("https://www.google.com/mapsomething"), pattern: "google.com/maps"))
        XCTAssertFalse(WebsitePattern.matches(url("https://www.google.com/"), pattern: "google.com/maps"))
    }

    func testWildcardMatchesAnyRun() {
        XCTAssertTrue(WebsitePattern.matches(url("https://www.youtube.com/watch?v=abc"), pattern: "youtube.com/watch*"))
        XCTAssertTrue(WebsitePattern.matches(url("https://mail.google.com/"), pattern: "*.google.com"))
        XCTAssertTrue(WebsitePattern.matches(url("https://a.b.example.com/"), pattern: "example.com"))
        XCTAssertFalse(WebsitePattern.matches(url("https://example.com/"), pattern: "example.org*"))
    }

    func testSubdomainWildcardWithPathMatchesSubdomainsAndTheBareHost() {
        let pattern = "*.example.com/docs*"
        XCTAssertTrue(WebsitePattern.matches(url("https://help.example.com/docs/start"), pattern: pattern))
        XCTAssertTrue(WebsitePattern.matches(url("https://example.com/docs"), pattern: pattern))
        XCTAssertFalse(WebsitePattern.matches(url("https://example.com/other"), pattern: pattern))
        XCTAssertFalse(WebsitePattern.matches(url("https://notexample.com/docs"), pattern: pattern))
    }

    func testMultipleWildcardsMatchInOrder() {
        XCTAssertTrue(WebsitePattern.matches(url("https://example.com/x/foo/y/bar"), pattern: "example.com/*/foo/*/bar"))
        XCTAssertTrue(WebsitePattern.matches(url("https://example.com/a/b/c"), pattern: "example.com/*"))
        XCTAssertTrue(WebsitePattern.matches(url("https://example.com/abc"), pattern: "example.com/a*c"))
        XCTAssertFalse(WebsitePattern.matches(url("https://example.com/ab"), pattern: "example.com/a*c"))
    }

    func testLongPathWithManyWildcardsReturnsQuickly() {
        let path = String(repeating: "a", count: 4000) + "c"
        XCTAssertFalse(WebsitePattern.matches(
            url("https://example.com/" + path),
            pattern: "example.com/*a*a*a*a*b"
        ))
        XCTAssertTrue(WebsitePattern.matches(
            url("https://example.com/" + path),
            pattern: "example.com/*a*c"
        ))
    }

    func testSchemeWWWCaseQueryAndFragmentAreIgnored() {
        XCTAssertTrue(WebsitePattern.matches(url("https://www.Example.COM/Path?q=1#top"), pattern: "HTTPS://EXAMPLE.com/path"))
        XCTAssertTrue(WebsitePattern.matches(url("http://example.com/"), pattern: "https://www.example.com/"))
        XCTAssertTrue(WebsitePattern.matches(url("https://example.com/foo?x=1"), pattern: "example.com/foo?x=2"))
    }

    func testNonPageURLsAndEmptyPatternsDoNotMatch() {
        XCTAssertFalse(WebsitePattern.matches(url("about:blank"), pattern: "example.com"))
        XCTAssertFalse(WebsitePattern.matches(url("https://example.com/"), pattern: "   "))
        XCTAssertFalse(WebsitePattern.matches(url("https://example.com/"), pattern: "https://"))
    }

    func testSuggestionUsesHostAndFirstPathSegment() {
        XCTAssertEqual(WebsitePattern.suggestion(for: url("https://www.google.com/maps/@37.7,-122.4,15z")), "google.com/maps")
        XCTAssertEqual(WebsitePattern.suggestion(for: url("https://example.com/")), "example.com")
        XCTAssertEqual(WebsitePattern.suggestion(for: url("https://example.com/a/b?x=1")), "example.com/a")
        XCTAssertNil(WebsitePattern.suggestion(for: url("about:blank")))
    }

    func testSiteIsTheNormalizedHost() {
        XCTAssertEqual(WebsitePattern.site(for: url("https://www.LeetCode.com/problems/two-sum")), "leetcode.com")
        XCTAssertEqual(WebsitePattern.site(for: url("https://maps.google.com/maps")), "maps.google.com")
        XCTAssertNil(WebsitePattern.site(for: url("about:blank")))
    }

    func testScopeSplitsHostFromPath() {
        XCTAssertEqual(WebsitePattern.scope(of: "leetcode.com"), .site)
        XCTAssertEqual(WebsitePattern.scope(of: "https://www.leetcode.com"), .site)
        XCTAssertEqual(WebsitePattern.scope(of: "leetcode.com/problems"), .section)
        XCTAssertEqual(WebsitePattern.scope(of: "youtube.com/watch*"), .section)
        XCTAssertNil(WebsitePattern.scope(of: "  "))
    }

    func testPathReturnsLeadingSlashForSectionPatterns() {
        XCTAssertEqual(WebsitePattern.path(of: "leetcode.com/problems"), "/problems")
        XCTAssertEqual(WebsitePattern.path(of: "https://www.Google.com/Maps/Place"), "/maps/place")
        XCTAssertNil(WebsitePattern.path(of: "google.com"))
    }

    func testGroupsNestSectionsUnderTheirHost() {
        let groups = WebsitePattern.groups([
            "leetcode.com/problems",
            "google.com/maps",
            "leetcode.com",
            "leetcode.com/contest",
            "google.com/search"
        ])

        XCTAssertEqual(groups.map(\.pattern), ["leetcode.com", "google.com/maps", "google.com/search"])
        XCTAssertEqual(groups.map(\.sections), [["leetcode.com/contest", "leetcode.com/problems"], [], []])
    }

    func testGroupsKeepSectionsWithoutAHostRowAtTheTop() {
        let groups = WebsitePattern.groups(["a.com/one", "b.com", "c.com/two"])

        XCTAssertEqual(groups.map(\.pattern), ["b.com", "a.com/one", "c.com/two"])
        XCTAssertEqual(groups.map(\.sections), [[], [], []])
    }

    func testGroupingMatchesHostCaseInsensitively() {
        let groups = WebsitePattern.groups(["Example.com", "example.com/path"])

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].pattern, "Example.com")
        XCTAssertEqual(groups[0].sections, ["example.com/path"])
    }

    func testSubdomainWildcardSectionNestsUnderTheHost() {
        let groups = WebsitePattern.groups(["example.com", "*.Example.com/docs*"])

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].sections, ["*.Example.com/docs*"])
    }

    func testHostOnlyWildcardsMatchViaGlob() {
        XCTAssertTrue(WebsitePattern.matches(url("https://google.com/"), pattern: "google.*"))
        XCTAssertTrue(WebsitePattern.matches(url("https://google.co.uk/search"), pattern: "google.*"))
        XCTAssertTrue(WebsitePattern.matches(url("https://maps.google.com/"), pattern: "google.*"))
        XCTAssertFalse(WebsitePattern.matches(url("https://notgoogle.com/"), pattern: "google.*"))

        XCTAssertTrue(WebsitePattern.matches(url("https://example.com/"), pattern: "*example.com"))
        XCTAssertTrue(WebsitePattern.matches(url("https://sub.example.com/"), pattern: "*example.com"))
        XCTAssertTrue(WebsitePattern.matches(url("https://notexample.com/"), pattern: "*example.com"))
        XCTAssertFalse(WebsitePattern.matches(url("https://example.org/"), pattern: "*example.com"))
    }

    func testSubdomainWildcardWithoutPathWildcardMatchesSubpathsAtSlashBoundary() {
        let pattern = "*.example.com/docs"
        XCTAssertTrue(WebsitePattern.matches(url("https://help.example.com/docs"), pattern: pattern))
        XCTAssertTrue(WebsitePattern.matches(url("https://help.example.com/docs/start"), pattern: pattern))
        XCTAssertTrue(WebsitePattern.matches(url("https://example.com/docs/start"), pattern: pattern))
        XCTAssertFalse(WebsitePattern.matches(url("https://help.example.com/docs2"), pattern: pattern))
        XCTAssertFalse(WebsitePattern.matches(url("https://example.com/other"), pattern: pattern))
        XCTAssertFalse(WebsitePattern.matches(url("https://notexample.com/docs/start"), pattern: pattern))
        XCTAssertFalse(WebsitePattern.matches(url("https://evil.com/a.example.com/docs"), pattern: pattern))
    }

    func testPortsAreStrippedFromHostPatterns() {
        XCTAssertTrue(WebsitePattern.matches(url("http://localhost:3000/app"), pattern: "localhost:3000"))
        XCTAssertTrue(WebsitePattern.matches(url("http://localhost/app"), pattern: "localhost:3000"))
        XCTAssertTrue(WebsitePattern.matches(
            url("https://example.com:8443/docs/start"),
            pattern: "https://www.example.com:8443/docs"
        ))
        XCTAssertEqual(WebsitePattern.scope(of: "localhost:3000"), .site)
        XCTAssertEqual(WebsitePattern.scope(of: "localhost:3000/api"), .section)
        XCTAssertEqual(WebsitePattern.path(of: "localhost:3000/api"), "/api")

        let groups = WebsitePattern.groups(["localhost:3000", "localhost:3000/api"])
        XCTAssertEqual(groups.map(\.pattern), ["localhost:3000"])
        XCTAssertEqual(groups.map(\.sections), [["localhost:3000/api"]])
    }
}
