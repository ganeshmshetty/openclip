// BrowserTabOpener.swift
// OpenClip
//
// Opens a URL in the browser the selection came from via the browser's own scripting, so the tab
// lands in the front window. LaunchServices would open a new window when the only window is private.
// Every step is best-effort and falls back to LaunchServices.
import Foundation
import AppKit
import ApplicationServices
import Core
import OpenSelectionCore

@MainActor
public struct BrowserTabOpener {
    /// Browsers whose scripting dictionary lacks Chromium/Safari tab commands or failed once
    /// already pay the timeout on every tab open; remember unsupported failures briefly and go
    /// straight to LaunchServices instead. Temporary failures are not remembered.
    private static var scriptFailedUntil: [String: Date] = [:]
    private static let scriptFailureLifetime: TimeInterval = 300

    public init() {}
    /// Injected so tests can avoid `osascript`.
    var runAppleScript: @MainActor @Sendable (String, TimeInterval) async throws -> String = { source, timeout in
        try await AppleScriptRunner.shared.run(source, timeout: timeout)
    }
    /// Whether the app advertises an AppleScript dictionary capable of the tab commands.
    var canScriptTabs: @MainActor @Sendable (String) -> Bool = { bundleID in
        BrowserTabOpener.hasAppleScriptSupport(bundleID: bundleID)
    }
    /// Hands the URL to the app through LaunchServices. Returns whether LaunchServices accepted it.
    var openWithApplication: @MainActor @Sendable (URL, String) async -> Bool = { url, bundleID in
        guard let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return false
        }
        let configuration = NSWorkspace.OpenConfiguration()
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.open(
                [url],
                withApplicationAt: applicationURL,
                configuration: configuration
            ) { application, error in
                continuation.resume(returning: application != nil && error == nil)
            }
        }
    }
    /// Whether the app's focused window is a Firefox private window. Firefox only marks this in the
    /// title ("… Private Browsing"), and the suffix is localized, so this is best-effort: other
    /// languages just keep the normal-window path.
    var isPrivateWindow: @Sendable (String) async -> Bool = { bundleID in
        let pid = await MainActor.run { () -> pid_t? in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier
        }
        guard let pid else { return false }
        return await BrowserTabOpener.privateWindowProbe(pid: pid)
    }

    nonisolated static let privateWindowAXTimeout: TimeInterval = 0.2
    private nonisolated static let privateWindowRunner = BoundedAXRunner(
        label: "com.openclip.ax-private-window",
        qos: .utility,
        maxConcurrent: 2
    )

    nonisolated static func privateWindowProbe(
        pid: pid_t,
        timeout: TimeInterval = privateWindowAXTimeout,
        runner: BoundedAXRunner? = nil,
        read: @escaping @Sendable (pid_t, ContinuousClock.Instant) -> Bool = readPrivateWindowTitle
    ) async -> Bool {
        guard pid > 0, !Task.isCancelled else { return false }
        let activeRunner = runner ?? privateWindowRunner
        return await activeRunner.run(timeout: timeout, fallback: false) { deadline in
            guard ContinuousClock.now < deadline else { return false }
            return read(pid, deadline)
        }
    }

    nonisolated static func readPrivateWindowTitle(pid: pid_t, deadline: ContinuousClock.Instant) -> Bool {
        guard AXIsProcessTrusted(), ContinuousClock.now < deadline else { return false }
        let app = AXUIElementCreateApplication(pid)
        guard let window = BoundedAXRunner.elementAttribute(
            kAXFocusedWindowAttribute,
            of: app,
            deadline: deadline
        ), let title = BoundedAXRunner.attribute(
            kAXTitleAttribute,
            of: window,
            deadline: deadline
        ) as? String else { return false }
        return title.hasSuffix("Private Browsing")
    }
    /// Runs `firefox --private-window URL` through LaunchServices. A bare executable launch makes
    /// OpenClip the TCC-responsible process on macOS 27, so Firefox cannot read its protected
    /// profile; LaunchServices makes Firefox responsible instead. A forced new instance is required
    /// because LaunchServices drops `arguments` when it reuses a running app.
    var launchPrivateWindow: @MainActor @Sendable (URL, String) async -> Bool = { url, bundleID in
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return false
        }
        let configuration = Self.privateWindowConfiguration(for: url)
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { application, error in
                continuation.resume(returning: application != nil && error == nil)
            }
        }
    }

    /// LaunchServices only passes `arguments` to a new instance. Firefox forwards the argv to the
    /// running instance and exits, so the private window opens in the existing process.
    static func privateWindowConfiguration(for url: URL) -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = true
        configuration.arguments = ["--private-window", url.absoluteString]
        return configuration
    }
    /// Last resort: the system default handler.
    var openDefault: @MainActor @Sendable (URL) -> Void = { url in
        NSWorkspace.shared.open(url)
    }

    /// Short on purpose so a busy browser never holds the action up.
    static let appleScriptTimeout: TimeInterval = 5

    static func resetScriptCapabilityCacheForTesting() {
        scriptFailedUntil.removeAll()
    }

    static func hasAppleScriptSupport(bundleID: String) -> Bool {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let info = infoDictionary(at: appURL) else {
            return false
        }
        return advertisesAppleScript(in: info)
    }

    static func advertisesAppleScript(in info: [String: Any]) -> Bool {
        if let enabled = info["NSAppleScriptEnabled"] as? Bool, enabled { return true }
        if let enabled = info["NSAppleScriptEnabled"] as? String,
           enabled.caseInsensitiveCompare("YES") == .orderedSame {
            return true
        }
        if let definition = info["OSAScriptingDefinition"] as? String,
           !definition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }

    private static func infoDictionary(at appURL: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: appURL.appendingPathComponent("Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            return nil
        }
        return plist as? [String: Any]
    }

    func shouldTryAppleScript(for bundleID: String, now: Date = Date()) -> Bool {
        guard BrowserDetector.isBrowser(bundleIdentifier: bundleID) else { return false }
        if BrowserClassifier.engine(forBundleIdentifier: bundleID) == .gecko { return false }
        if let failedUntil = Self.scriptFailedUntil[bundleID], now < failedUntil { return false }
        return canScriptTabs(bundleID)
    }

    static func isTransientScriptError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        if nsError.domain == Constants.actionErrorDomain,
           nsError.code == Int(Constants.actionErrorCode) + 1 {
            return true
        }
        if nsError.domain == NSOSStatusErrorDomain, nsError.code == -1712 {
            return true
        }
        let description = nsError.localizedDescription.lowercased()
        return description.contains("timed out") || description.contains("timeout")
    }

    /// Mozilla's own channels; forks name their binary and private title differently.
    static let firefoxPrivateCapable: Set<String> = [
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"
    ]

    public func open(_ url: URL, inApp bundleID: String) async {
        // Firefox has no tab scripting and sends external URLs to a normal window (#205).
        if Self.firefoxPrivateCapable.contains(bundleID), await isPrivateWindow(bundleID),
           await launchPrivateWindow(url, bundleID) {
            return
        }
        if shouldTryAppleScript(for: bundleID) {
            do {
                _ = try await runAppleScript(Self.appleScript(url: url, bundleID: bundleID), Self.appleScriptTimeout)
                return
            } catch {
                if !Self.isTransientScriptError(error) {
                    Self.scriptFailedUntil[bundleID] = Date().addingTimeInterval(Self.scriptFailureLifetime)
                }
                Log.resultHandler.error("browser tab via AppleScript failed for \(bundleID, privacy: .public): \(error.localizedDescription, privacy: .private); falling back to LaunchServices")
            }
        }
        if !(await openWithApplication(url, bundleID)) {
            openDefault(url)
        }
    }

    /// Safari's dictionary spells the tab-focus step differently from Chromium.
    static func appleScript(url: URL, bundleID: String) -> String {
        let escaped = escape(url.absoluteString)
        if bundleID.hasPrefix("com.apple.Safari") || bundleID == "com.kagi.kagimacOS" {
            return """
            tell application id "\(bundleID)"
                activate
                tell front window to set current tab to (make new tab with properties {URL:"\(escaped)"})
            end tell
            """
        }
        // Cra selects new tabs on creation and lacks `active tab index` in its scripting dictionary.
        if bundleID == "dk.kildahl.cra" || bundleID.hasPrefix("dk.kildahl.cra.") {
            return """
            tell application id "\(bundleID)"
                activate
                tell front window to make new tab with properties {URL:"\(escaped)"}
            end tell
            """
        }
        return """
        tell application id "\(bundleID)"
            activate
            tell front window to make new tab with properties {URL:"\(escaped)"}
            set active tab index of front window to (count of tabs of front window)
        end tell
        """
    }

    /// Backslashes before quotes, matching `AppleScriptAction`.
    static func escape(_ string: String) -> String {
        string
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
