// KeyboardEventPoster.swift
// OpenClip
//
// Posts synthetic keyboard events for OpenClip's own action effects (cut, simulatePaste, keyPress,
// native copy) and shares OpenSelection's synthetic event tag so monitors ignore them.
import CoreGraphics
import Foundation

public protocol KeyboardEventPosting: Sendable {
    @MainActor
    func postKey(keyCode: CGKeyCode, flags: CGEventFlags)
}

public struct KeyboardEventPoster: KeyboardEventPosting, Sendable {
    public static let shared = KeyboardEventPoster()

    /// Matches OpenSelection's synthetic event tag ("OSCL") so double-tap monitors ignore
    /// synthetic ⌘C/⌘X posted by either OpenSelection or OpenClip.
    public static let syntheticEventTag: Int64 = 0x4F53434C
    public static let copyVirtualKey: CGKeyCode = 0x08
    public static let pasteVirtualKey: CGKeyCode = 0x09

    public init() {}

    @MainActor
    public func postKey(keyCode: CGKeyCode, flags: CGEventFlags) {
        Self.postKey(keyCode: keyCode, flags: flags)
    }

    public static func postKey(keyCode: CGKeyCode, flags: CGEventFlags) {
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
