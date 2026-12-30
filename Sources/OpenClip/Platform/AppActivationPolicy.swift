// AppActivationPolicy.swift
// OpenClip
//
// Reference-counted lease switching the menu-bar app between accessory and regular activation
// policy while a normal window (Settings, update alert, star prompt) is on screen.

import AppKit

@MainActor
public enum AppActivationPolicy {
    private static var count = 0
    private static var previousPolicy: NSApplication.ActivationPolicy?

    /// The test host is the app itself. Under XCTest the requested policy is recorded instead of
    /// applied: a test run must never claim a Dock icon, and an interrupted run must not leave one
    /// behind. Tests assert `recordedPolicy`.
    static var isSuppressed = NSClassFromString("XCTestCase") != nil
    private(set) static var recordedPolicy: NSApplication.ActivationPolicy?

    private static func currentPolicy() -> NSApplication.ActivationPolicy {
        isSuppressed ? (recordedPolicy ?? .accessory) : NSApp.activationPolicy()
    }

    private static func apply(_ policy: NSApplication.ActivationPolicy) {
        guard !isSuppressed else {
            recordedPolicy = policy
            return
        }
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
        }
    }

    public static func enter() {
        if count == 0 && previousPolicy == nil {
            previousPolicy = currentPolicy()
        }
        count += 1
        apply(.regular)
        if !isSuppressed {
            NSApp.activate()
        }
    }

    public static func leave() {
        guard count > 0 else { return }
        count -= 1
        guard count == 0 else { return }
        Task { @MainActor in
            // Another window may have entered before this deferred cleanup runs.
            guard count == 0 else { return }
            // Restore the original policy when no regular windows remain visible
            let hasVisibleRegularWindows = NSApp.windows.contains {
                $0.isVisible && $0.level == .normal && !($0.className.contains("Popup") || $0.className.contains("Panel"))
            }
            if !hasVisibleRegularWindows {
                apply(previousPolicy ?? .accessory)
                previousPolicy = nil
            }
        }
    }

    /// Clears the lease and the recorded policy between tests.
    static func resetForTesting() {
        count = 0
        previousPolicy = nil
        recordedPolicy = nil
    }

    /// Pretends the app was already showing `policy` before the next lease.
    static func seedPolicyForTesting(_ policy: NSApplication.ActivationPolicy?) {
        recordedPolicy = policy
    }
}
