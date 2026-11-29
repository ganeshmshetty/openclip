import AppKit
import XCTest
@testable import OpenClip

final class PasteboardCopySafetyTests: XCTestCase {
    func testOnlySlowOrPromisedTypesAreRefused() {
        XCTAssertTrue(PasteboardCopySafety.containsSlowType([
            NSPasteboard.PasteboardType("com.apple.flat-rtfd")
        ]))
        XCTAssertTrue(PasteboardCopySafety.containsSlowType([
            NSPasteboard.PasteboardType("public.tiff")
        ]))
        XCTAssertTrue(PasteboardCopySafety.containsSlowType([
            NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content")
        ]))
        XCTAssertFalse(PasteboardCopySafety.containsSlowType([
            .string, .html, .rtf, .fileURL
        ]))
    }

    @MainActor
    func testCanSnapshotReadsDeclaredTypesOnly() {
        let board = NSPasteboard(name: NSPasteboard.Name("OpenClipTests-CopySafety-\(UUID().uuidString)"))
        board.clearContents()
        board.setString("plain text", forType: .string)
        XCTAssertTrue(PasteboardCopySafety.canSnapshot(board))

        board.clearContents()
        let item = NSPasteboardItem()
        item.setData(Data([0x00]), forType: NSPasteboard.PasteboardType("com.apple.flat-rtfd"))
        board.writeObjects([item])
        XCTAssertFalse(PasteboardCopySafety.canSnapshot(board))
    }
}
