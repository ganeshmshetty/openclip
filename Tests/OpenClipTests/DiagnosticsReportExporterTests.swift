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
}
