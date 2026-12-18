import AppKit
import XCTest
@testable import OpenSelection

final class PasteboardCopySafetyTests: XCTestCase {
    func testAccessPolicyDeniesAndUnconfiguredStates() {
        XCTAssertTrue(PasteboardAccessPolicy(read: { .denied }).deniesReads)
        XCTAssertFalse(PasteboardAccessPolicy(read: { .allowed }).deniesReads)
        XCTAssertFalse(PasteboardAccessPolicy(read: { .asks }).deniesReads)
        XCTAssertFalse(PasteboardAccessPolicy(read: { .unknown }).deniesReads)
        XCTAssertFalse(PasteboardAccessPolicy(read: { .unconfigured }).deniesReads)
        XCTAssertTrue(PasteboardAccessPolicy(read: { .unconfigured }).isUnconfigured)
        XCTAssertFalse(PasteboardAccessPolicy(read: { .unknown }).isUnconfigured)
    }

    func testOnlySlowOrPromisedTypesAreRefused() {
        XCTAssertTrue(PasteboardCopySafety.containsSlowType([NSPasteboard.PasteboardType("public.rtfd")]))
        XCTAssertTrue(PasteboardCopySafety.containsSlowType([NSPasteboard.PasteboardType("public.pdf")]))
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
    func testAutomaticVsExplicitSafetyAndSnapshotGate() async {
        let board = NSPasteboard(name: NSPasteboard.Name("OpenSelectionTests-CopySafety-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }

        board.clearContents()
        board.setString("plain", forType: .string)
        XCTAssertTrue(PasteboardCopySafety.canSnapshot(board))
        XCTAssertTrue(PasteboardSnapshot.canCapture(board))
        XCTAssertNotNil(PasteboardSnapshot.captureIfSafe(board))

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
        XCTAssertFalse(PasteboardSnapshot.canCapture(board))
        XCTAssertNil(PasteboardSnapshot.captureIfSafe(board))

        let autoDecision = PasteboardCopySafety.evaluateCaptureSafety(
            mode: .automatic,
            access: PasteboardAccessPolicy(read: { .allowed }),
            pasteboard: board
        )
        XCTAssertFalse(autoDecision.allowsCapture)

        let explicitDecision = PasteboardCopySafety.evaluateCaptureSafety(
            mode: .explicit,
            access: PasteboardAccessPolicy(read: { .allowed }),
            pasteboard: board
        )
        XCTAssertTrue(explicitDecision.allowsCapture)

        let deniedDecision = PasteboardCopySafety.evaluateCaptureSafety(
            mode: .explicit,
            access: PasteboardAccessPolicy(read: { .denied }),
            pasteboard: board
        )
        XCTAssertEqual(deniedDecision, .deniedByAccessPolicy)

        var autoTriggered = false
        let autoEngine = PasteboardCopyEngine(
            isCopyAuthorized: { true },
            pasteboardAccess: PasteboardAccessPolicy(read: { .allowed }),
            safetyPolicy: .automatic
        )
        let autoResponse = await autoEngine.captureResponse(pasteboard: board) {
            autoTriggered = true
        }
        XCTAssertEqual(autoResponse.status, .slowPasteboard)
        XCTAssertFalse(autoTriggered)

        var explicitTriggered = false
        let explicitEngine = PasteboardCopyEngine(
            isCopyAuthorized: { true },
            pasteboardAccess: PasteboardAccessPolicy(read: { .allowed }),
            safetyPolicy: .explicit
        )
        let explicitResponse = await explicitEngine.captureResponse(
            pasteboard: board,
            priority: .userAction
        ) {
            explicitTriggered = true
            board.clearContents()
            board.setString("Explicit copy", forType: .string)
        }
        XCTAssertEqual(explicitResponse.status, .selection)
        XCTAssertTrue(explicitTriggered)
    }
}
