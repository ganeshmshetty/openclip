import XCTest
import Core
@testable import OpenClip

@MainActor
final class DiagnosticsReportExporterTests: XCTestCase {
    func testBuildReportIncludesSystemPermissionsSettingsRulesAndLast150LogLines() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenClipDiagnosticsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rulesURL = tempDir.appendingPathComponent("rules.json")
        let rulesPayload = #"[{"bundleIdentifiers":["com.example.app"],"hotkeyOnly":true}]"#
        try rulesPayload.write(to: rulesURL, atomically: true, encoding: .utf8)

        let logURL = tempDir.appendingPathComponent("openclip.log")
        let logLines = (1...200).map { "2026-12-23 12:00:00.000 info selection line-\($0)" }
        try (logLines.joined(separator: "\n") + "\n").write(to: logURL, atomically: true, encoding: .utf8)

        let store = MemorySettingsStore()
        store.set(.isAppEnabled, value: true)

        let report = DiagnosticsReportExporter.buildReport(
            appVersion: "OpenClip 1.13.0 (30)",
            macOSVersion: "Version 27.3 (Build 26D1)",
            permissions: .init(
                isAccessibilityGranted: true,
                accessibilityScope: .scoped,
                isScreenRecordingGranted: false,
                isPasteboardAccessDenied: true
            ),
            settingsStore: store,
            settingsKeys: [SettingKey.isAppEnabled.erased],
            rulesFileURL: rulesURL,
            logFileURL: logURL,
            now: Date(timeIntervalSince1970: 1_766_491_200)
        )

        XCTAssertTrue(report.contains("App: OpenClip 1.13.0 (30)"))
        XCTAssertTrue(report.contains("macOS: Version 27.3 (Build 26D1)"))
        XCTAssertTrue(report.contains("Accessibility Granted: true"))
        XCTAssertTrue(report.contains("Accessibility Scope: scoped"))
        XCTAssertTrue(report.contains("Screen Recording Granted: false"))
        XCTAssertTrue(report.contains("Pasteboard Access Denied: true"))
        XCTAssertTrue(report.contains(#""isAppEnabled" : "{\"value\":true}""#))
        XCTAssertTrue(report.contains(rulesPayload))
        XCTAssertFalse(report.contains("line-50\n"), "Only the last 150 lines should be included")
        XCTAssertTrue(report.contains("line-51\n"))
        XCTAssertTrue(report.contains("line-200"))
    }

    func testBuildReportHandlesMissingRulesAndLogFiles() {
        let missingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenClipMissing-\(UUID().uuidString)", isDirectory: true)
        let report = DiagnosticsReportExporter.buildReport(
            appVersion: "OpenClip 1.13.0 (30)",
            macOSVersion: "Version 27.3",
            permissions: .init(
                isAccessibilityGranted: false,
                accessibilityScope: .none,
                isScreenRecordingGranted: false,
                isPasteboardAccessDenied: false
            ),
            settingsStore: MemorySettingsStore(),
            settingsKeys: [],
            rulesFileURL: missingDir.appendingPathComponent("rules.json"),
            logFileURL: missingDir.appendingPathComponent("openclip.log")
        )

        XCTAssertTrue(report.contains("(not present)"))
        XCTAssertTrue(report.contains("(no log file found)"))
        XCTAssertTrue(report.contains("Accessibility Scope: none"))
    }

    func testBuildReportExcludesSensitiveCommandURLAndUserContentSettings() {
        let store = MemorySettingsStore()
        store.set(.isAppEnabled, value: true)
        store.set(.aiActiveProvider, value: "cli")
        store.set(.aiCLICustomCommand, value: "my-cli --token SECRET_CMD_TOKEN")
        store.set(.aiCLICustomAuthCommand, value: "echo SECRET_AUTH_TOKEN")
        store.set(.aiCloudCustomURL, value: "https://example.com/v1?key=SECRET_URL_KEY")
        store.set(.aiCloudCustomURLs, value: ["custom": "https://example.com?token=SECRET_URLS_TOKEN"])
        store.set(.aiLocalURL, value: "http://user:SECRET_LOCAL_PASS@localhost:11434")
        store.set(.aiCustomSystemPrompt, value: "SECRET_SYSTEM_PROMPT")
        store.set(.aiActionPresetsJSON, value: #"{"a":"SECRET_PRESET_DATA"}"#)
        store.set(.customActions, value: Data("SECRET_CUSTOM_ACTION_SCRIPT".utf8))

        let report = DiagnosticsReportExporter.buildReport(
            appVersion: "OpenClip 1.13.0 (30)",
            macOSVersion: "Version 27.3",
            permissions: .init(
                isAccessibilityGranted: true,
                accessibilityScope: .full,
                isScreenRecordingGranted: false,
                isPasteboardAccessDenied: false
            ),
            settingsStore: store,
            settingsKeys: SettingsCatalog.all(),
            rulesFileURL: FileManager.default.temporaryDirectory.appendingPathComponent("missing-rules-\(UUID().uuidString).json"),
            logFileURL: FileManager.default.temporaryDirectory.appendingPathComponent("missing-log-\(UUID().uuidString).log")
        )

        XCTAssertTrue(report.contains(#""isAppEnabled" : "{\"value\":true}""#))
        XCTAssertTrue(report.contains(#""aiActiveProvider" : "{\"value\":\"cli\"}""#))
        for secret in [
            "SECRET_CMD_TOKEN",
            "SECRET_AUTH_TOKEN",
            "SECRET_URL_KEY",
            "SECRET_URLS_TOKEN",
            "SECRET_LOCAL_PASS",
            "SECRET_SYSTEM_PROMPT",
            "SECRET_PRESET_DATA",
            "SECRET_CUSTOM_ACTION_SCRIPT",
            "aiCLICustomCommand",
            "aiCLICustomAuthCommand",
            "aiCloudCustomURL",
            "aiCloudCustomURLs",
            "aiLocalURL",
            "aiCustomSystemPrompt",
            "aiActionPresetsJSON",
            "customActions"
        ] {
            XCTAssertFalse(report.contains(secret), "Diagnostic report must omit \(secret)")
        }
    }
}
