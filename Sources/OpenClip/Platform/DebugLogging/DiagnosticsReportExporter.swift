// DiagnosticsReportExporter.swift
// OpenClip
//
// Builds a local-only, secret-free diagnostic report (openclip-debug.txt) for troubleshooting.

import AppKit
import Core
import Foundation
import UniformTypeIdentifiers

@MainActor
public enum DiagnosticsReportExporter {
    public struct PermissionState: Sendable, Equatable {
        public let isAccessibilityGranted: Bool
        public let accessibilityScope: PermissionManager.AccessibilityGrantScope
        public let isScreenRecordingGranted: Bool
        public let isPasteboardAccessDenied: Bool

        public init(
            isAccessibilityGranted: Bool,
            accessibilityScope: PermissionManager.AccessibilityGrantScope,
            isScreenRecordingGranted: Bool,
            isPasteboardAccessDenied: Bool
        ) {
            self.isAccessibilityGranted = isAccessibilityGranted
            self.accessibilityScope = accessibilityScope
            self.isScreenRecordingGranted = isScreenRecordingGranted
            self.isPasteboardAccessDenied = isPasteboardAccessDenied
        }
    }

    public static let defaultLogLineLimit = 150
    public static let defaultFileName = "openclip-debug.txt"

    /// Explicit allowlist of diagnostic-safe setting keys. Omits user-written commands, custom URLs,
    /// prompts, scripts, snippets, and paths that may carry credentials or private content.
    public static let allowedSettingKeyNames: Set<String> = [
        SettingKey.isAppEnabled.name,
        SettingKey.isAIEnabled.name,
        SettingKey.isMouseHoldEnabled.name,
        SettingKey.hasCompletedOnboarding.name,
        SettingKey.startAtLogin.name,
        SettingKey.showMenuBarIcon.name,
        SettingKey.showSearchAllActions.name,
        SettingKey.captureTextAutoCopy.name,
        SettingKey.completionCopyToClipboard.name,
        SettingKey.completionOnlyMisspelled.name,
        SettingKey.completionDisplayMode.name,
        SettingKey.playActionSound.name,
        SettingKey.actionSoundName.name,
        SettingKey.automaticallyChecksForUpdates.name,
        SettingKey.automaticallyDownloadsUpdates.name,
        SettingKey.notifyOnUpdate.name,
        SettingKey.updateChannel.name,
        SettingKey.popupPageSize.name,
        SettingKey.popupBarWidth.name,
        SettingKey.popupScale.name,
        SettingKey.popupTheme.name,
        SettingKey.popupAlignment.name,
        SettingKey.popupVerticalPosition.name,
        SettingKey.mouseHoldDuration.name,
        SettingKey.doubleTapModifier.name,
        SettingKey.pauseUntilTimestamp.name,
        SettingKey.lastRunVersion.name,
        SettingKey.lastRunBuild.name,
        SettingKey.calendarProvider.name,
        SettingKey.linkBrowser.name,
        SettingKey.contextualActionsEnabled.name,
        SettingKey.contextualPillPosition.name,
        SettingKey.actionOrder.name,
        SettingKey.disabledActionIDs.name,
        SettingKey.disabledPackages.name,
        SettingKey.disabledContextualActionIDs.name,
        SettingKey.aiActiveProvider.name,
        SettingKey.aiCloudService.name,
        SettingKey.aiCloudModel.name,
        SettingKey.aiLocalPreset.name,
        SettingKey.aiLocalModel.name,
        SettingKey.aiCLIPreset.name,
        SettingKey.aiCLIModel.name
    ]

    public static func diagnosticsSettingsKeys(from keys: [AnySettingKey]) -> [AnySettingKey] {
        keys.filter { allowedSettingKeyNames.contains($0.name) }
    }

    /// Assembles a plain-text diagnostic report without secrets or clipboard contents.
    public static func buildReport(
        appVersion: String,
        macOSVersion: String,
        permissions: PermissionState,
        settingsStore: SettingsStore,
        settingsKeys: [AnySettingKey],
        rulesFileURL: URL = Constants.rulesFileURL,
        logFileURL: URL = RotatingFileLogSink.defaultLogDirectory.appendingPathComponent("openclip.log"),
        logLineLimit: Int = defaultLogLineLimit,
        now: Date = Date()
    ) -> String {
        let formatter = ISO8601DateFormatter()
        let timestamp = formatter.string(from: now)

        let snapshot = SettingsSnapshotter.capture(
            store: settingsStore,
            keys: diagnosticsSettingsKeys(from: settingsKeys),
            appVersion: appVersion,
            now: now
        )
        let settingsJSON: String
        if let data = try? snapshot.encoded(), let text = String(data: data, encoding: .utf8) {
            settingsJSON = text
        } else {
            settingsJSON = "(failed to encode settings snapshot)"
        }

        let rulesJSON = readTextFile(at: rulesFileURL, missingPlaceholder: "(not present)")
        let logTail = readLastLines(of: logFileURL, limit: logLineLimit)

        return """
        OpenClip Diagnostics Report
        Generated: \(timestamp)
        Note: Includes app bundle identifiers and pasteboard type UTIs from recent logs. Credentials, selected text, and clipboard contents are omitted.

        === System ===
        App: \(appVersion)
        macOS: \(macOSVersion)

        === Permissions ===
        Accessibility Granted: \(permissions.isAccessibilityGranted)
        Accessibility Scope: \(permissions.accessibilityScope.rawValue)
        Screen Recording Granted: \(permissions.isScreenRecordingGranted)
        Pasteboard Access Denied: \(permissions.isPasteboardAccessDenied)

        === Settings Snapshot ===
        \(settingsJSON)

        === Rules (\(rulesFileURL.path)) ===
        \(rulesJSON)

        === Recent Log (last \(logLineLimit) lines of \(logFileURL.path)) ===
        \(logTail)
        """
    }

    /// Prompts the user to save `openclip-debug.txt` (defaulting to Desktop) and reveals it in Finder.
    @discardableResult
    public static func presentSavePanelAndExport(
        onError: (@MainActor (Error) -> Void)? = nil
    ) -> URL? {
        RotatingFileLogSink.shared?.flush()
        let permissionManager = PermissionManager.shared
        permissionManager.checkStatus()

        let permissions = PermissionState(
            isAccessibilityGranted: permissionManager.isAccessibilityGranted,
            accessibilityScope: permissionManager.accessibilityGrantScope,
            isScreenRecordingGranted: permissionManager.isScreenRecordingGranted,
            isPasteboardAccessDenied: permissionManager.isPasteboardAccessDenied
        )
        let actionIDs = ActionCoordinator.shared.actions
            .filter { ActionIdentity.isBindable($0) }
            .map(\.id)
        let report = buildReport(
            appVersion: DebugLogCommand.version,
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            permissions: permissions,
            settingsStore: DefaultSettingsStore.shared,
            settingsKeys: diagnosticsSettingsKeys(from: SettingsCatalog.all(actionIDs: actionIDs))
        )

        let panel = NSSavePanel()
        panel.title = String(localized: "Export Diagnostics")
        panel.message = String(localized: "Includes app bundle IDs from recent logs and rules. Credentials, selected text, and clipboard contents are excluded.")
        panel.nameFieldStringValue = defaultFileName
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        if let desktopURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first {
            panel.directoryURL = desktopURL
        }

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let destinationURL = panel.url else {
            return nil
        }

        do {
            try report.write(to: destinationURL, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
            return destinationURL
        } catch {
            Log.settings.error("Failed to export diagnostics report: \(error.localizedDescription)")
            onError?(error)
            return nil
        }
    }

    static func readLastLines(of url: URL, limit: Int) -> String {
        guard limit > 0 else { return "" }
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            return "(no log file found)"
        }
        var lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" {
            lines.removeLast()
        }
        guard !lines.isEmpty else {
            return "(log file is empty)"
        }
        return lines.suffix(limit).joined(separator: "\n")
    }

    private static func readTextFile(at url: URL, missingPlaceholder: String) -> String {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            return missingPlaceholder
        }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "(empty)" : trimmed
    }
}
