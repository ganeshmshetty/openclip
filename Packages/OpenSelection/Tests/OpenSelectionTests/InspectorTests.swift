// InspectorTests.swift
// OpenSelectionTests
//
import ApplicationServices
import Foundation
@testable import OpenSelectionDiagnostics
import XCTest

final class InspectorTests: XCTestCase {

    func testDiagnoseProducesValidDiagnosticsStructure() async {
        let options = InspectionOptions(
            depth: 5,
            nodeBudget: 50,
            deadlineSeconds: 2.0,
            allowIntrusiveProbes: false
        )

        let diagnostics = await SelectionInspector.diagnose(target: .frontmost, options: options)

        XCTAssertEqual(diagnostics.schemaVersion, TargetDiagnostics.currentSchemaVersion)
        XCTAssertFalse(diagnostics.system.osVersion.isEmpty)
        XCTAssertEqual(diagnostics.strategyPreflight.count, 5)

        let strategies = Set(diagnostics.strategyPreflight.map(\.strategy))
        XCTAssertTrue(strategies.contains(.axTextControl))
        XCTAssertTrue(strategies.contains(.axWebArea))
        XCTAssertTrue(strategies.contains(.officeScript))
        XCTAssertTrue(strategies.contains(.menuCopy))
        XCTAssertTrue(strategies.contains(.keyboardCopy))
    }

    func testDiagnoseWithZeroDeadlineCompletesPromptly() async {
        let start = ContinuousClock.now
        let options = InspectionOptions(
            depth: 5,
            nodeBudget: 50,
            deadlineSeconds: 0,
            allowIntrusiveProbes: false
        )

        let diagnostics = await SelectionInspector.diagnose(target: .frontmost, options: options)
        let elapsed = ContinuousClock.now - start

        XCTAssertLessThan(elapsed, .seconds(1))
        XCTAssertTrue(diagnostics.focusChain.isEmpty)
        XCTAssertTrue(diagnostics.subtree.isEmpty)
    }

    func testRenderJSONAndDecodeRoundtrip() throws {
        let systemInfo = SystemInfo(
            osVersion: "macOS 15.0",
            architecture: .arm64,
            isAXTrusted: true,
            hostBundleID: "com.test.host"
        )
        let targetSnapshot = TargetSnapshot(
            pid: 1234,
            bundleID: "com.apple.TextEdit",
            architecture: .arm64,
            isRosettaTranslated: false,
            framework: .native,
            cursor: .iBeam
        )
        let element = ElementSnapshot(
            role: "AXTextField",
            subrole: nil,
            enabled: true,
            focused: true,
            supportedAttributes: ["AXRole", "AXValue", "custom(2)"],
            actions: ["AXPress"],
            selectedText: .presence(.nonEmpty),
            selectedRange: .presence(.nonEmpty),
            childrenCount: 0
        )
        let preflights = [
            StrategyPreflight(strategy: .axTextControl, viable: true, reason: "Text control ready"),
            StrategyPreflight(strategy: .keyboardCopy, viable: true, reason: "Evidence satisfied")
        ]
        let menuProbe = MenuCopyProbe(
            editMenuFound: true,
            copyItemPresent: true,
            copyItemEnabled: true,
            shortcutMatchesCommandC: true
        )

        let diagnostics = TargetDiagnostics(
            system: systemInfo,
            target: targetSnapshot,
            accessibility: AXCapabilities(
                isManualAccessibilitySettable: false,
                isManualAccessibilityEnabled: false,
                isEnhancedUserInterfaceSettable: true,
                isEnhancedUserInterfaceEnabled: false
            ),
            focusChain: [element],
            strategyPreflight: preflights,
            menuCopy: menuProbe,
            liveRun: nil
        )

        let jsonData = diagnostics.renderJSON(pretty: true)
        XCTAssertFalse(jsonData.isEmpty)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(TargetDiagnostics.self, from: jsonData)

        XCTAssertEqual(decoded.schemaVersion, diagnostics.schemaVersion)
        XCTAssertEqual(decoded.system, diagnostics.system)
        XCTAssertEqual(decoded.target, diagnostics.target)
        XCTAssertEqual(decoded.focusChain, diagnostics.focusChain)
        XCTAssertEqual(decoded.strategyPreflight, diagnostics.strategyPreflight)
        XCTAssertEqual(decoded.menuCopy, diagnostics.menuCopy)
    }

    func testRenderTextContainsExpectedSectionHeaders() {
        let systemInfo = SystemInfo(
            osVersion: "macOS 15.0",
            architecture: .arm64,
            isAXTrusted: true,
            hostBundleID: "com.test.host"
        )
        let targetSnapshot = TargetSnapshot(
            pid: 4321,
            bundleID: "com.apple.Safari",
            architecture: .arm64,
            isRosettaTranslated: false,
            framework: .webkit,
            cursor: .iBeam
        )

        let diagnostics = TargetDiagnostics(
            system: systemInfo,
            target: targetSnapshot,
            focusChain: [ElementSnapshot(role: "AXWebArea", supportedAttributes: ["AXRole"])],
            strategyPreflight: [StrategyPreflight(strategy: .axWebArea, viable: true, reason: "WebArea present")]
        )

        let text = diagnostics.renderText()
        XCTAssertTrue(text.contains("=== OpenSelection Target Diagnostics ==="))
        XCTAssertTrue(text.contains("--- System ---"))
        XCTAssertTrue(text.contains("--- Target Application ---"))
        XCTAssertTrue(text.contains("--- Strategy Preflights ---"))
        XCTAssertTrue(text.contains("PID: 4321"))
        XCTAssertTrue(text.contains("Bundle ID: com.apple.Safari"))
        XCTAssertTrue(text.contains("ax-web-area"))
    }
    func testFrameworkFingerprintsUseEngineAndRuntimeFamily() {
        XCTAssertEqual(SelectionInspector.frameworkFingerprint(for: "com.apple.Safari"), .webkit)
        XCTAssertEqual(SelectionInspector.frameworkFingerprint(for: "com.google.Chrome"), .chromium)
        XCTAssertEqual(SelectionInspector.frameworkFingerprint(for: "org.mozilla.firefox"), .gecko)
        XCTAssertEqual(SelectionInspector.frameworkFingerprint(for: "com.microsoft.VSCode"), .electron)
        XCTAssertEqual(SelectionInspector.frameworkFingerprint(for: "com.microsoft.Word"), .office)
        XCTAssertEqual(SelectionInspector.frameworkFingerprint(for: "com.apple.Terminal"), .terminal)
        XCTAssertEqual(SelectionInspector.frameworkFingerprint(for: "com.example.Unknown"), .native)
    }

    func testOfflineAppInspectionReportsFrameworkWithoutRunningApp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Example.app")
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("Contents/Frameworks/Example Framework.framework/Versions/158.0.8127.136"),
            withIntermediateDirectories: true
        )
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.example.offline-browser"],
            format: .xml,
            options: 0
        )
        try plistData.write(to: app.appendingPathComponent("Contents/Info.plist"))

        let diagnostics = await SelectionInspector.diagnose(
            target: .appBundle(app),
            options: InspectionOptions(depth: 1, nodeBudget: 1, deadlineSeconds: 0.1)
        )
        XCTAssertEqual(diagnostics.target.bundleID, "com.example.offline-browser")
        XCTAssertEqual(diagnostics.target.framework, .chromium)
        XCTAssertEqual(diagnostics.target.pid, 0)
        XCTAssertEqual(diagnostics.target.architecture, .unknown)
        XCTAssertNil(diagnostics.liveRun)

        let native = root.appendingPathComponent("Native.app")
        try FileManager.default.createDirectory(
            at: native.appendingPathComponent("Contents/Frameworks/Sparkle.framework/Versions/B"),
            withIntermediateDirectories: true
        )
        try plistData.write(to: native.appendingPathComponent("Contents/Info.plist"))
        XCTAssertEqual(
            SelectionInspector.frameworkFingerprint(
                for: "com.example.offline-browser",
                bundleURL: native
            ),
            .native
        )

        let noID = root.appendingPathComponent("NoID.app")
        try FileManager.default.createDirectory(
            at: noID.appendingPathComponent("Contents/Frameworks/NoID Framework.framework/Versions/158.0.8127.136"),
            withIntermediateDirectories: true
        )
        let noIDDiagnostics = await SelectionInspector.diagnose(
            target: .appBundle(noID),
            options: InspectionOptions(depth: 1, nodeBudget: 1, deadlineSeconds: 0.1)
        )
        XCTAssertNil(noIDDiagnostics.target.bundleID)
        XCTAssertEqual(noIDDiagnostics.target.framework, .chromium)

        let electronBrowser = root.appendingPathComponent("ElectronBrowser.app")
        try FileManager.default.createDirectory(
            at: electronBrowser.appendingPathComponent("Contents/Frameworks/Electron Framework.framework/Versions/A"),
            withIntermediateDirectories: true
        )
        try plistData.write(to: electronBrowser.appendingPathComponent("Contents/Info.plist"))
        XCTAssertEqual(
            SelectionInspector.frameworkFingerprint(
                for: "com.example.offline-browser",
                bundleURL: electronBrowser
            ),
            .electron,
            "the requested bundle's runtime markers must win over browser identity"
        )
    }
}
