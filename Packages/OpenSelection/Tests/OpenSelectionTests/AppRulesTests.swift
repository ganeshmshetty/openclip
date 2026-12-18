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

    func testIsBrowser() {
        XCTAssertTrue(AppRules.isBrowser(bundleID: "com.apple.Safari"))
        XCTAssertTrue(AppRules.isBrowser(bundleID: "com.google.Chrome.canary"))
        XCTAssertTrue(AppRules.isBrowser(bundleID: "org.mozilla.firefox"))
        XCTAssertTrue(AppRules.isBrowser(bundleID: "company.thebrowser.Browser"))
        XCTAssertFalse(AppRules.isBrowser(bundleID: "com.apple.TextEdit"))
        XCTAssertFalse(AppRules.isBrowser(bundleID: nil))
        XCTAssertFalse(AppRules.isBrowser(bundleID: ""))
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
        XCTAssertNil(rule.allowsPaste)
        XCTAssertEqual(rule.capture, .automatic)
    }

    func testBuiltInCatalogProfiles() {
        let vmRule = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.parallels.desktop"))
        XCTAssertTrue(vmRule.isDisabled)

        let ghostty = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.mitchellh.ghostty"))
        XCTAssertFalse(ghostty.isDisabled)
        XCTAssertEqual(ghostty.allowsPaste, false)
        XCTAssertEqual(ghostty.capture, CapturePolicy(allowed: [.menuCopy], preferCopy: true))

        let terminal = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.apple.Terminal"))
        XCTAssertEqual(terminal.allowsPaste, false)
        XCTAssertEqual(terminal.capture, CapturePolicy(allowed: [.keyboardCopy], preferCopy: true))

        let vscode = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.microsoft.VSCode"))
        XCTAssertNil(vscode.allowsPaste)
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

        let unknown = AppRules.builtIn.rule(for: TargetApp(bundleID: "com.example.Unknown"))
        XCTAssertEqual(unknown, .default)
    }

    func testOverridingLayersOnTopOfBuiltInAndFallsThroughOnNil() {
        let rules = AppRules.builtIn.overriding { app in
            if app.bundleID == "com.apple.TextEdit" {
                return AppRule(capture: .automatic, allowsPaste: true, isDisabled: false)
            }
            return nil
        }

        let textEdit = rules.rule(for: TargetApp(bundleID: "com.apple.TextEdit"))
        XCTAssertEqual(textEdit.capture, .automatic)
        XCTAssertEqual(textEdit.allowsPaste, true)

        let ghostty = rules.rule(for: TargetApp(bundleID: "com.mitchellh.ghostty"))
        XCTAssertEqual(ghostty.allowsPaste, false)
    }

    func testCodableRoundTrips() throws {
        let rule = AppRule(
            capture: CapturePolicy(allowed: [.accessibility, .script], preferCopy: true),
            gate: .lenient,
            allowsPaste: false,
            isDisabled: true
        )
        let data = try JSONEncoder().encode(rule)
        let decoded = try JSONDecoder().decode(AppRule.self, from: data)
        XCTAssertEqual(decoded, rule)

        let block = BlockReason.copyEvidenceMissing
        let blockData = try JSONEncoder().encode(block)
        XCTAssertEqual(try JSONDecoder().decode(BlockReason.self, from: blockData), block)

        let failure = FailureReason.targetChanged
        let failureData = try JSONEncoder().encode(failure)
        XCTAssertEqual(try JSONDecoder().decode(FailureReason.self, from: failureData), failure)
    }
}
