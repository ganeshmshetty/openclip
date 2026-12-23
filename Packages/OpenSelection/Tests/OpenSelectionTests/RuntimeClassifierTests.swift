import Foundation
import XCTest
@testable import OpenSelectionCore

final class RuntimeClassifierTests: XCTestCase {
    private var temporaryRoots: [URL] = []

    override func tearDown() {
        for root in temporaryRoots {
            try? FileManager.default.removeItem(at: root)
        }
        temporaryRoots.removeAll()
        RuntimeClassifier.resetCacheForTesting()
        super.tearDown()
    }

    private func makeBundle(identifier: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("runtime-classifier-\(UUID().uuidString)", isDirectory: true)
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

    func testDetectsRuntimeFamiliesFromBundleStructure() throws {
        let electronPlist = try makeBundle(identifier: "com.example.electron-plist")
        try writeInfoPlist(
            ["ElectronAsarIntegrity": ["Resources/default_app.asar": [:]]],
            to: electronPlist
        )
        XCTAssertEqual(RuntimeClassifier.family(forBundleURL: electronPlist), .electron)

        let electronResources = try makeBundle(identifier: "com.example.electron-resources")
        try createFile("Contents/Resources/app/package.json", in: electronResources)
        XCTAssertEqual(RuntimeClassifier.family(forBundleURL: electronResources), .electron)

        let bareResourcesApp = try makeBundle(identifier: "com.example.bare-resources-app")
        try createDirectory("Contents/Resources/app", in: bareResourcesApp)
        XCTAssertEqual(RuntimeClassifier.family(forBundleURL: bareResourcesApp), .other)

        let chromium = try makeBundle(identifier: "com.example.chromium")
        try createDirectory(
            "Contents/Frameworks/Phi Framework.framework/Versions/158.0.8127.136",
            in: chromium
        )
        XCTAssertEqual(RuntimeClassifier.family(forBundleURL: chromium), .chromium)

        let gecko = try makeBundle(identifier: "com.example.gecko")
        try createFile("Contents/Resources/omni.ja", in: gecko)
        XCTAssertEqual(RuntimeClassifier.family(forBundleURL: gecko), .gecko)

        let qt = try makeBundle(identifier: "com.example.qt")
        try createDirectory("Contents/Frameworks/QtCore.framework/Versions/5", in: qt)
        XCTAssertEqual(RuntimeClassifier.family(forBundleURL: qt), .qt)

        let flutter = try makeBundle(identifier: "com.example.flutter")
        try createDirectory("Contents/Frameworks/FlutterMacOS.framework/Versions/A", in: flutter)
        XCTAssertEqual(RuntimeClassifier.family(forBundleURL: flutter), .flutter)

        let native = try makeBundle(identifier: "com.example.native")
        try createDirectory("Contents/Frameworks/Sparkle.framework/Versions/B", in: native)
        XCTAssertEqual(RuntimeClassifier.family(forBundleURL: native), .other)
    }

    func testInstalledBundleStructureOverridesStaleHints() throws {
        let staleApp = try makeBundle(identifier: "com.hnc.Discord")
        RuntimeClassifier.installBundleResolver { identifier in
            identifier == "com.hnc.Discord" ? staleApp : nil
        }
        XCTAssertEqual(RuntimeClassifier.family(forBundleIdentifier: "com.hnc.Discord"), .other)
    }

    func testFallbackHintsPreserveOfflineElectronClassification() {
        XCTAssertEqual(RuntimeClassifier.family(forBundleIdentifier: "com.microsoft.VSCode"), .electron)
        XCTAssertEqual(RuntimeClassifier.family(forBundleIdentifier: "com.example.unknown"), .other)
        XCTAssertFalse(RuntimeClassifier.isMultiProcess(bundleIdentifier: "com.example.unknown"))
        XCTAssertTrue(RuntimeClassifier.isMultiProcess(bundleIdentifier: "com.microsoft.VSCode"))
        XCTAssertTrue(RuntimeClassifier.isMultiProcess(bundleIdentifier: "com.apple.Safari"))
    }

    func testPolicyDecouplingKeepsSensitivePoliciesExplicit() throws {
        let electron = try makeBundle(identifier: "com.example.electron-fixture")
        try writeInfoPlist(
            ["ElectronAsarIntegrity": ["Resources/default_app.asar": [:]]],
            to: electron
        )
        let staleApp = try makeBundle(identifier: "com.example.stale-fixture")
        RuntimeClassifier.installBundleResolver { identifier in
            switch identifier {
            case "com.1password.1password", "com.example.new-electron": electron
            case "com.microsoft.teams2": staleApp
            default: nil
            }
        }

        let onePassword = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.1password.1password"))
        XCTAssertEqual(RuntimeClassifier.family(forBundleIdentifier: "com.1password.1password"), .electron)
        XCTAssertEqual(
            onePassword.capture,
            CapturePolicy(allowed: [.keyboardCopy], preferCopy: true),
            "an explicit prefer-copy entry must win over dynamic Electron detection"
        )

        let newElectron = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.example.new-electron"))
        XCTAssertEqual(
            newElectron.capture,
            CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false)
        )
        XCTAssertTrue(RuntimeClassifier.isMultiProcess(bundleIdentifier: "com.example.new-electron"))

        let staleTeams = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.microsoft.teams2"))
        XCTAssertEqual(
            staleTeams.capture,
            .automatic,
            "an installed app without Electron markers is no longer forced into the Electron policy"
        )

        XCTAssertEqual(
            AppRules.builtIn.rule(for: TargetApp(bundleID: "com.apple.Terminal")).capture,
            CapturePolicy(allowed: [.keyboardCopy], preferCopy: true)
        )
        XCTAssertEqual(
            AppRules.builtIn.rule(for: TargetApp(bundleID: "com.microsoft.Word")).capture,
            CapturePolicy(allowed: [.script, .accessibility, .keyboardCopy], preferCopy: false)
        )
    }
}
