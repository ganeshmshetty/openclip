import AppKit
import OpenSelection
import XCTest
@testable import OpenClip

final class PasteboardCopySafetyTests: XCTestCase {
    func testOnlySlowOrPromisedTypesAreRefused() {
        XCTAssertTrue(PasteboardCopySafety.containsSlowType([
            NSPasteboard.PasteboardType("public.rtfd")
        ]))
        XCTAssertTrue(PasteboardCopySafety.containsSlowType([
            NSPasteboard.PasteboardType("public.pdf")
        ]))
        XCTAssertTrue(PasteboardCopySafety.containsSlowType([
            NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content")
        ]))
        XCTAssertFalse(PasteboardCopySafety.containsSlowType([
            .string, .html, .rtf, .fileURL,
            NSPasteboard.PasteboardType("com.apple.flat-rtfd"),
            NSPasteboard.PasteboardType("public.png"),
            NSPasteboard.PasteboardType("public.tiff"),
            NSPasteboard.PasteboardType("public.jpeg"),
            NSPasteboard.PasteboardType("public.heic"),
            NSPasteboard.PasteboardType("NSFilenamesPboardType")
        ]))
    }

    @MainActor
    func testCanSnapshotAllowsRasterImagesAndRefusesPromisedOrRTFD() {
        let board = NSPasteboard(name: NSPasteboard.Name("OpenClipTests-CopySafety-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }

        board.clearContents()
        board.setString("plain text", forType: .string)
        XCTAssertTrue(PasteboardCopySafety.canSnapshot(board))

        board.clearContents()
        let pngItem = NSPasteboardItem()
        pngItem.setData(Data([0x89, 0x50, 0x4E, 0x47]), forType: NSPasteboard.PasteboardType("public.png"))
        pngItem.setData(Data([0x49, 0x49, 0x2A, 0x00]), forType: NSPasteboard.PasteboardType("public.tiff"))
        board.writeObjects([pngItem])
        XCTAssertTrue(PasteboardCopySafety.canSnapshot(board))

        board.clearContents()
        let rtfdItem = NSPasteboardItem()
        rtfdItem.setData(Data([0x00]), forType: NSPasteboard.PasteboardType("public.rtfd"))
        board.writeObjects([rtfdItem])
        XCTAssertFalse(PasteboardCopySafety.canSnapshot(board))
    }

    @MainActor
    func testExplicitCopyBypassesSlowTypesButHonorsDeniedReads() {
        let board = NSPasteboard(name: NSPasteboard.Name("OpenClipTests-ExplicitSafety-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }

        board.clearContents()
        let rtfdItem = NSPasteboardItem()
        rtfdItem.setData(Data([0x00]), forType: NSPasteboard.PasteboardType("public.rtfd"))
        board.writeObjects([rtfdItem])

        var didLogDenied = false
        var didLogSlow = false
        XCTAssertTrue(
            PasteboardCopySafety.evaluateExplicitCopyEligibility(
                access: PasteboardAccessPolicy(read: { .allowed }),
                pasteboard: board,
                didLogDenied: &didLogDenied,
                didLogSlow: &didLogSlow
            )
        )
        XCTAssertTrue(didLogSlow)
        XCTAssertFalse(didLogDenied)

        didLogSlow = false
        XCTAssertFalse(
            PasteboardCopySafety.evaluateExplicitCopyEligibility(
                access: PasteboardAccessPolicy(read: { .denied }),
                pasteboard: board,
                didLogDenied: &didLogDenied,
                didLogSlow: &didLogSlow
            )
        )
        XCTAssertTrue(didLogDenied)
        XCTAssertFalse(didLogSlow)
    }
}
