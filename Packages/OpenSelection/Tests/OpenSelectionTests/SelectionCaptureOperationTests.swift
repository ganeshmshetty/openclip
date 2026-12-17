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

        let result = try await operation.capture(
            sourcePID: 99999,
            bundleIdentifier: "md.obsidian",
            useMenuCopy: false,
            isSelectionCurrent: { true }
        )
        XCTAssertEqual(result.text, "Styled text")
        XCTAssertEqual(result.html, "<b>Styled text</b>")
        XCTAssertTrue(result.rtf?.contains("\\rtf") == true)
        XCTAssertEqual(board.string(forType: .string), "User clipboard")
    }

    func testCaptureThrowsOverlayPresentAndSourceUnavailable() async throws {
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
        do {
            _ = try await overlayOp.capture(sourcePID: 99999, bundleIdentifier: nil, useMenuCopy: false)
            XCTFail("Expected copyOverlayPresent")
        } catch let error as SelectionCaptureError {
            XCTAssertEqual(error, .copyOverlayPresent)
        }

        let staleOp = SelectionCaptureOperation(
            frontmostPID: { 12345 },
            activateSource: { _ in true },
            pasteboard: board,
            postCopy: {},
            isOverlayPresent: { false },
            pasteboardAccess: PasteboardAccessPolicy(read: { .allowed })
        )
        do {
            _ = try await staleOp.capture(sourcePID: 99999, bundleIdentifier: nil, useMenuCopy: false)
            XCTFail("Expected sourceUnavailable")
        } catch let error as SelectionCaptureError {
            XCTAssertEqual(error, .sourceUnavailable)
        }
    }

    func testKeyboardEventPosterConformsToProtocol() {
        let poster: any KeyboardEventPosting = KeyboardEventPoster.shared
        XCTAssertTrue(poster is KeyboardEventPoster)
    }
}
