import AppKit
import OpenSelectionCore
import os
import XCTest
@testable import OpenClip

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

    override func tearDown() {
        PlatformBrowserProbe.install(adapter: .live, observeWorkspace: false)
        super.tearDown()
    }

    func testBrowserDocumentURLRunsOffMainThreadCachesAndTimesOut() async {
        let browserURL = BrowserDocumentURL()
        defer { browserURL.clearCache() }

        let browser = MockApp(bundleID: "com.apple.Safari", pid: 42424)
        let expected = URL(string: "https://example.com/article")!
        let offMain = OSAllocatedUnfairLock(initialState: false)
        let resolved = await browserURL.focusedDocumentURL(
            for: browser,
            now: Date(),
            timeout: 0.5
        ) { _ in
            offMain.withLock { $0 = !Thread.isMainThread }
            return expected
        }
        XCTAssertEqual(resolved, expected)
        XCTAssertTrue(offMain.withLock { $0 })
        XCTAssertEqual(browserURL.cachedDocumentURL(for: browser), .some(expected))

        let nonBrowser = MockApp(bundleID: "com.apple.TextEdit", pid: 42425)
        XCTAssertEqual(browserURL.cachedDocumentURL(for: nonBrowser), .some(nil))

        browserURL.clearCache()
        let hung = await browserURL.focusedDocumentURL(
            for: browser,
            now: Date(),
            timeout: 0.05
        ) { _ in
            Thread.sleep(forTimeInterval: 0.25)
            return expected
        }
        XCTAssertNil(hung)
    }

    func testBrowserDocumentURLUsesConsolidatedProbeForDynamicBrowser() async {
        let dynamicID = "com.example.doc-url-browser"
        let dynamicURL = URL(fileURLWithPath: "/Applications/DocURLBrowser.app")
        PlatformBrowserProbe.install(
            adapter: BrowserLaunchServicesAdapter(
                htmlViewerBundleIDs: { [dynamicID] },
                httpsApplicationURLs: { [dynamicURL] },
                defaultHTTPSApplicationURL: { dynamicURL },
                applicationURL: { $0 == dynamicID ? dynamicURL : nil },
                bundleIdentifier: { $0 == dynamicURL ? dynamicID : nil },
                displayName: { $0.deletingPathExtension().lastPathComponent }
            ),
            observeWorkspace: false
        )

        let browserURL = BrowserDocumentURL()
        defer { browserURL.clearCache() }

        let browser = MockApp(bundleID: dynamicID, pid: 42426)
        let expected = URL(string: "https://example.com/dynamic")!
        let resolved = await browserURL.focusedDocumentURL(for: browser, now: Date(), timeout: 0.5) { _ in expected }
        XCTAssertEqual(resolved, expected)
        XCTAssertEqual(browserURL.cachedDocumentURL(for: browser), .some(expected))
    }
}
