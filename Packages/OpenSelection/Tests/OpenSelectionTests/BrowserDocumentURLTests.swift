import AppKit
import os
import XCTest
@testable import OpenSelection

final class BrowserDocumentURLTests: XCTestCase {
    private final class MockApp: NSRunningApplication, @unchecked Sendable {
        private let bundleID: String?
        private let pid: pid_t
        init(bundleID: String?, pid: pid_t) {
            self.bundleID = bundleID
            self.pid = pid
            super.init()
        }
        override var bundleIdentifier: String? { bundleID }
        override var processIdentifier: pid_t { pid }
    }

    func testBrowserDocumentURLRunsOffMainThreadCachesAndTimesOut() async {
        BrowserDocumentURL.clearCache()
        defer { BrowserDocumentURL.clearCache() }

        let browser = MockApp(bundleID: "com.apple.Safari", pid: 42424)
        let expected = URL(string: "https://example.com/article")!
        let offMain = OSAllocatedUnfairLock(initialState: false)
        let resolved = await BrowserDocumentURL.focusedDocumentURL(
            for: browser,
            now: Date(),
            timeout: 0.5
        ) { _ in
            offMain.withLock { $0 = !Thread.isMainThread }
            return expected
        }
        XCTAssertEqual(resolved, expected)
        XCTAssertTrue(offMain.withLock { $0 })
        XCTAssertEqual(BrowserDocumentURL.cachedDocumentURL(for: browser), .some(expected))

        let nonBrowser = MockApp(bundleID: "com.apple.TextEdit", pid: 42425)
        XCTAssertEqual(BrowserDocumentURL.cachedDocumentURL(for: nonBrowser), .some(nil))

        BrowserDocumentURL.clearCache()
        let hung = await BrowserDocumentURL.focusedDocumentURL(
            for: browser,
            now: Date(),
            timeout: 0.05
        ) { _ in
            Thread.sleep(forTimeInterval: 0.25)
            return expected
        }
        XCTAssertNil(hung)
    }
}
