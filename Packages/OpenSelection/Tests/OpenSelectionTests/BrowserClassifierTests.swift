import Foundation
import XCTest
@testable import OpenSelection
@testable import OpenSelectionCore

final class BrowserClassifierTests: XCTestCase {
    private var temporaryRoots: [URL] = []

    override func tearDown() {
        for root in temporaryRoots {
            try? FileManager.default.removeItem(at: root)
        }
        temporaryRoots.removeAll()
        BrowserClassifier.resetCacheForTesting()
        super.tearDown()
    }

    private func makeBundle(identifier: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("browser-classifier-\(UUID().uuidString)", isDirectory: true)
        let app = root.appendingPathComponent("\(identifier).app", isDirectory: true)
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("Contents", isDirectory: true),
            withIntermediateDirectories: true
        )
        temporaryRoots.append(root)
        return app
    }

    private func writeInfoPlist(_ dictionary: [String: Any], to bundleURL: URL) throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: dictionary,
            format: .xml,
            options: 0
        )
        try data.write(to: bundleURL.appendingPathComponent("Contents/Info.plist"))
    }

    private func createDirectory(_ relativePath: String, in bundleURL: URL) throws {
        try FileManager.default.createDirectory(
            at: bundleURL.appendingPathComponent(relativePath, isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    private func createFile(_ relativePath: String, in bundleURL: URL) throws {
        let url = bundleURL.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data().write(to: url)
    }

    func testStructuralEngineDetection() throws {
        let chromium = try makeBundle(identifier: "com.example.phi-like")
        try createDirectory(
            "Contents/Frameworks/Phi Framework.framework/Versions/158.0.8127.136",
            in: chromium
        )
        XCTAssertEqual(BrowserClassifier.engine(forBundleURL: chromium), .chromium)

        let chromiumPlist = try makeBundle(identifier: "com.example.chromium-plist")
        try writeInfoPlist(["Chromium version": "158.0.8127.136"], to: chromiumPlist)
        XCTAssertEqual(BrowserClassifier.engine(forBundleURL: chromiumPlist), .chromium)

        let electron = try makeBundle(identifier: "com.example.electron")
        try createDirectory(
            "Contents/Frameworks/Electron Framework.framework/Versions/A",
            in: electron
        )
        try createFile("Contents/Resources/app.asar", in: electron)
        XCTAssertEqual(BrowserClassifier.engine(forBundleURL: electron), .other)
        XCTAssertEqual(ElectronAccessibilityEnabler.activationTarget(bundleURL: electron), .manual)

        let gecko = try makeBundle(identifier: "com.example.gecko")
        try createFile("Contents/Resources/omni.ja", in: gecko)
        XCTAssertEqual(BrowserClassifier.engine(forBundleURL: gecko), .gecko)

        let geckoXUL = try makeBundle(identifier: "com.example.gecko-xul")
        try createFile("Contents/MacOS/XUL", in: geckoXUL)
        XCTAssertEqual(BrowserClassifier.engine(forBundleURL: geckoXUL), .gecko)

        XCTAssertEqual(BrowserClassifier.engine(forBundleIdentifier: "com.apple.Safari"), .webKit)
        XCTAssertEqual(BrowserClassifier.engine(forBundleIdentifier: "com.google.Chrome"), .chromium)
        XCTAssertEqual(BrowserClassifier.engine(forBundleIdentifier: "org.mozilla.firefox"), .gecko)
    }

    func testChromiumBrowserLayoutRequestsEnhancedUserInterface() throws {
        let phi = try makeBundle(identifier: "com.example.phi-like")
        try createDirectory(
            "Contents/Frameworks/Phi Framework.framework/Versions/158.0.8127.136",
            in: phi
        )
        XCTAssertEqual(
            ElectronAccessibilityEnabler.activationTarget(bundleURL: phi),
            .enhanced,
            "Custom-framework Chromium browsers need AXEnhancedUserInterface"
        )

        let native = try makeBundle(identifier: "com.example.native")
        try createDirectory("Contents/Frameworks/Sparkle.framework/Versions/B", in: native)
        XCTAssertNil(ElectronAccessibilityEnabler.activationTarget(bundleURL: native))
    }

    func testCapabilityClassificationRequiresHTTPSAndHTMLViewer() throws {
        let bundle = try makeBundle(identifier: "com.example.phi-like")
        let identity = BrowserClassifier.classify(
            bundleIdentifier: "com.example.phi-like",
            bundleURL: bundle,
            capabilities: BrowserCapabilities(
                htmlViewerBundleIDs: ["com.example.phi-like"],
                httpsHandlerBundleIDs: ["com.example.phi-like"]
            )
        )
        XCTAssertEqual(identity?.engine, .other)
        XCTAssertEqual(identity?.bundleIdentifier, "com.example.phi-like")

        XCTAssertNil(BrowserClassifier.classify(
            bundleIdentifier: "com.example.phi-like",
            bundleURL: bundle,
            capabilities: BrowserCapabilities(
                htmlViewerBundleIDs: ["com.example.phi-like"],
                httpsHandlerBundleIDs: []
            )
        ))
        XCTAssertNil(BrowserClassifier.classify(
            bundleIdentifier: "com.example.phi-like",
            bundleURL: bundle,
            capabilities: BrowserCapabilities(
                htmlViewerBundleIDs: [],
                httpsHandlerBundleIDs: ["com.example.phi-like"]
            )
        ))
    }

    func testMixedCaseBundleIdentifierMatchesLaunchServicesSets() throws {
        let bundle = try makeBundle(identifier: "com.example.MixedCase")
        let identity = BrowserClassifier.classify(
            bundleIdentifier: "com.example.MixedCase",
            bundleURL: bundle,
            capabilities: BrowserCapabilities(
                htmlViewerBundleIDs: ["com.example.MixedCase"],
                httpsHandlerBundleIDs: ["com.example.MixedCase"]
            )
        )
        XCTAssertEqual(identity?.bundleIdentifier, "com.example.MixedCase")
    }

    func testCapabilityClassificationUsesBrowsingWebActivityFallback() throws {
        let bundle = try makeBundle(identifier: "com.example.forgot-html")
        try writeInfoPlist(
            ["NSUserActivityTypes": ["NSUserActivityTypeBrowsingWeb"]],
            to: bundle
        )
        let identity = BrowserClassifier.classify(
            bundleIdentifier: "com.example.forgot-html",
            bundleURL: bundle,
            capabilities: BrowserCapabilities(
                htmlViewerBundleIDs: [],
                httpsHandlerBundleIDs: ["com.example.forgot-html"]
            )
        )
        XCTAssertNotNil(identity)

        XCTAssertNil(BrowserClassifier.classify(
            bundleIdentifier: "com.example.forgot-html",
            bundleURL: bundle,
            capabilities: BrowserCapabilities(
                htmlViewerBundleIDs: [],
                httpsHandlerBundleIDs: []
            )
        ))
    }

    func testInstalledProbeFeedsDynamicClassification() throws {
        let bundleID = "com.example.probed"
        let bundle = try makeBundle(identifier: bundleID)
        try writeInfoPlist(["Chromium version": "158.0.8127.136"], to: bundle)
        BrowserClassifier.installProbe { identifier in
            guard identifier == bundleID else { return nil }
            return BrowserProbeResult(
                bundleURL: bundle,
                capabilities: BrowserCapabilities(
                    htmlViewerBundleIDs: [bundleID],
                    httpsHandlerBundleIDs: [bundleID]
                )
            )
        }

        XCTAssertEqual(BrowserClassifier.identity(forBundleIdentifier: bundleID)?.engine, .chromium)
        XCTAssertTrue(AppCatalog.isBrowser(bundleID: bundleID))
        XCTAssertTrue(AppCatalog.isMultiProcess(bundleID))
        XCTAssertFalse(AppCatalog.isWebKitBrowser(bundleID))
    }

    func testKnownNonBrowsersAreNeverClassifiedAsBrowsers() throws {
        let terminal = try makeBundle(identifier: "com.googlecode.iterm2")
        XCTAssertNil(BrowserClassifier.classify(
            bundleIdentifier: "com.googlecode.iterm2",
            bundleURL: terminal,
            capabilities: BrowserCapabilities(
                htmlViewerBundleIDs: ["com.googlecode.iterm2"],
                httpsHandlerBundleIDs: ["com.googlecode.iterm2"]
            )
        ))
    }

    func testDynamicBrowserClassificationFeedsAppRules() throws {
        let bundleID = "com.example.dynamicbrowser"
        BrowserClassifier.setCachedIdentityForTesting(
            BrowserIdentity(bundleIdentifier: bundleID, engine: .chromium),
            for: bundleID
        )
        defer { BrowserClassifier.removeCachedIdentityForTesting(bundleID) }

        XCTAssertTrue(AppCatalog.isBrowser(bundleID: bundleID))
        XCTAssertTrue(AppCatalog.isMultiProcess(bundleID))
        XCTAssertFalse(AppCatalog.isWebKitBrowser(bundleID))
        XCTAssertEqual(
            AppRules.builtIn.rule(for: TargetApp(bundleID: bundleID)).capture,
            CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false)
        )
    }
}
