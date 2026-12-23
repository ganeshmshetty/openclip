import XCTest
import AppKit
@testable import OpenClip

@MainActor
final class KeyboardCommandResolverTests: XCTestCase {
    private func layout(_ id: String) throws -> KeyboardCommandLayout {
        try XCTUnwrap(KeyboardCommandLayout.inputSource(id: id), "Missing built-in layout \(id)")
    }

    private func makeKeyEvent(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        charactersIgnoringModifiers: String = ""
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: charactersIgnoringModifiers,
            charactersIgnoringModifiers: charactersIgnoringModifiers,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    func testCommandTranslationMapsHardwareKeyCodesThroughLayout() throws {
        let us = try layout("com.apple.keylayout.US")
        let french = try layout("com.apple.keylayout.French")
        let dvorak = try layout("com.apple.keylayout.Dvorak")
        let russian = try layout("com.apple.keylayout.Russian")

        let usEvent = makeKeyEvent(keyCode: 8, modifiers: [.command], charactersIgnoringModifiers: "с")
        XCTAssertEqual(CommandKeyResolver.commandKey(for: usEvent, layout: us), "c")

        // AZERTY swaps W/Z; C stays on the same physical key.
        let frenchC = makeKeyEvent(keyCode: 8, modifiers: [.command], charactersIgnoringModifiers: "c")
        let frenchZ = makeKeyEvent(keyCode: 13, modifiers: [.command], charactersIgnoringModifiers: "w")
        let frenchW = makeKeyEvent(keyCode: 6, modifiers: [.command], charactersIgnoringModifiers: "z")
        XCTAssertEqual(CommandKeyResolver.commandKey(for: frenchC, layout: french), "c")
        XCTAssertEqual(CommandKeyResolver.commandKey(for: frenchZ, layout: french), "z")
        XCTAssertEqual(CommandKeyResolver.commandKey(for: frenchW, layout: french), "w")

        // Dvorak places C/D/S/Z on their labelled keys, not the US key codes.
        let dvorakC = makeKeyEvent(keyCode: 34, modifiers: [.command], charactersIgnoringModifiers: "i")
        let dvorakD = makeKeyEvent(keyCode: 4, modifiers: [.command], charactersIgnoringModifiers: "h")
        let dvorakS = makeKeyEvent(keyCode: 41, modifiers: [.command], charactersIgnoringModifiers: ";")
        let dvorakZ = makeKeyEvent(keyCode: 44, modifiers: [.command], charactersIgnoringModifiers: "/")
        XCTAssertEqual(CommandKeyResolver.commandKey(for: dvorakC, layout: dvorak), "c")
        XCTAssertEqual(CommandKeyResolver.commandKey(for: dvorakD, layout: dvorak), "d")
        XCTAssertEqual(CommandKeyResolver.commandKey(for: dvorakS, layout: dvorak), "s")
        XCTAssertEqual(CommandKeyResolver.commandKey(for: dvorakZ, layout: dvorak), "z")

        // Non-Latin layouts use the layout's Command table so the chord still resolves to Latin.
        let russianC = makeKeyEvent(keyCode: 8, modifiers: [.command], charactersIgnoringModifiers: "с")
        let russianZ = makeKeyEvent(keyCode: 6, modifiers: [.command, .shift], charactersIgnoringModifiers: "Я")
        XCTAssertEqual(CommandKeyResolver.commandKey(for: russianC, layout: russian), "c")
        XCTAssertEqual(CommandKeyResolver.commandKey(for: russianZ, layout: russian), "z")
    }

    func testResultCardCommandMapsLayoutIndependently() throws {
        let us = try layout("com.apple.keylayout.US")
        let french = try layout("com.apple.keylayout.French")
        let dvorak = try layout("com.apple.keylayout.Dvorak")
        let russian = try layout("com.apple.keylayout.Russian")

        let usCases: [(UInt16, NSEvent.ModifierFlags, ResultCardCommand?)] = [
            (8, [.command], .copy),
            (2, [.command], .toggleDiff),
            (1, [.command], .save),
            (6, [.command], .stepVersion(-1)),
            (6, [.command, .shift], .stepVersion(1)),
            (8, [], nil),
            (0, [.command], nil),
        ]
        for (keyCode, modifiers, expected) in usCases {
            let event = makeKeyEvent(keyCode: keyCode, modifiers: modifiers, charactersIgnoringModifiers: "с")
            XCTAssertEqual(ResultCardCommand(event: event, layout: us), expected, "US keyCode \(keyCode)")
        }

        let frenchZ = makeKeyEvent(keyCode: 13, modifiers: [.command], charactersIgnoringModifiers: "w")
        XCTAssertEqual(ResultCardCommand(event: frenchZ, layout: french), .stepVersion(-1))
        let frenchZRedo = makeKeyEvent(keyCode: 13, modifiers: [.command, .shift], charactersIgnoringModifiers: "W")
        XCTAssertEqual(ResultCardCommand(event: frenchZRedo, layout: french), .stepVersion(1))
        let frenchWrongKey = makeKeyEvent(keyCode: 6, modifiers: [.command], charactersIgnoringModifiers: "z")
        XCTAssertNil(ResultCardCommand(event: frenchWrongKey, layout: french))

        let dvorakC = makeKeyEvent(keyCode: 34, modifiers: [.command], charactersIgnoringModifiers: "i")
        let dvorakD = makeKeyEvent(keyCode: 4, modifiers: [.command], charactersIgnoringModifiers: "h")
        let dvorakS = makeKeyEvent(keyCode: 41, modifiers: [.command], charactersIgnoringModifiers: ";")
        let dvorakZ = makeKeyEvent(keyCode: 44, modifiers: [.command], charactersIgnoringModifiers: "/")
        XCTAssertEqual(ResultCardCommand(event: dvorakC, layout: dvorak), .copy)
        XCTAssertEqual(ResultCardCommand(event: dvorakD, layout: dvorak), .toggleDiff)
        XCTAssertEqual(ResultCardCommand(event: dvorakS, layout: dvorak), .save)
        XCTAssertEqual(ResultCardCommand(event: dvorakZ, layout: dvorak), .stepVersion(-1))
        XCTAssertNil(ResultCardCommand(event: makeKeyEvent(keyCode: 8, modifiers: [.command]), layout: dvorak))

        let russianS = makeKeyEvent(keyCode: 1, modifiers: [.command], charactersIgnoringModifiers: "ы")
        let russianCopy = makeKeyEvent(keyCode: 8, modifiers: [.command], charactersIgnoringModifiers: "с")
        let russianZ = makeKeyEvent(keyCode: 6, modifiers: [.command, .shift], charactersIgnoringModifiers: "Я")
        XCTAssertEqual(ResultCardCommand(event: russianS, layout: russian), .save)
        XCTAssertEqual(ResultCardCommand(event: russianCopy, layout: russian), .copy)
        XCTAssertEqual(ResultCardCommand(event: russianZ, layout: russian), .stepVersion(1))
    }

    func testPaletteDigitRowResolvesAZERTYDigitKey() throws {
        let french = try layout("com.apple.keylayout.French")
        let dvorak = try layout("com.apple.keylayout.Dvorak")

        // On AZERTY the top-row digit keys need Shift, so the unshifted character is "&".
        let frenchOne = makeKeyEvent(keyCode: 18, modifiers: [.command], charactersIgnoringModifiers: "&")
        XCTAssertEqual(PopupSearchView.commandDigitRow(for: frenchOne, layout: french), 1)
        let frenchTwo = makeKeyEvent(keyCode: 19, modifiers: [.command], charactersIgnoringModifiers: "é")
        XCTAssertEqual(PopupSearchView.commandDigitRow(for: frenchTwo, layout: french), 2)
        let frenchShiftOne = makeKeyEvent(keyCode: 18, modifiers: [.command, .shift], charactersIgnoringModifiers: "1")
        XCTAssertNil(PopupSearchView.commandDigitRow(for: frenchShiftOne, layout: french))

        let dvorakNine = makeKeyEvent(keyCode: 25, modifiers: [.command], charactersIgnoringModifiers: "9")
        XCTAssertEqual(PopupSearchView.commandDigitRow(for: dvorakNine, layout: dvorak), 9)
        let dvorakZero = makeKeyEvent(keyCode: 29, modifiers: [.command], charactersIgnoringModifiers: "0")
        XCTAssertNil(PopupSearchView.commandDigitRow(for: dvorakZero, layout: dvorak))
    }

    func testBarDigitResolverUsesLayoutTranslationAndKeypadFallback() throws {
        let french = try layout("com.apple.keylayout.French")
        let russian = try layout("com.apple.keylayout.Russian")

        let frenchShiftOne = makeKeyEvent(keyCode: 18, modifiers: [.command, .shift], charactersIgnoringModifiers: "&")
        XCTAssertEqual(PopupKeyboardDigitResolver.digit(for: frenchShiftOne, layout: french), 1)
        let russianShiftTwo = makeKeyEvent(keyCode: 19, modifiers: [.command, .shift], charactersIgnoringModifiers: "2")
        XCTAssertEqual(PopupKeyboardDigitResolver.digit(for: russianShiftTwo, layout: russian), 2)
        let numericPadThree = makeKeyEvent(keyCode: 85, modifiers: [.command], charactersIgnoringModifiers: "")
        XCTAssertEqual(PopupKeyboardDigitResolver.digit(for: numericPadThree, layout: french), 3)
        let optionOne = makeKeyEvent(keyCode: 18, modifiers: [.command, .option], charactersIgnoringModifiers: "1")
        XCTAssertNil(PopupKeyboardDigitResolver.digit(for: optionOne, layout: french))
    }
}
