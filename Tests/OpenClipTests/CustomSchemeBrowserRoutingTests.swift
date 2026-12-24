import OpenSelectionCore
import XCTest
@testable import Core
@testable import OpenClip

/// Custom-scheme URLs (scratchpad:, goodlinks://) must not be handed to the
/// source browser, or the browser shows an "allow this website to open…" prompt.
final class CustomSchemeBrowserRoutingTests: XCTestCase {
    private func browserContext(_ text: String = "hello") -> ActionContext {
        let selection = SelectionContext(
            text: text,
            sourceApp: TargetApp(bundleID: "com.apple.Safari", name: "Safari"),
            cursorPosition: .zero,
            timestamp: Date(),
            appPolicy: .default
        )
        return ActionContext(selection: selection, modifiers: [])
    }

    func testHelperOnlyRoutesHTTPToBrowser() {
        XCTAssertEqual(BrowserDetector.browserToOpen(URL(string: "https://example.com")!, sourceBundleIdentifier: "com.apple.Safari"), "com.apple.Safari")
        XCTAssertEqual(BrowserDetector.browserToOpen(URL(string: "HTTP://example.com")!, sourceBundleIdentifier: "com.apple.Safari"), "com.apple.Safari")
        XCTAssertNil(BrowserDetector.browserToOpen(URL(string: "scratchpad:append?text=hi")!, sourceBundleIdentifier: "com.apple.Safari"))
        XCTAssertNil(BrowserDetector.browserToOpen(URL(string: "goodlinks://x-callback-url/save?url=x")!, sourceBundleIdentifier: "com.apple.Safari"))
        XCTAssertNil(BrowserDetector.browserToOpen(URL(string: "https://example.com")!, sourceBundleIdentifier: "com.apple.TextEdit"))
        XCTAssertNil(BrowserDetector.browserToOpen(URL(string: "https://example.com")!, sourceBundleIdentifier: nil))
    }

    override func tearDown() {
        PlatformBrowserProbe.install(adapter: .live, observeWorkspace: false)
        super.tearDown()
    }

    func testBraveOriginIsRecognizedAsBrowser() {
        XCTAssertTrue(BrowserClassifier.isBrowser(bundleIdentifier: "com.brave.Browser.origin"))
        XCTAssertTrue(BrowserClassifier.isBrowser(bundleIdentifier: "com.brave.Browser.origin.beta"))
        XCTAssertEqual(BrowserDetector.browserToOpen(URL(string: "https://example.com")!, sourceBundleIdentifier: "com.brave.Browser.origin"), "com.brave.Browser.origin")
    }

    func testCraIsRecognizedAsBrowser() {
        XCTAssertTrue(BrowserClassifier.isBrowser(bundleIdentifier: "dk.kildahl.cra"))
        XCTAssertTrue(BrowserClassifier.isBrowser(bundleIdentifier: "dk.kildahl.cra.dev"))
        XCTAssertFalse(BrowserClassifier.isBrowser(bundleIdentifier: "dk.kildahl.crashreporter"))
        XCTAssertEqual(BrowserDetector.browserToOpen(URL(string: "https://example.com")!, sourceBundleIdentifier: "dk.kildahl.cra"), "dk.kildahl.cra")
        XCTAssertNil(BrowserDetector.browserToOpen(URL(string: "scratchpad:append?text=hi")!, sourceBundleIdentifier: "dk.kildahl.cra"))
    }

    @MainActor
    func testBrowserCatalogDiscoverUsesSingleSnapshotAndSharedRouterList() {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var html = 0
            var https = 0
            var defaultApp = 0
            func recordHTML() { lock.lock(); html += 1; lock.unlock() }
            func recordHTTPS() { lock.lock(); https += 1; lock.unlock() }
            func recordDefault() { lock.lock(); defaultApp += 1; lock.unlock() }
            func snapshot() -> (Int, Int, Int) { lock.lock(); defer { lock.unlock() }; return (html, https, defaultApp) }
        }

        let safariURL = URL(fileURLWithPath: "/Applications/Safari.app")
        let veljaURL = URL(fileURLWithPath: "/Applications/Velja.app")
        let dynamicURL = URL(fileURLWithPath: "/Applications/DynamicBrowser.app")
        let textEditURL = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        let selfURL = URL(fileURLWithPath: "/Applications/OpenClip.app")
        let byURL: [URL: (id: String, name: String)] = [
            safariURL: ("com.apple.Safari", "Safari"),
            veljaURL: ("com.sindresorhus.Velja", "Velja"),
            dynamicURL: ("com.example.dynamic", "Dynamic Browser"),
            textEditURL: ("com.apple.TextEdit", "TextEdit"),
            selfURL: ("com.openclip.app", "OpenClip")
        ]
        let byID = Dictionary(uniqueKeysWithValues: byURL.map { ($0.value.id, $0.key) })
        let counter = Counter()

        PlatformBrowserProbe.install(
            adapter: BrowserLaunchServicesAdapter(
                htmlViewerBundleIDs: {
                    counter.recordHTML()
                    return ["com.apple.Safari", "com.example.dynamic"]
                },
                httpsApplicationURLs: {
                    counter.recordHTTPS()
                    return [safariURL, veljaURL, dynamicURL, textEditURL, selfURL]
                },
                defaultHTTPSApplicationURL: {
                    counter.recordDefault()
                    return safariURL
                },
                applicationURL: { byID[$0] },
                bundleIdentifier: { byURL[$0]?.id },
                displayName: { byURL[$0]?.name ?? $0.lastPathComponent }
            ),
            observeWorkspace: false
        )

        let discovered = BrowserCatalog.discover(refresh: true, selfBundleID: "com.openclip.app")
        XCTAssertEqual(discovered.map(\.bundleIdentifier), [
            "com.example.dynamic",
            "com.apple.Safari",
            "com.sindresorhus.Velja"
        ])
        XCTAssertFalse(BrowserClassifier.isBrowser(bundleIdentifier: "com.sindresorhus.Velja"))
        XCTAssertTrue(BrowserClassifier.isLinkRouter(bundleIdentifier: "com.sindresorhus.Velja"))
        let counts = counter.snapshot()
        XCTAssertEqual(counts.0, 1)
        XCTAssertEqual(counts.1, 1)
        XCTAssertEqual(counts.2, 1)
    }

    @MainActor
    func testURLTemplateCustomSchemeFromBrowserOpensViaSystem() async throws {
        let action = URLTemplateAction(id: "test.scratchpad", title: "Scratchpad", icon: .symbol("note"), urlTemplate: "scratchpad:append?text={text}&hide")
        let result = try await action.perform(browserContext())
        guard case .openURL(let url) = result else { return XCTFail("Expected .openURL, got \(result)") }
        XCTAssertEqual(url.scheme, "scratchpad")
    }

    @MainActor
    func testURLTemplateHTTPSFromBrowserStillOpensInBrowser() async throws {
        let action = URLTemplateAction(id: "test.search", title: "Search", icon: .symbol("magnifyingglass"), urlTemplate: "https://example.com/?q={text}")
        let result = try await action.perform(browserContext())
        guard case .openURLInApp(let url, let bundleID) = result else { return XCTFail("Expected .openURLInApp, got \(result)") }
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(bundleID, "com.apple.Safari")
    }

    @MainActor
    func testCustomActionCustomSchemeFromBrowserOpensViaSystem() async throws {
        let action = CustomAction(id: "custom.goodlinks", title: "GoodLinks", iconName: "bookmark", type: .openURL(urlTemplate: "goodlinks://x-callback-url/save?url={text}"))
        let result = try await action.perform(browserContext("https://example.com"))
        guard case .openURL(let url) = result else { return XCTFail("Expected .openURL, got \(result)") }
        XCTAssertEqual(url.scheme, "goodlinks")
    }

    @MainActor
    func testCustomActionHTTPSFromBrowserStillOpensInBrowser() async throws {
        let action = CustomAction(id: "custom.search", title: "Search", iconName: "star", type: .openURL(urlTemplate: "https://example.com/?q={text}"))
        let result = try await action.perform(browserContext())
        guard case .openURLInApp(_, let bundleID) = result else { return XCTFail("Expected .openURLInApp, got \(result)") }
        XCTAssertEqual(bundleID, "com.apple.Safari")
    }

    func testLinkBrowserPreferenceParsesStoredValues() {
        XCTAssertEqual(LinkBrowserPreference(stored: ""), .auto)
        XCTAssertEqual(LinkBrowserPreference(stored: "   "), .auto)
        XCTAssertEqual(LinkBrowserPreference(stored: "auto"), .auto)
        XCTAssertEqual(LinkBrowserPreference(stored: "system"), .systemDefault)
        XCTAssertEqual(LinkBrowserPreference(stored: "com.google.Chrome"), .app("com.google.Chrome"))
    }

    func testTargetBundleIdentifierRespectsPreferenceAndWebSchemes() {
        let httpsURL = URL(string: "https://example.com")!
        let customURL = URL(string: "scratchpad:append?text=hi")!

        XCTAssertEqual(
            BrowserDetector.targetBundleIdentifier(for: httpsURL, requestedAppBundleIdentifier: "com.apple.Safari", preference: .auto),
            "com.apple.Safari"
        )
        XCTAssertNil(
            BrowserDetector.targetBundleIdentifier(for: httpsURL, requestedAppBundleIdentifier: nil, preference: .auto)
        )
        XCTAssertNil(
            BrowserDetector.targetBundleIdentifier(for: httpsURL, requestedAppBundleIdentifier: "com.apple.Safari", preference: .systemDefault)
        )
        XCTAssertEqual(
            BrowserDetector.targetBundleIdentifier(for: httpsURL, requestedAppBundleIdentifier: nil, preference: .app("com.google.Chrome")),
            "com.google.Chrome"
        )
        XCTAssertEqual(
            BrowserDetector.targetBundleIdentifier(for: httpsURL, requestedAppBundleIdentifier: "com.apple.Safari", preference: .app("com.google.Chrome")),
            "com.google.Chrome"
        )
        XCTAssertNil(
            BrowserDetector.targetBundleIdentifier(for: customURL, requestedAppBundleIdentifier: nil, preference: .app("com.google.Chrome"))
        )
    }
}
