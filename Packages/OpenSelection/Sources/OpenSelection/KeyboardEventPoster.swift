// KeyboardEventPoster.swift
// OpenSelection
//
// Posts synthetic keyboard events to the system session event tap.
internal import CoreGraphics
internal import Foundation

/// Seam for posting keystrokes, so callers and tests can inject or record key order.
internal protocol KeyboardEventPosting: Sendable {
    @MainActor
    func postKey(keyCode: CGKeyCode, flags: CGEventFlags)
}

internal struct KeyboardEventPoster: KeyboardEventPosting, Sendable {
    static let shared = KeyboardEventPoster()

    /// Stamped into `eventSourceUserData` on every synthetic key event so a global key monitor can
    /// tell OpenSelection's own ⌘C/⌘X apart from the user's.
    static let syntheticEventTag: Int64 = 0x4F53434C // "OSCL"

    /// Modifiers that alter synthetic ⌘C into another chord (e.g. ⌘⇧C or ⌘⌥C).
    static let conflictingCopyModifiers: CGEventFlags = [.maskAlternate, .maskControl, .maskShift]

    static func waitForConflictingModifiersToRelease(
        timeout: TimeInterval = 0.18,
        pollInterval: TimeInterval = 0.01,
        flagsProvider: @Sendable () -> CGEventFlags = {
            CGEventSource.flagsState(.hidSystemState)
        }
    ) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while !Task.isCancelled,
              !flagsProvider().intersection(conflictingCopyModifiers).isEmpty,
              ContinuousClock.now < deadline {
            try? await Task.sleep(for: .seconds(pollInterval))
        }
    }

    init() {}

    @MainActor
    func postKey(keyCode: CGKeyCode, flags: CGEventFlags) {
        Self.postKey(keyCode: keyCode, flags: flags)
    }

    static func postKey(keyCode: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .combinedSessionState)
        src?.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalMouseEvents, .permitSystemDefinedEvents],
            state: .eventSuppressionStateSuppressionInterval
        )
        let resolvedFlags = CGEventFlags(rawValue: flags.rawValue | 0x000008)
        if let keydown = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
           let keyup = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) {
            keydown.flags = resolvedFlags
            keyup.flags = resolvedFlags
            keydown.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            keyup.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            keydown.post(tap: .cgSessionEventTap)
            keyup.post(tap: .cgSessionEventTap)
        }
    }
}
