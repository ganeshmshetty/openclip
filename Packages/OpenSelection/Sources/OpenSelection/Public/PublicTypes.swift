// PublicTypes.swift
// OpenSelection
//
// Core public value types, options, permissions, and errors exposed by the OpenSelection SDK.
public import AppKit
public import Foundation
public import OpenSelectionCore
internal import ApplicationServices
internal import Darwin

public struct SelectionEvent: Sendable {
    public let outcome: CaptureOutcome
    public let gesture: Gesture
    public let anchor: CGPoint
    public let origin: CGPoint?
    public let app: TargetApp

    public init(
        outcome: CaptureOutcome,
        gesture: Gesture,
        anchor: CGPoint,
        origin: CGPoint? = nil,
        app: TargetApp
    ) {
        self.outcome = outcome
        self.gesture = gesture
        self.anchor = anchor
        self.origin = origin
        self.app = app
    }
}

public struct EventConfiguration: Sendable {
    public var gestures: Set<GestureOption>
    public var ignoreOwnProcess: Bool
    public var shouldMonitor: @MainActor @Sendable () -> Bool
    public var shouldCapture: @MainActor @Sendable (TargetApp) -> Bool
    public var rule: (@MainActor @Sendable (NSRunningApplication, TargetApp) async -> AppRule?)?

    public init(
        gestures: Set<GestureOption> = [.drag, .multiClick, .keyboard],
        ignoreOwnProcess: Bool = true,
        shouldMonitor: @escaping @MainActor @Sendable () -> Bool = { true },
        shouldCapture: @escaping @MainActor @Sendable (TargetApp) -> Bool = { _ in true },
        rule: (@MainActor @Sendable (NSRunningApplication, TargetApp) async -> AppRule?)? = nil
    ) {
        self.gestures = gestures
        self.ignoreOwnProcess = ignoreOwnProcess
        self.shouldMonitor = shouldMonitor
        self.shouldCapture = shouldCapture
        self.rule = rule
    }

    public static let `default` = EventConfiguration()
}

public struct CopyOptions: Sendable {
    public var timeout: TimeInterval?
    public var preferMenuCopy: Bool
    public var activateIfNeeded: Bool
    public var shouldProceed: (@MainActor @Sendable () -> Bool)?

    public init(
        timeout: TimeInterval? = nil,
        preferMenuCopy: Bool = false,
        activateIfNeeded: Bool = true,
        shouldProceed: (@MainActor @Sendable () -> Bool)? = nil
    ) {
        self.timeout = timeout
        self.preferMenuCopy = preferMenuCopy
        self.activateIfNeeded = activateIfNeeded
        self.shouldProceed = shouldProceed
    }

    public static let `default` = CopyOptions()
}

public struct ReplaceOptions: Sendable, Equatable {
    public var matchStyle: Bool
    public var restorePasteboard: Bool
    public var restoreDelay: TimeInterval?
    /// Tries an Accessibility write before pasting. Some apps report success without changing the text,
    /// which suppresses the paste, so hosts that need reliable delivery should pass `false`.
    public var allowsDirectAX: Bool

    public init(
        matchStyle: Bool = false,
        restorePasteboard: Bool = true,
        restoreDelay: TimeInterval? = nil,
        allowsDirectAX: Bool = true
    ) {
        self.matchStyle = matchStyle
        self.restorePasteboard = restorePasteboard
        self.restoreDelay = restoreDelay
        self.allowsDirectAX = allowsDirectAX
    }

    public static let `default` = ReplaceOptions()
}

public enum PasteboardAccess: String, Sendable, Equatable {
    case allowed, ask, denied, unknown
}

public struct Permissions: Sendable, Equatable {
    public enum AccessibilityScope: String, Sendable, Equatable {
        case none
        case scoped
        case full
    }

    public let accessibilityScope: AccessibilityScope
    public let pasteboard: PasteboardAccess

    public var isAccessibilityGranted: Bool {
        accessibilityScope != .none
    }

    public init(accessibilityScope: AccessibilityScope, pasteboard: PasteboardAccess) {
        self.accessibilityScope = accessibilityScope
        self.pasteboard = pasteboard
    }

    public static var current: Permissions {
        let accessStatus: PasteboardAccess
        switch PasteboardAccessPolicy().status {
        case .allowed:
            accessStatus = .allowed
        case .asks, .unconfigured:
            accessStatus = .ask
        case .denied:
            accessStatus = .denied
        case .unknown:
            accessStatus = .unknown
        }
        return Permissions(
            accessibilityScope: currentAccessibilityScope(),
            pasteboard: accessStatus
        )
    }

    public static func currentAccessibilityScope() -> AccessibilityScope {
        let trusted = AXIsProcessTrustedWithOptions(nil)
        guard trusted else { return .none }
        return isAllApplicationsAccessibilityTrusted() ? .full : .scoped
    }

    /// Prompts TCC for Accessibility access on macOS versions prior to 27.3.
    /// On macOS 27.3+, this call no longer displays a prompt or auto-adds the app.
    public static func promptAccessibility() {
        if #available(macOS 27.3, *) {
            return
        }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    @MainActor
    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            _ = NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    public static func openPasteboardSettings() {
        if current.pasteboard == .ask {
            _ = NSPasteboard.general.string(forType: .string)
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") {
            _ = NSWorkspace.shared.open(url)
        }
    }

    /// Resolves macOS 27.3 symbols dynamically so builds on older Xcode SDKs keep compiling.
    private static let allAppsAXSymbols: (key: String, value: String)? = {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let keyPtr = dlsym(rtldDefault, "kAXTrustedCheckOptionTargetBundleIdentifier"),
              let valPtr = dlsym(rtldDefault, "kAXTrustedCheckTargetAllApplications"),
              let key = keyPtr.assumingMemoryBound(to: CFString?.self).pointee,
              let val = valPtr.assumingMemoryBound(to: CFString?.self).pointee else {
            return nil
        }
        return (key as String, val as String)
    }()

    /// Distinguishes macOS 27.3+ "Choose Apps" (scoped) from "Override System Protections" (full).
    private static func isAllApplicationsAccessibilityTrusted() -> Bool {
        guard #available(macOS 27.3, *) else {
            return AXIsProcessTrustedWithOptions(nil)
        }
        let hasPostEventAccess = CGPreflightPostEventAccess()
        if let symbols = allAppsAXSymbols {
            let options = [symbols.key: symbols.value] as CFDictionary
            return AXIsProcessTrustedWithOptions(options) && hasPostEventAccess
        }
        return hasPostEventAccess
    }

    public static func changes(interval: Duration = .milliseconds(500)) -> AsyncStream<Permissions> {
        AsyncStream { continuation in
            let task = Task {
                var last = Self.current
                continuation.yield(last)
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: interval)
                    } catch {
                        break
                    }
                    guard !Task.isCancelled else { break }
                    let next = Self.current
                    if next != last {
                        last = next
                        continuation.yield(next)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

public enum OpenSelectionError: Error, LocalizedError, Sendable, Equatable {
    case targetUnavailable
    case copyBlocked
    case commandUnavailable
    case timedOut
    case pasteboardDenied
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .targetUnavailable:
            "The target application is no longer active or available."
        case .copyBlocked:
            "Copying is blocked by the current application or overlay."
        case .commandUnavailable:
            "The copy command is not available in the target application."
        case .timedOut:
            "Timed out waiting for the target application to respond."
        case .pasteboardDenied:
            "Pasteboard access was denied in System Settings."
        case .cancelled:
            "The operation was cancelled."
        }
    }
}
