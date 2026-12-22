// PermissionManager.swift
// OpenClip
//
// Checks and prompts for required macOS Accessibility permissions necessary for text retrieval and event monitoring.
import AppKit
import ApplicationServices
import Core
import OpenSelection

/// Polls `AXIsProcessTrusted` with an async loop on the main actor rather than a Timer.
@MainActor
public final class PermissionManager: ObservableObject {
    public enum PermissionKind: Sendable {
        case accessibility
        case screenRecording
    }

    public static let shared = PermissionManager()

    @Published public private(set) var isAccessibilityGranted: Bool = false
    /// Screen Recording, needed only by Capture Text. Optional: the rest of the app works without it.
    @Published public private(set) var isScreenRecordingGranted: Bool = false
    /// macOS 15.4+ can deny programmatic `NSPasteboard.general` reads per app. OpenClip needs them
    /// for copy-only apps and for the clipboard fallback. Denied reads are not a hard requirement
    /// for AX-exposed selections, so this is surfaced as a recoverable setup issue, not a blocker.
    @Published public private(set) var isPasteboardAccessDenied: Bool = false

    internal private(set) var activeMonitorCount = 0
    internal private(set) var pollingTask: Task<Void, Never>?
    private var requestDeadlines: [PermissionKind: Date] = [:]

    internal var accessibilityProbe: @MainActor () -> Bool
    internal var screenRecordingProbe: @MainActor () -> Bool
    internal var pasteboardDeniedProbe: @MainActor () -> Bool
    internal var accessibilityPrompt: @MainActor () -> Void
    internal var screenRecordingRequest: @MainActor () async -> Void
    internal var openSettingsURL: @MainActor (URL) -> Void
    internal var pollIntervalNanoseconds: UInt64
    internal var requestTimeout: TimeInterval

    init(
        accessibilityProbe: @escaping @MainActor () -> Bool = { PermissionManager.queryAX() },
        screenRecordingProbe: @escaping @MainActor () -> Bool = { PermissionManager.queryScreenRecording() },
        pasteboardDeniedProbe: @escaping @MainActor () -> Bool = { PermissionManager.queryPasteboardAccessDenied() },
        pollIntervalNanoseconds: UInt64 = 500_000_000,
        requestTimeout: TimeInterval = 120,
        accessibilityPrompt: @escaping @MainActor () -> Void = {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        },
        screenRecordingRequest: @escaping @MainActor () async -> Void = {
            await PermissionManager.resetScreenRecordingEntry()
            _ = CGRequestScreenCaptureAccess()
        },
        openSettingsURL: @escaping @MainActor (URL) -> Void = { _ = NSWorkspace.shared.open($0) }
    ) {
        self.accessibilityProbe = accessibilityProbe
        self.screenRecordingProbe = screenRecordingProbe
        self.pasteboardDeniedProbe = pasteboardDeniedProbe
        self.accessibilityPrompt = accessibilityPrompt
        self.screenRecordingRequest = screenRecordingRequest
        self.openSettingsURL = openSettingsURL
        self.pollIntervalNanoseconds = pollIntervalNanoseconds
        self.requestTimeout = requestTimeout
        self.isAccessibilityGranted = accessibilityProbe()
        self.isScreenRecordingGranted = screenRecordingProbe()
        self.isPasteboardAccessDenied = pasteboardDeniedProbe()
    }

    // MARK: - Public API

    public func startMonitoring() {
        activeMonitorCount += 1
        ensurePollingTask()
    }

    public func stopMonitoring() {
        if activeMonitorCount > 0 {
            activeMonitorCount -= 1
        }
        reconcilePolling()
    }

    /// Polls for a bounded request window even when no view-scoped monitor is active.
    func monitorForPermissionRequest(_ kind: PermissionKind, timeout: TimeInterval = 120) {
        guard timeout > 0 else {
            reconcilePolling()
            return
        }
        // Refresh current TCC state first so a stale published grant can't discard the deadline.
        checkStatus()
        let deadline = Date().addingTimeInterval(timeout)
        if let existing = requestDeadlines[kind], existing > deadline {
            // Keep the later deadline already in flight.
        } else {
            requestDeadlines[kind] = deadline
        }
        reconcilePolling()
    }

    public func checkStatus() {
        let current = accessibilityProbe()
        if isAccessibilityGranted != current {
            isAccessibilityGranted = current
            NotificationCenter.default.post(name: .openClipAccessibilityChanged, object: current)
        }
        let screenRecording = screenRecordingProbe()
        if isScreenRecordingGranted != screenRecording {
            isScreenRecordingGranted = screenRecording
        }
        let pasteboardDenied = pasteboardDeniedProbe()
        if isPasteboardAccessDenied != pasteboardDenied {
            isPasteboardAccessDenied = pasteboardDenied
        }
        pruneSatisfiedOrExpiredRequests()
        if activeMonitorCount == 0 && requestDeadlines.isEmpty {
            stopPollingTask()
        }
    }

    /// Asks TCC to list OpenClip under Screen Recording, then opens the pane. macOS usually applies a
    /// new grant only after the app restarts, so the row keeps showing "Required" until relaunch.
    /// A rebuilt or updated copy with a new signature leaves a stale TCC entry that macOS lists as
    /// off or hides entirely, so an ungranted request clears that entry first and re-registers.
    public func requestScreenRecordingPermission() {
        monitorForPermissionRequest(.screenRecording, timeout: requestTimeout)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if !self.screenRecordingProbe() {
                await self.screenRecordingRequest()
            }
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                self.openSettingsURL(url)
            }
        }
    }

    /// Opens Privacy & Security > Pasteboard so the user can set OpenClip to Always Allow. If the
    /// behavior is still `.default`, do a programmatic read first so macOS files OpenClip under the
    /// pane and shows its access prompt.
    public func requestPasteboardAccess() {
        if Permissions.current.pasteboard == .ask {
            _ = NSPasteboard.general.string(forType: .string)
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func resetScreenRecordingEntry() async {
        do {
            _ = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
                executableURL: URL(fileURLWithPath: "/usr/bin/tccutil"),
                arguments: ["reset", "ScreenCapture", Bundle.main.bundleIdentifier ?? "com.openclip.OpenClip"],
                environment: [:]
            ))
        } catch {
            Log.permissions.error("Failed to reset Screen Recording permission: \(error.localizedDescription)")
        }
    }

    /// Prompts TCC to evaluate the running binary. TCC entries are reset only by `resetTCCAndRelaunch`.
    public func requestAccessibilityPermission() {
        monitorForPermissionRequest(.accessibility, timeout: requestTimeout)
        promptAndOpenAccessibilitySettings()
    }

    private func promptAndOpenAccessibilitySettings() {
        accessibilityPrompt()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            openSettingsURL(url)
        }
    }

    /// Reset TCC permission database entry for OpenClip if macOS TCC is caching a stale signature.
    public func resetTCCAndRelaunch() {
        // Async: never `waitUntilExit` on the main actor. The app relaunches regardless.
        Task {
            do {
                _ = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
                    executableURL: URL(fileURLWithPath: "/usr/bin/tccutil"),
                    arguments: ["reset", "Accessibility", Bundle.main.bundleIdentifier ?? "com.openclip.OpenClip"],
                    environment: [:]
                ))
            } catch {
                Log.permissions.error("Failed to run tccutil reset for Accessibility permission: \(error.localizedDescription)")
            }
            relaunchApp()
        }
    }

    /// Relaunch the app so macOS TCC registers the new permission for the running process.
    public func relaunchApp() {
        let url = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    // MARK: - Polling

    private func ensurePollingTask() {
        guard pollingTask == nil else { return }
        pollingTask = Task { @MainActor [weak self] in
            await self?.pollLoop()
        }
    }

    private func stopPollingTask() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    private func reconcilePolling() {
        pruneSatisfiedOrExpiredRequests()
        if activeMonitorCount > 0 || !requestDeadlines.isEmpty {
            ensurePollingTask()
        } else {
            stopPollingTask()
        }
    }

    private func pollLoop() async {
        defer {
            if !Task.isCancelled {
                pollingTask = nil
            }
        }
        while !Task.isCancelled {
            checkStatus()
            pruneSatisfiedOrExpiredRequests()
            guard activeMonitorCount > 0 || !requestDeadlines.isEmpty else {
                return
            }
            do {
                try await Task.sleep(nanoseconds: pollIntervalNanoseconds)
            } catch {
                return
            }
        }
    }

    private func pruneSatisfiedOrExpiredRequests(now: Date = Date()) {
        requestDeadlines = requestDeadlines.filter { kind, deadline in
            !isGranted(kind) && deadline > now
        }
    }

    private func isGranted(_ kind: PermissionKind) -> Bool {
        switch kind {
        case .accessibility:
            return isAccessibilityGranted
        case .screenRecording:
            return isScreenRecordingGranted
        }
    }

    // MARK: - Internal

    /// Direct TCC query — bypasses any in-process caching.
    private static func queryAX() -> Bool {
        AXIsProcessTrustedWithOptions(nil)
    }

    private static func queryScreenRecording() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    private static func queryPasteboardAccessDenied() -> Bool {
        Permissions.current.pasteboard == .denied
    }
}

typealias PermissionKind = PermissionManager.PermissionKind
