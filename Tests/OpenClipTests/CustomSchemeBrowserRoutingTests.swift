import XCTest
@testable import Core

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

    func testBraveOriginIsRecognizedAsBrowser() {
        XCTAssertTrue(BrowserDetector.isBrowser(bundleIdentifier: "com.brave.Browser.origin"))
        XCTAssertTrue(BrowserDetector.isBrowser(bundleIdentifier: "com.brave.Browser.origin.beta"))
        XCTAssertEqual(BrowserDetector.browserToOpen(URL(string: "https://example.com")!, sourceBundleIdentifier: "com.brave.Browser.origin"), "com.brave.Browser.origin")
    }

    func testCraIsRecognizedAsBrowser() {
        XCTAssertTrue(BrowserDetector.isBrowser(bundleIdentifier: "dk.kildahl.cra"))
        XCTAssertTrue(BrowserDetector.isBrowser(bundleIdentifier: "dk.kildahl.cra.dev"))
        XCTAssertFalse(BrowserDetector.isBrowser(bundleIdentifier: "dk.kildahl.crashreporter"))
        XCTAssertEqual(BrowserDetector.browserToOpen(URL(string: "https://example.com")!, sourceBundleIdentifier: "dk.kildahl.cra"), "dk.kildahl.cra")
        XCTAssertNil(BrowserDetector.browserToOpen(URL(string: "scratchpad:append?text=hi")!, sourceBundleIdentifier: "dk.kildahl.cra"))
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
