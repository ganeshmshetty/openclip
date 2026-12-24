import OpenSelectionCore
import XCTest
@testable import OpenClip

@MainActor
final class BrowserTabOpenerTests: XCTestCase {
    private final class Calls: @unchecked Sendable {
        var launched: [(URL, String)] = []
        var launchServices: [(URL, String)] = []
        var scripts = 0
    }

    private func opener(private isPrivate: Bool, launchSucceeds: Bool = true, calls: Calls) -> BrowserTabOpener {
        var opener = BrowserTabOpener()
        opener.runAppleScript = { _, _ in calls.scripts += 1; throw NSError(domain: "test", code: 1) }
        opener.canScriptTabs = { _ in true }
        opener.openWithApplication = { url, id in calls.launchServices.append((url, id)); return true }
        opener.openDefault = { _ in XCTFail("unexpected default open") }
        opener.isPrivateWindow = { _ in isPrivate }
        opener.launchPrivateWindow = { url, id in calls.launched.append((url, id)); return launchSucceeds }
        return opener
    }

    private let url = URL(string: "https://example.com/?q=a%20b")!

    override func setUp() {
        super.setUp()
        BrowserTabOpener.resetScriptCapabilityCacheForTesting()
    }

    override func tearDown() {
        PlatformBrowserProbe.install(adapter: .live, observeWorkspace: false)
        super.tearDown()
    }

    func testPrivateFirefoxUsesPrivateWindowLaunch() async {
        let calls = Calls()
        await opener(private: true, calls: calls).open(url, inApp: "org.mozilla.firefox")
        XCTAssertEqual(calls.launched.map(\.0), [url])
        XCTAssertEqual(calls.launched.map(\.1), ["org.mozilla.firefox"])
        XCTAssertTrue(calls.launchServices.isEmpty)
        XCTAssertEqual(calls.scripts, 0)
    }

    func testPrivateWindowConfigurationForcesANewLaunchServicesInstance() {
        let configuration = BrowserTabOpener.privateWindowConfiguration(for: url)
        XCTAssertTrue(configuration.createsNewApplicationInstance, "LaunchServices drops arguments when it reuses a running app")
        XCTAssertTrue(configuration.activates)
        XCTAssertEqual(
            configuration.arguments ?? [],
            ["--private-window", url.absoluteString]
        )
    }

    func testNonPrivateFirefoxSkipsTabScriptingAndUsesLaunchServices() async {
        let calls = Calls()
        await opener(private: false, calls: calls).open(url, inApp: "org.mozilla.firefox")
        XCTAssertTrue(calls.launched.isEmpty)
        XCTAssertEqual(calls.scripts, 0)
        XCTAssertEqual(calls.launchServices.map(\.1), ["org.mozilla.firefox"])
    }

    func testNonFirefoxBrowserIgnoresPrivateCheck() async {
        let calls = Calls()
        await opener(private: true, calls: calls).open(url, inApp: "com.google.Chrome")
        XCTAssertTrue(calls.launched.isEmpty)
        XCTAssertEqual(calls.scripts, 1)
        XCTAssertEqual(calls.launchServices.map(\.1), ["com.google.Chrome"])
    }

    func testPrivateLaunchFailureFallsBack() async {
        let calls = Calls()
        await opener(private: true, launchSucceeds: false, calls: calls).open(url, inApp: "org.mozilla.firefox")
        XCTAssertEqual(calls.launched.count, 1)
        XCTAssertEqual(calls.scripts, 0)
        XCTAssertEqual(calls.launchServices.map(\.1), ["org.mozilla.firefox"])
    }

    func testFailedAppleScriptIsNotRetriedForSameBundle() async {
        let calls = Calls()
        let browserOpener = opener(private: false, calls: calls)
        await browserOpener.open(url, inApp: "com.google.Chrome")
        await browserOpener.open(url, inApp: "com.google.Chrome")
        XCTAssertEqual(calls.scripts, 1, "a failed scripting dictionary is not retried on every tab open")
        XCTAssertEqual(calls.launchServices.map(\.1), ["com.google.Chrome", "com.google.Chrome"])
    }

    func testTransientAppleScriptTimeoutIsRetried() async {
        let calls = Calls()
        var browserOpener = BrowserTabOpener()
        browserOpener.openWithApplication = { url, id in calls.launchServices.append((url, id)); return true }
        browserOpener.openDefault = { _ in XCTFail("unexpected default open") }
        browserOpener.canScriptTabs = { _ in true }
        browserOpener.runAppleScript = { _, _ in
            calls.scripts += 1
            throw NSError(domain: NSOSStatusErrorDomain, code: -1712)
        }
        await browserOpener.open(url, inApp: "com.google.Chrome")
        await browserOpener.open(url, inApp: "com.google.Chrome")
        XCTAssertEqual(calls.scripts, 2, "timeouts must not disable tab scripting until restart")
    }

    func testAdvertisesAppleScriptAcceptsLegacyStringAndRejectsEmptyDefinition() {
        XCTAssertTrue(BrowserClassifier.advertisesAppleScript(in: ["NSAppleScriptEnabled": true]))
        XCTAssertTrue(BrowserClassifier.advertisesAppleScript(in: ["NSAppleScriptEnabled": "YES"]))
        XCTAssertTrue(BrowserClassifier.advertisesAppleScript(in: ["NSAppleScriptEnabled": "yes"]))
        XCTAssertTrue(BrowserClassifier.advertisesAppleScript(in: ["OSAScriptingDefinition": "App.sdef"]))
        XCTAssertFalse(BrowserClassifier.advertisesAppleScript(in: ["OSAScriptingDefinition": ""]))
        XCTAssertFalse(BrowserClassifier.advertisesAppleScript(in: ["NSAppleScriptEnabled": false]))
        XCTAssertFalse(BrowserClassifier.advertisesAppleScript(in: [:]))
    }

    func testCanScriptTabsUsesConsolidatedBrowserMetadataAdapter() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-tab-opener-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        func makeApp(_ bundleID: String, plist: [String: Any]) throws -> URL {
            let url = tempRoot.appendingPathComponent("\(bundleID).app", isDirectory: true)
            try FileManager.default.createDirectory(
                at: url.appendingPathComponent("Contents", isDirectory: true),
                withIntermediateDirectories: true
            )
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: url.appendingPathComponent("Contents/Info.plist"))
            return url
        }

        let scriptableID = "com.example.scriptable-tab-browser"
        let plainID = "com.example.plain-tab-browser"
        let scriptableURL = try makeApp(scriptableID, plist: ["OSAScriptingDefinition": "Tabs.sdef"])
        let plainURL = try makeApp(plainID, plist: [:])
        let urls = [scriptableID: scriptableURL, plainID: plainURL]
        let idsByURL = [scriptableURL: scriptableID, plainURL: plainID]

        PlatformBrowserProbe.install(
            adapter: BrowserLaunchServicesAdapter(
                htmlViewerBundleIDs: { [scriptableID, plainID] },
                httpsApplicationURLs: { [scriptableURL, plainURL] },
                defaultHTTPSApplicationURL: { scriptableURL },
                applicationURL: { urls[$0] },
                bundleIdentifier: { idsByURL[$0] },
                displayName: { $0.deletingPathExtension().lastPathComponent }
            ),
            observeWorkspace: false
        )

        let opener = BrowserTabOpener()
        XCTAssertTrue(opener.shouldTryAppleScript(for: scriptableID))
        XCTAssertFalse(opener.shouldTryAppleScript(for: plainID))

        let updatedData = try PropertyListSerialization.data(fromPropertyList: [:], format: .xml, options: 0)
        try updatedData.write(to: scriptableURL.appendingPathComponent("Contents/Info.plist"))
        PlatformBrowserProbe.invalidate()
        XCTAssertFalse(opener.shouldTryAppleScript(for: scriptableID))
    }

    func testSkipsAppleScriptWhenAppDoesNotAdvertiseScripting() async {
        let calls = Calls()
        var browserOpener = opener(private: false, calls: calls)
        browserOpener.canScriptTabs = { _ in false }
        await browserOpener.open(url, inApp: "com.google.Chrome")
        XCTAssertEqual(calls.scripts, 0)
        XCTAssertEqual(calls.launchServices.map(\.1), ["com.google.Chrome"])
    }

    func testPrivateWindowProbeFailsOpenOnAXTimeout() async {
        let finished = XCTestExpectation(description: "AX probe finishes")
        let runner = BoundedAXRunner(label: "test.private-window-probe", qos: .utility, maxConcurrent: 1)
        let started = Date()
        let isPrivate = await BrowserTabOpener.privateWindowProbe(
            pid: 4242,
            timeout: 0.03,
            runner: runner,
            read: { _, _ in
                Thread.sleep(forTimeInterval: 0.12)
                finished.fulfill()
                return true
            }
        )
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertFalse(isPrivate, "AX timeout must fail open to the normal-window path")
        XCTAssertLessThan(elapsed, 0.1)
        XCTAssertLessThanOrEqual(BrowserTabOpener.privateWindowAXTimeout, 0.2)
        await fulfillment(of: [finished], timeout: 1.0)
    }

    func testCraAppleScriptOmitsActiveTabIndex() {
        for bundleID in ["dk.kildahl.cra", "dk.kildahl.cra.dev"] {
            let script = BrowserTabOpener.appleScript(url: url, bundleID: bundleID)
            XCTAssertTrue(script.contains(#"tell application id "\#(bundleID)""#))
            XCTAssertTrue(script.contains(#"tell front window to make new tab with properties {URL:"\#(url.absoluteString)"}"#))
            XCTAssertFalse(script.contains("active tab index"))
        }
    }
}
