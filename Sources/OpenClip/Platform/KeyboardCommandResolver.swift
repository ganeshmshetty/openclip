// KeyboardCommandResolver.swift
// OpenClip
//
// Resolves Command-modified chords from the hardware key code through the active ASCII-capable
// keyboard layout's Command table, so shortcuts follow the layout's key labels rather than
// layout-dependent characters.
import AppKit
import Carbon

struct KeyboardCommandLayout {
    private let layoutData: Data

    static var current: KeyboardCommandLayout? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else {
            return nil
        }
        return KeyboardCommandLayout(inputSource: source)
    }

    static func inputSource(id: String) -> KeyboardCommandLayout? {
        guard let sources = TISCreateInputSourceList(nil, true)?.takeRetainedValue() as? [TISInputSource] else {
            return nil
        }
        for source in sources {
            guard let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { continue }
            let sourceID = Unmanaged<CFString>.fromOpaque(property).takeUnretainedValue() as String
            guard sourceID == id else { continue }
            return KeyboardCommandLayout(inputSource: source)
        }
        return nil
    }

    init?(inputSource: TISInputSource) {
        guard let property = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        self.layoutData = data
    }

    func commandString(forKeyCode keyCode: UInt16, shifted: Bool) -> String? {
        var modifierState = UInt32(cmdKey >> 8)
        if shifted {
            modifierState |= UInt32(shiftKey >> 8)
        }
        return layoutData.withUnsafeBytes { rawBuffer -> String? in
            guard let base = rawBuffer.baseAddress else { return nil }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            var deadKeyState: UInt32 = 0
            var characters = [UniChar](repeating: 0, count: 8)
            var length = 0
            let status = UCKeyTranslate(
                layout,
                keyCode,
                UInt16(kUCKeyActionDown),
                modifierState,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeyState,
                characters.count,
                &length,
                &characters
            )
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: characters, count: length)
        }
    }
}

enum CommandKeyResolver {
    /// The single lowercased character the layout's Command table assigns to `event.keyCode`.
    /// Option/Control are ignored, matching `charactersIgnoringModifiers`; Shift is included.
    static func commandKey(for event: NSEvent, layout: KeyboardCommandLayout? = nil) -> String? {
        let resolved: KeyboardCommandLayout?
        if let layout {
            resolved = layout
        } else {
            resolved = .current
        }
        guard let layout = resolved else { return nil }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard let raw = layout.commandString(forKeyCode: event.keyCode, shifted: flags.contains(.shift)) else {
            return nil
        }
        let key = raw.lowercased()
        guard key.unicodeScalars.count == 1 else { return nil }
        return key
    }
}
