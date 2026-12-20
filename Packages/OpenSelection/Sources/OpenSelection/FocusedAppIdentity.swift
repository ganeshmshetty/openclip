// FocusedAppIdentity.swift
// OpenSelection
//
// Decides whether the AX focused application still belongs to the app a retrieval was requested for.
internal import AppKit
internal import ApplicationServices
internal import Foundation

internal struct FocusedAppIdentity: Sendable {
    private static let focusRunner = AXDeadlineRunner(label: "com.openselection.ax-focused-app", maxConcurrent: 2)
    static let focusedAppTimeout: TimeInterval = 0.15

    /// Resolves the app currently holding AX keyboard focus off the main actor (including
    /// non-activating floating panels). Returns `nil` when unavailable, terminated, or owned by
    /// this process when `ignoreOwnProcess` is enabled.
    static func resolveFocusedApplication(
        timeout: TimeInterval = focusedAppTimeout,
        ignoreOwnProcess: Bool = true
    ) async -> NSRunningApplication? {
        guard NSClassFromString("XCTestCase") == nil, AXIsProcessTrusted() else { return nil }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let pid: pid_t? = await focusRunner.run(timeout: timeout, fallback: nil) { deadline in
            guard ContinuousClock.now < deadline else { return nil }
            let systemWide = AXUIElementCreateSystemWide()
            var focusedValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(
                systemWide,
                kAXFocusedApplicationAttribute as CFString,
                &focusedValue
            ) == .success,
                  let focusedValue,
                  CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else {
                return nil
            }
            var focusedPID: pid_t = 0
            guard AXUIElementGetPid(focusedValue as! AXUIElement, &focusedPID) == .success,
                  focusedPID > 0 else {
                return nil
            }
            return focusedPID
        }
        guard let pid else { return nil }
        if ignoreOwnProcess && pid == selfPID { return nil }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }
        return app
    }

    /// Chooses `focused` only when it is a genuinely separate app from `frontmost` (such as a
    /// non-activating floating panel). Nested AX helpers belonging to `frontmost`'s bundle keep
    /// `frontmost`'s identity so exact browser/app rules still match the parent app.
    static func preferredActiveApp(
        frontmost: NSRunningApplication?,
        focused: NSRunningApplication?,
        ignoreOwnProcess: Bool = true
    ) -> NSRunningApplication? {
        guard let focused, !focused.isTerminated else { return frontmost }
        if ignoreOwnProcess && focused.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return frontmost
        }
        if let frontmost,
           let frontmostDescriptor = Descriptor(frontmost),
           accepts(
               requested: frontmostDescriptor,
               focusedPID: focused.processIdentifier,
               focused: Descriptor(focused)
           ) {
            return frontmost
        }
        return focused
    }

    /// True when `targetApp` is frontmost (zero AX IPC) or, for non-activating apps, holds AX keyboard focus.
    @MainActor
    static func isTargetActive(
        _ targetApp: NSRunningApplication,
        frontmostPID: pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier,
        focusedApp: @MainActor () async -> NSRunningApplication? = { await resolveFocusedApplication() }
    ) async -> Bool {
        guard !targetApp.isTerminated else { return false }
        if frontmostPID == targetApp.processIdentifier {
            return true
        }
        guard targetApp.activationPolicy != .regular else {
            return false
        }
        guard let focused = await focusedApp() else { return false }
        return focused.processIdentifier == targetApp.processIdentifier
    }

    internal struct Descriptor: Sendable, Equatable {
        internal let processIdentifier: pid_t
        internal let bundleIdentifier: String?
        internal let bundleURL: URL?

        internal init(processIdentifier: pid_t,
                      bundleIdentifier: String? = nil,
                      bundleURL: URL? = nil) {
            self.processIdentifier = processIdentifier
            self.bundleIdentifier = bundleIdentifier
            self.bundleURL = bundleURL
        }

        internal init?(_ app: NSRunningApplication?) {
            guard let app else { return nil }
            self.init(processIdentifier: app.processIdentifier,
                      bundleIdentifier: app.bundleIdentifier,
                      bundleURL: app.bundleURL)
        }

        internal init?(pid: pid_t) {
            self.init(NSRunningApplication(processIdentifier: pid))
        }
    }

    /// `focusedPID` is nil only when `AXUIElementGetPid` itself failed. A PID that AX reports but
    /// `NSRunningApplication` cannot resolve stays a mismatch and is rejected.
    internal static func accepts(requested: Descriptor,
                                 focusedPID: pid_t?,
                                 focused: Descriptor?) -> Bool {
        guard let focusedPID else { return true }
        if focusedPID == requested.processIdentifier { return true }
        guard let focused else { return false }
        if let requestedID = requested.bundleIdentifier,
           focused.bundleIdentifier == requestedID {
            return true
        }
        // Chromium/CEF browsers expose AX from a helper nested in the app bundle.
        if let requestedURL = requested.bundleURL,
           let focusedURL = focused.bundleURL,
           isContained(focusedURL, in: requestedURL) {
            return true
        }
        return false
    }

    private static func isContained(_ child: URL, in parent: URL) -> Bool {
        let parentPath = parent.standardizedFileURL.path
        let childPath = child.standardizedFileURL.path
        return childPath == parentPath || childPath.hasPrefix(parentPath + "/")
    }
}
