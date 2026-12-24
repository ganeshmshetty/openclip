// ApplicationFocus.swift
// OpenSelection
//
// Focus resolution helpers for frontmost and non-activating target applications.
public import AppKit

public enum ApplicationFocus: Sendable {
    /// Resolves the app currently holding AX keyboard focus (such as a non-activating floating
    /// panel), or `nil` when unavailable or belonging to this process.
    public static func focusedApplication() async -> NSRunningApplication? {
        await FocusedAppIdentity.resolveFocusedApplication()
    }

    /// True when `app` is frontmost (fast path) or, for non-activating apps, holds AX keyboard focus.
    @MainActor
    public static func isApplicationActive(_ app: NSRunningApplication) async -> Bool {
        await FocusedAppIdentity.isTargetActive(app)
    }

    /// Chooses `focused` only when it is a separate app from `frontmost` (such as a non-activating
    /// floating panel), preserving `frontmost`'s identity for nested AX helpers in its bundle.
    public static func preferredActiveApplication(
        frontmost: NSRunningApplication?,
        focused: NSRunningApplication?
    ) -> NSRunningApplication? {
        FocusedAppIdentity.preferredActiveApp(frontmost: frontmost, focused: focused)
    }
}
