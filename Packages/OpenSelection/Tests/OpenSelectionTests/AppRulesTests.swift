import Foundation
import OpenSelectionCore
import XCTest

final class AppRulesTests: XCTestCase {
    func testWildcardMatching() {
        XCTAssertTrue(AppRules.matches(pattern: "*", bundleID: "com.anything.app"))
        XCTAssertTrue(AppRules.matches(pattern: "com.apple.Safari", bundleID: "com.apple.Safari"))
        XCTAssertFalse(AppRules.matches(pattern: "com.apple.Safari", bundleID: "com.apple.Safari.Helper"))

        XCTAssertTrue(AppRules.matches(pattern: "com.google.Chrome.*", bundleID: "com.google.Chrome"))
        XCTAssertTrue(AppRules.matches(pattern: "com.google.Chrome.*", bundleID: "com.google.Chrome.canary"))
        XCTAssertFalse(AppRules.matches(pattern: "com.google.Chrome.*", bundleID: "com.google.ChromeOther"))

        XCTAssertTrue(AppRules.matches(pattern: "com.hnc.Discord*", bundleID: "com.hnc.Discord"))
        XCTAssertTrue(AppRules.matches(pattern: "com.hnc.Discord*", bundleID: "com.hnc.DiscordCanary"))
    }

    func testTargetAppPatternMatchingSupportsProcessAndPathScopes() {
        let cli = TargetApp(
            bundleID: nil,
            name: "Alacritty",
            executablePath: "/Applications/Alacritty.app/Contents/MacOS/Alacritty"
        )
        XCTAssertTrue(AppRules.matches(pattern: "process:alacritty", app: cli))
        XCTAssertTrue(AppRules.matches(pattern: "path:/applications/alacritty.app/*", app: cli))
        XCTAssertFalse(AppRules.matches(pattern: "com.example.App", app: cli))
        XCTAssertTrue(AppRules.matches(pattern: "*", app: cli))
    }

    func testMatchesKeepsWildcardAndCaseInsensitiveScopedBehavior() {
        XCTAssertTrue(AppRules.matches(pattern: "com.apple.Safari", bundleID: "com.apple.Safari"))
        XCTAssertFalse(AppRules.matches(pattern: "com.apple.Safari", bundleID: "com.apple.Safari.Helper"))
        XCTAssertTrue(AppRules.matches(pattern: "com.google.Chrome.*", bundleID: "com.google.Chrome"))
        XCTAssertTrue(AppRules.matches(pattern: "com.google.Chrome.*", bundleID: "com.google.Chrome.canary"))
        XCTAssertFalse(AppRules.matches(pattern: "com.google.Chrome.*", bundleID: "com.google.ChromeOther"))
        XCTAssertTrue(AppRules.matches(pattern: "com.hnc.Discord*", bundleID: "com.hnc.DiscordCanary"))
        XCTAssertFalse(AppRules.matches(pattern: "com.hnc.Discord*", bundleID: "com.hnc.Slack"))

        let bundled = TargetApp(
            bundleID: "com.example.App",
            name: "Example",
            executablePath: "/Applications/Alacritty.app/Contents/MacOS/Alacritty"
        )
        XCTAssertTrue(AppRules.matches(pattern: "process:ALACRITTY", app: bundled))
        XCTAssertTrue(AppRules.matches(pattern: "process:alacritty", app: bundled))
        XCTAssertTrue(AppRules.matches(pattern: "path:/applications/ALACRITTY.APP/*", app: bundled))
        XCTAssertFalse(AppRules.matches(pattern: "path:/applications/other.app/*", app: bundled))
        XCTAssertTrue(AppRules.matches(pattern: "com.example.App", app: bundled))

        let nameOnly = TargetApp(bundleID: nil, name: "Alacritty")
        XCTAssertTrue(AppRules.matches(pattern: "process:ALACRITTY", app: nameOnly))
        XCTAssertFalse(AppRules.matches(pattern: "path:/applications/alacritty.app/*", app: nameOnly))
        XCTAssertFalse(AppRules.matches(pattern: "com.example.App", app: nameOnly))
        XCTAssertTrue(AppRules.matches(pattern: "*", app: nameOnly))
    }

    func testBuiltInRuleUsesExactAndWildcardPartitionsConsistently() {
        XCTAssertTrue(AppRules.builtIn.rule(for: TargetApp(bundleID: "com.parallels.desktop")).isDisabled)
        XCTAssertTrue(AppRules.builtIn.rule(for: TargetApp(bundleID: "com.parallels.desktop.console")).isDisabled)
        XCTAssertEqual(
            AppRules.builtIn.rule(for: TargetApp(bundleID: "com.google.Chrome.canary")).capture,
            CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false)
        )
        XCTAssertEqual(
            AppRules.builtIn.rule(for: TargetApp(bundleID: "com.microsoft.Word")).capture,
            CapturePolicy(allowed: [.script, .accessibility, .keyboardCopy], preferCopy: false)
        )
        XCTAssertTrue(AppRules.builtIn.rule(for: TargetApp(bundleID: "com.utmapp.UTM")).isDisabled)
        XCTAssertEqual(AppRules.builtIn.rule(for: TargetApp(bundleID: "com.unknown.app")), .default)
        XCTAssertEqual(AppRules.builtIn.rule(for: TargetApp(name: "Alacritty")), .default)
    }

    func testIsBrowser() {
        XCTAssertTrue(AppCatalog.isBrowser(bundleID: "com.apple.Safari"))
        XCTAssertTrue(AppCatalog.isBrowser(bundleID: "com.google.Chrome.canary"))
        XCTAssertTrue(AppCatalog.isBrowser(bundleID: "org.mozilla.firefox"))
        XCTAssertTrue(AppCatalog.isBrowser(bundleID: "company.thebrowser.Browser"))
        XCTAssertFalse(AppCatalog.isBrowser(bundleID: "com.apple.TextEdit"))
        XCTAssertFalse(AppCatalog.isBrowser(bundleID: nil))
        XCTAssertFalse(AppCatalog.isBrowser(bundleID: ""))
        XCTAssertTrue(AppCatalog.isWebKitBrowser("com.apple.Safari"))
        XCTAssertTrue(AppCatalog.isWebKitBrowser("com.kagi.kagimacOS"))
        XCTAssertFalse(AppCatalog.isWebKitBrowser("com.google.Chrome"))
    }

    func testEngineForBundleURL() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("AppCatalogEngineTests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }

        let chromium = root.appendingPathComponent("Chromium.app")
        try fm.createDirectory(
            at: chromium.appendingPathComponent("Contents/Frameworks/Chromium Framework.framework/Versions/130.0.6723.58"),
            withIntermediateDirectories: true
        )
        XCTAssertEqual(AppCatalog.engine(forBundleURL: chromium), .chromium)

        let chromiumPlist = root.appendingPathComponent("ChromiumPlist.app")
        try fm.createDirectory(at: chromiumPlist.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: ["Chromium version": "130.0.0.0"],
            format: .xml,
            options: 0
        )
        try plistData.write(to: chromiumPlist.appendingPathComponent("Contents/Info.plist"))
        XCTAssertEqual(AppCatalog.engine(forBundleURL: chromiumPlist), .chromium)

        let electron = root.appendingPathComponent("Electron.app")
        try fm.createDirectory(
            at: electron.appendingPathComponent("Contents/Frameworks/Electron Framework.framework/Versions/A"),
            withIntermediateDirectories: true
        )
        XCTAssertEqual(AppCatalog.engine(forBundleURL: electron), .other)

        let gecko = root.appendingPathComponent("Gecko.app")
        try fm.createDirectory(at: gecko.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        try Data().write(to: gecko.appendingPathComponent("Contents/Resources/omni.ja"))
        XCTAssertEqual(AppCatalog.engine(forBundleURL: gecko), .gecko)

        let geckoXUL = root.appendingPathComponent("GeckoXUL.app")
        try fm.createDirectory(at: geckoXUL.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try Data().write(to: geckoXUL.appendingPathComponent("Contents/MacOS/XUL"))
        XCTAssertEqual(AppCatalog.engine(forBundleURL: geckoXUL), .gecko)
    }

    func testDefaultExcludedBundleIDs() {
        XCTAssertTrue(AppRules.defaultExcludedBundleIDs.contains("com.apple.dock"))
        XCTAssertTrue(AppRules.defaultExcludedBundleIDs.contains("com.apple.systemuiserver"))
        XCTAssertTrue(AppRules.defaultExcludedBundleIDs.contains("com.apple.CharacterPaletteIM"))
        XCTAssertTrue(AppRules.defaultExcludedBundleIDs.contains("com.1password.1password"))
        XCTAssertTrue(AppRules.defaultExcludedBundleIDs.contains("com.apple.keychainaccess"))
    }

    func testNoneReturnsDefaultRule() {
        let rule = AppRules.none.rule(for: TargetApp(bundleID: "com.parallels.desktop"))
        XCTAssertEqual(rule, .default)
        XCTAssertFalse(rule.isDisabled)
        XCTAssertEqual(rule.capture, .automatic)
    }

    func testBuiltInCatalogProfiles() {
        let vmRule = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.parallels.desktop"))
        XCTAssertTrue(vmRule.isDisabled)

        let ghostty = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.mitchellh.ghostty"))
        XCTAssertFalse(ghostty.isDisabled)
        XCTAssertEqual(AppCatalog.allowsPaste(for: TargetApp(bundleID: "com.mitchellh.ghostty")), false)
        XCTAssertEqual(ghostty.capture, CapturePolicy(allowed: [.menuCopy], preferCopy: true))

        let terminal = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.apple.Terminal"))
        XCTAssertEqual(AppCatalog.allowsPaste(for: TargetApp(bundleID: "com.apple.Terminal")), false)
        XCTAssertEqual(terminal.capture, CapturePolicy(allowed: [.keyboardCopy], preferCopy: true))

        let vscode = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.microsoft.VSCode"))
        XCTAssertNil(AppCatalog.allowsPaste(for: TargetApp(bundleID: "com.microsoft.VSCode")))
        XCTAssertEqual(vscode.capture, CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false))

        let pages = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.apple.iWork.Pages"))
        XCTAssertEqual(pages.capture, CapturePolicy(allowed: [.keyboardCopy], preferCopy: true))

        let textEdit = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.apple.TextEdit"))
        XCTAssertEqual(textEdit.capture, CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false))

        let finder = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.apple.finder"))
        XCTAssertEqual(finder.capture, .accessibilityOnly)

        let preview = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.apple.Preview"))
        XCTAssertEqual(preview.capture, CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false))

        let safari = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.apple.Safari"))
        XCTAssertEqual(safari.capture, CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false))

        let word = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.microsoft.Word"))
        XCTAssertTrue(word.capture.allowed.contains(.script))
        XCTAssertFalse(word.capture.preferCopy)

        let codex = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.openai.codex"))
        XCTAssertTrue(AppCatalog.isMultiProcess("com.openai.codex"))
        XCTAssertEqual(codex.capture, .automatic)

        let unknown = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.example.Unknown"))
        XCTAssertEqual(unknown, .default)
    }

    func testOverridingLayersOnTopOfBuiltInAndFallsThroughOnNil() {
        let rules = AppRules.builtIn.overriding { app in
            if app.bundleID == "com.apple.TextEdit" {
                return AppRule(capture: .automatic, isDisabled: false)
            }
            return nil
        }

        let textEdit = rules.rule(for: TargetApp(bundleID: "com.apple.TextEdit"))
        XCTAssertEqual(textEdit.capture, .automatic)
        XCTAssertFalse(textEdit.isDisabled)

        let ghostty = rules.rule(for: TargetApp(bundleID: "com.mitchellh.ghostty"))
        XCTAssertEqual(ghostty.capture, CapturePolicy(allowed: [.menuCopy], preferCopy: true))
    }

    func testCodableRoundTrips() throws {
        let rule = AppRule(
            capture: CapturePolicy(allowed: [.accessibility, .script], preferCopy: true),
            isDisabled: true
        )
        let data = try JSONEncoder().encode(rule)
        let decoded = try JSONDecoder().decode(AppRule.self, from: data)
        XCTAssertEqual(decoded, rule)

        let gate = SelectionGate.lenient
        let gateData = try JSONEncoder().encode(gate)
        XCTAssertEqual(try JSONDecoder().decode(SelectionGate.self, from: gateData), gate)

        let block = BlockReason.copyEvidenceMissing
        let blockData = try JSONEncoder().encode(block)
        XCTAssertEqual(try JSONDecoder().decode(BlockReason.self, from: blockData), block)

        let failure = FailureReason.targetChanged
        let failureData = try JSONEncoder().encode(failure)
        XCTAssertEqual(try JSONDecoder().decode(FailureReason.self, from: failureData), failure)
    }
}
