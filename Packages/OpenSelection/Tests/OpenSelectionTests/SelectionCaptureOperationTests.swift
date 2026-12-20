import AppKit
import XCTest
@testable import OpenSelection

@MainActor
final class SelectionCaptureOperationTests: XCTestCase {
    private func makeBoard() -> NSPasteboard {
        let board = NSPasteboard(name: .init("com.openselection.tests.capture.\(UUID().uuidString)"))
        board.setString("User clipboard", forType: .string)
        return board
    }

    func testCaptureReturnsRichContentAndRestoresClipboard() async throws {
        let board = makeBoard()
        defer { board.releaseGlobally() }

        let operation = SelectionCaptureOperation(
            frontmostPID: { 99999 },
            activateSource: { _ in true },
            pasteboard: board,
            postCopy: {
                board.clearContents()
                board.setString("Styled text", forType: .string)
                board.setString("<b>Styled text</b>", forType: .html)
            },
            isOverlayPresent: { false },
            pasteboardAccess: PasteboardAccessPolicy(read: { .allowed })
        )

        let response = await operation.capture(
            sourcePID: 99999,
            bundleIdentifier: "md.obsidian",
            useMenuCopy: false,
            isSelectionCurrent: { true }
        )
        let result = try XCTUnwrap(response.result)
        XCTAssertEqual(result.text, "Styled text")
        XCTAssertEqual(result.html, "<b>Styled text</b>")
        XCTAssertNotNil(result.rtfData)
        XCTAssertEqual(String(data: result.rtfData ?? Data(), encoding: .utf8)?.contains("\\rtf"), true)
        XCTAssertEqual(board.string(forType: .string), "User clipboard")
    }

    func testCaptureReturnsOverlayActiveAndTargetChanged() async throws {
        let board = makeBoard()
        defer { board.releaseGlobally() }

        let overlayOp = SelectionCaptureOperation(
            frontmostPID: { 99999 },
            activateSource: { _ in true },
            pasteboard: board,
            postCopy: {},
            isOverlayPresent: { true },
            pasteboardAccess: PasteboardAccessPolicy(read: { .allowed })
        )
        let overlayResponse = await overlayOp.capture(sourcePID: 99999, bundleIdentifier: nil, useMenuCopy: false)
        XCTAssertEqual(overlayResponse.status, .overlayActive)

        let staleOp = SelectionCaptureOperation(
            frontmostPID: { 12345 },
            activateSource: { _ in true },
            pasteboard: board,
            postCopy: {},
            isOverlayPresent: { false },
            pasteboardAccess: PasteboardAccessPolicy(read: { .allowed })
        )
        let staleResponse = await staleOp.capture(sourcePID: 99999, bundleIdentifier: nil, useMenuCopy: false)
        XCTAssertEqual(staleResponse.status, .targetChanged)
    }

    func testKeyboardEventPosterConformsToProtocol() {
        let poster: any KeyboardEventPosting = KeyboardEventPoster.shared
        XCTAssertTrue(poster is KeyboardEventPoster)
    }

    func testMenuCopyFallsBackToKeyboardCopyAfterWaitingForModifiers() async throws {
        let board = makeBoard()
        defer { board.releaseGlobally() }

        var events: [String] = []
        let operation = SelectionCaptureOperation(
            frontmostPID: { 99999 },
            activateSource: { _ in true },
            pasteboard: board,
            postCopy: {
                events.append("postCopy")
                board.clearContents()
                board.setString("Fallback text", forType: .string)
            },
            waitForModifiers: {
                events.append("waitForModifiers")
            },
            isOverlayPresent: { false },
            pasteboardAccess: PasteboardAccessPolicy(read: { .allowed })
        )

        // pid 99999 has no AX Edit ▸ Copy menu, so NativeCopyOperation throws and fallback runs.
        let response = await operation.capture(
            sourcePID: 99999,
            bundleIdentifier: "com.google.Chrome",
            useMenuCopy: true,
            fallbackToKeyboardCopy: true
        )
        let result = try XCTUnwrap(response.result)
        XCTAssertEqual(events, ["waitForModifiers", "postCopy"])
        XCTAssertEqual(result.text, "Fallback text")
        XCTAssertEqual(result.strategy, .keyboardCopy)
    }

    func testCaptureAllowsNonActivatingFocusedTargetOverDifferentFrontmost() async throws {
        let board = makeBoard()
        defer { board.releaseGlobally() }

        let op = SelectionCaptureOperation(
            frontmostPID: { 49533 },
            targetActiveChecker: { pid in pid == 70452 },
            activateSource: { _ in true },
            pasteboard: board,
            postCopy: {
                board.clearContents()
                board.setString("Panel rich text", forType: .string)
            },
            isOverlayPresent: { false },
            pasteboardAccess: PasteboardAccessPolicy(read: { .allowed })
        )
        let response = await op.capture(
            sourcePID: 70452,
            bundleIdentifier: "com.example.panel",
            useMenuCopy: false
        )
        let result = try XCTUnwrap(response.result)
        XCTAssertEqual(result.text, "Panel rich text")

        let lostFocusOp = SelectionCaptureOperation(
            frontmostPID: { 49533 },
            targetActiveChecker: { _ in false },
            activateSource: { _ in true },
            pasteboard: board,
            postCopy: { XCTFail("Should not post copy when non-activating target lost focus") },
            isOverlayPresent: { false },
            pasteboardAccess: PasteboardAccessPolicy(read: { .allowed })
        )
        let lostResponse = await lostFocusOp.capture(
            sourcePID: 70452,
            bundleIdentifier: "com.example.panel",
            useMenuCopy: false
        )
        XCTAssertEqual(lostResponse.status, .targetChanged)
    }
}
