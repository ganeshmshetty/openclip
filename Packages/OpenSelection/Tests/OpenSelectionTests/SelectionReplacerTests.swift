// SelectionReplacerTests.swift
// OpenSelectionTests
import AppKit
import OpenSelectionCore
import XCTest
@testable import OpenSelection

final class SelectionReplacerTests: XCTestCase {
    private var uniquePasteboardName: NSPasteboard.Name!
    private var testPasteboard: NSPasteboard!

    private final class ReplacerTestBox: @unchecked Sendable {
        var keyPosted: Bool = false
        var postedKeyCode: CGKeyCode?
        var postedFlags: CGEventFlags?
        var activated: Bool = false
        var pasteboard: NSPasteboard?
    }

    override func setUp() {
        super.setUp()
        uniquePasteboardName = NSPasteboard.Name("com.openselection.test.replacer.\(UUID().uuidString)")
        testPasteboard = NSPasteboard(name: uniquePasteboardName)
        testPasteboard.clearContents()
    }

    override func tearDown() {
        testPasteboard.releaseGlobally()
        super.tearDown()
    }

    @MainActor
    func testDirectAXReplacementSucceedsWithoutPasteboardMutation() async throws {
        testPasteboard.setString("original", forType: .string)
        let box = ReplacerTestBox()

        let dummyApp = NSRunningApplication.current
        let replacer = SelectionReplacer(
            configuration: .default,
            pasteboard: testPasteboard,
            focusedElementProvider: { _ in AXUIElementCreateSystemWide() },
            directAXReplacer: { _, _, _ in true },
            keyPoster: { _, _ in box.keyPosted = true },
            appActivator: { _ in },
            targetActiveChecker: { _ in true }
        )

        try await replacer.replace(with: .plain("replacement"), in: dummyApp)

        XCTAssertFalse(box.keyPosted, "Direct AX replacement should not synthesize keystrokes")
        XCTAssertEqual(testPasteboard.string(forType: .string), "original", "Pasteboard should remain untouched")
    }

    @MainActor
    func testPasteboardFallbackDeliversTransientAndRestores() async throws {
        testPasteboard.setString("original", forType: .string)
        let box = ReplacerTestBox()

        let dummyApp = NSRunningApplication.current
        let config = InternalConfiguration(
            restoreDelay: 0.05,
            pasteVirtualKey: 0x09
        )

        let replacer = SelectionReplacer(
            configuration: config,
            pasteboard: testPasteboard,
            directAXReplacer: { _, _, _ in false },
            keyPoster: { keyCode, flags in
                box.postedKeyCode = keyCode
                box.postedFlags = flags
            },
            appActivator: { _ in box.activated = true },
            targetActiveChecker: { _ in true },
            canPasteProvider: { _ in true }
        )

        try await replacer.replace(with: .plain("transient text"), in: dummyApp, options: ReplaceOptions(restorePasteboard: true))

        XCTAssertTrue(box.activated)
        XCTAssertEqual(box.postedKeyCode, 0x09)
        XCTAssertTrue(box.postedFlags?.contains(.maskCommand) ?? false)
        XCTAssertEqual(testPasteboard.string(forType: .string), "original", "Pasteboard should be restored to original")
    }

    @MainActor
    func testPasteboardFallbackWithoutRestorePreservesWrittenContent() async throws {
        testPasteboard.setString("original", forType: .string)

        let dummyApp = NSRunningApplication.current
        let config = InternalConfiguration(
            restoreDelay: 0.05,
            pasteVirtualKey: 0x09
        )

        let replacer = SelectionReplacer(
            configuration: config,
            pasteboard: testPasteboard,
            directAXReplacer: { _, _, _ in false },
            keyPoster: { _, _ in },
            appActivator: { _ in },
            targetActiveChecker: { _ in true },
            canPasteProvider: { _ in true }
        )

        try await replacer.replace(with: .plain("permanent text"), in: dummyApp, options: ReplaceOptions(restorePasteboard: false))

        XCTAssertEqual(testPasteboard.string(forType: .string), "permanent text")
    }

    @MainActor
    func testPasteboardRestorationSkippedIfClipboardMutatedDuringDelivery() async throws {
        testPasteboard.setString("original", forType: .string)

        let dummyApp = NSRunningApplication.current
        let config = InternalConfiguration(
            restoreDelay: 0.05,
            pasteVirtualKey: 0x09
        )

        let box = ReplacerTestBox()
        box.pasteboard = testPasteboard

        let replacer = SelectionReplacer(
            configuration: config,
            pasteboard: testPasteboard,
            directAXReplacer: { _, _, _ in false },
            keyPoster: { _, _ in
                box.pasteboard?.clearContents()
                box.pasteboard?.setString("user copied this mid-flight", forType: .string)
            },
            appActivator: { _ in },
            targetActiveChecker: { _ in true },
            canPasteProvider: { _ in true }
        )

        try await replacer.replace(with: .plain("transient text"), in: dummyApp, options: ReplaceOptions(restorePasteboard: true))

        XCTAssertEqual(testPasteboard.string(forType: .string), "user copied this mid-flight")
    }

    @MainActor
    func testPasteboardDeliveryWorksWithoutTargetApplication() async throws {
        let replacer = SelectionReplacer(
            configuration: InternalConfiguration(restoreDelay: 0.01),
            pasteboard: testPasteboard,
            directAXReplacer: { _, _, _ in false },
            keyPoster: { _, _ in },
            appActivator: { _ in },
            targetActiveChecker: { _ in true },
            canPasteProvider: { _ in true }
        )

        try await replacer.replace(with: .plain("no app text"), in: nil, options: ReplaceOptions(restorePasteboard: false))
        XCTAssertEqual(testPasteboard.string(forType: .string), "no app text")
    }

    @MainActor
    func testRichReplacementWritesMultipleTypesAndMatchStyleFlags() async throws {
        let box = ReplacerTestBox()
        let replacer = SelectionReplacer(
            configuration: InternalConfiguration(restoreDelay: 0.01),
            pasteboard: testPasteboard,
            directAXReplacer: { _, _, _ in false },
            keyPoster: { code, flags in
                box.postedKeyCode = code
                box.postedFlags = flags
            },
            appActivator: { _ in },
            targetActiveChecker: { _ in true },
            canPasteProvider: { _ in true }
        )

        let content = RichText(
            html: "<p>Plain Text</p>",
            rtf: Data("{\\rtf1 Plain Text}".utf8)
        )
        try await replacer.replace(
            with: .rich(plainText: "Plain Text", content: content),
            in: nil,
            options: ReplaceOptions(matchStyle: true, restorePasteboard: false)
        )

        XCTAssertEqual(testPasteboard.string(forType: .string), "Plain Text")
        XCTAssertEqual(testPasteboard.string(forType: .html), "<p>Plain Text</p>")
        XCTAssertNotNil(testPasteboard.data(forType: .rtf))
        XCTAssertTrue(box.postedFlags?.contains(.maskAlternate) ?? false)
        XCTAssertTrue(box.postedFlags?.contains(.maskShift) ?? false)
        XCTAssertTrue(box.postedFlags?.contains(.maskCommand) ?? false)
    }

    @MainActor
    func testRichReplacementPreservesHighBitRTFBytes() async throws {
        let replacer = SelectionReplacer(
            configuration: InternalConfiguration(restoreDelay: 0.01),
            pasteboard: testPasteboard,
            directAXReplacer: { _, _, _ in false },
            keyPoster: { _, _ in },
            appActivator: { _ in },
            targetActiveChecker: { _ in true },
            canPasteProvider: { _ in true }
        )

        let rawBytes = Data([0x7B, 0x5C, 0x72, 0x74, 0x66, 0x31, 0x20, 0x63, 0x61, 0x66, 0xE9, 0x7D])
        try await replacer.replace(
            with: .rich(plainText: "Plain", content: RichText(rtf: rawBytes)),
            in: nil,
            options: ReplaceOptions(restorePasteboard: false)
        )

        let written = try XCTUnwrap(testPasteboard.data(forType: .rtf))
        XCTAssertEqual(written, rawBytes)
    }

    @MainActor
    func testReplacementWritesFlavorsVerbatim() async throws {
        let replacer = SelectionReplacer(
            configuration: InternalConfiguration(restoreDelay: 0.01),
            pasteboard: testPasteboard,
            directAXReplacer: { _, _, _ in false },
            keyPoster: { _, _ in },
            appActivator: { _ in },
            targetActiveChecker: { _ in true },
            canPasteProvider: { _ in true }
        )
        let proprietaryType = NSPasteboard.PasteboardType("com.apple.notes.richtext")
        let proprietaryData = Data([0x00, 0x01, 0xFE, 0xFF])
        let flavors = [
            PasteboardFlavor(type: "public.rtf", data: Data("{\\rtf1 x}".utf8)),
            PasteboardFlavor(type: proprietaryType.rawValue, data: proprietaryData)
        ]

        try await replacer.replace(
            with: .rich(plainText: "ignored", content: RichText(flavors: flavors)),
            in: nil,
            options: ReplaceOptions(restorePasteboard: false)
        )

        XCTAssertEqual(testPasteboard.data(forType: proprietaryType), proprietaryData)
        XCTAssertEqual(testPasteboard.data(forType: .rtf), Data("{\\rtf1 x}".utf8))
    }

    @MainActor
    func testCapturedSelectionReconstructsParagraphsFromHTML() {
        let singleLineText = "Paragraph 1 Paragraph 2"
        let html = "<p>Paragraph 1</p><p>Paragraph 2</p>"
        let captured = CapturedSelection(text: singleLineText, html: html)
        let normalized = captured.normalizedText()
        XCTAssertTrue(normalized.contains("\n"), "Normalized text should restore newlines from HTML")
    }

    @MainActor
    func testCapturedSelectionReconstructsParagraphsFromRTFWhenHTMLMissing() {
        let singleLineText = "Paragraph 1 Paragraph 2"
        let rtf = Data("{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}\\f0\\fs24 Paragraph 1\\par Paragraph 2}".utf8)
        let captured = CapturedSelection(text: singleLineText, rtfData: rtf)
        let normalized = captured.normalizedText()
        XCTAssertNotEqual(normalized, singleLineText, "Normalized text should be reconstructed from RTF")
        XCTAssertTrue(normalized.contains("\n"), "Normalized text should restore paragraph breaks from RTF")
    }

    @MainActor
    func testRapidPastesConsumeTheirOwnPayloadsDuringDeliveryWindows() async throws {
        let board = testPasteboard!
        board.setString("original", forType: .string)
        let firstPosted = expectation(description: "first paste posted")
        let consumed = expectation(description: "both external pastes consumed")
        consumed.expectedFulfillmentCount = 2
        var payloads: [String] = []
        var posts = 0
        let replacer = SelectionReplacer(
            configuration: InternalConfiguration(restoreDelay: 0.06),
            coordinator: PasteboardCoordinator(),
            pasteboard: board,
            focusedElementProvider: { _ in nil },
            directAXReplacer: { _, _, _ in false },
            keyPoster: { _, _ in
                posts += 1
                if posts == 1 { firstPosted.fulfill() }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 20_000_000)
                    payloads.append(board.string(forType: .string) ?? "missing")
                    consumed.fulfill()
                }
            },
            appActivator: { _ in },
            targetActiveChecker: { _ in true },
            canPasteProvider: { _ in true }
        )
        let first = Task { try await replacer.replace(with: .plain("one"), in: .current) }
        await fulfillment(of: [firstPosted], timeout: 1)
        let second = Task { try await replacer.replace(with: .plain("two"), in: .current) }
        try await first.value
        try await second.value
        await fulfillment(of: [consumed], timeout: 1)
        XCTAssertEqual(payloads, ["one", "two"])
        XCTAssertEqual(board.string(forType: .string), "original")
    }

    @MainActor
    func testFailedActivationLeavesBaselineAndDoesNotPost() async {
        testPasteboard.setString("original", forType: .string)
        let baselineCount = testPasteboard.changeCount
        var posted = false
        let replacer = SelectionReplacer(
            pasteboard: testPasteboard,
            focusedElementProvider: { _ in nil },
            directAXReplacer: { _, _, _ in false },
            keyPoster: { _, _ in posted = true },
            appActivator: { _ in },
            targetActiveChecker: { _ in false },
            canPasteProvider: { _ in true }
        )
        do {
            try await replacer.replace(with: .plain("payload"), in: .current)
            XCTFail("Expected target failure")
        } catch OpenSelectionError.targetUnavailable { } catch {
            XCTFail("Unexpected error \(error)")
        }
        XCTAssertFalse(posted)
        XCTAssertEqual(testPasteboard.changeCount, baselineCount)
        XCTAssertEqual(testPasteboard.string(forType: .string), "original")
    }

    @MainActor
    func testCancelledCaptureDrainsPostedCopyBeforePaste() async throws {
        let board = testPasteboard!
        board.setString("original", forType: .string)
        let pbCoordinator = PasteboardCoordinator()
        let copyPosted = expectation(description: "copy posted")
        var pasted: String?
        let capture = Task { @MainActor in
            await PasteboardCopyEngine(coordinator: pbCoordinator, isCopyAuthorized: { true }).capture(pasteboard: board, timeout: 0.15) {
                copyPosted.fulfill()
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 20_000_000)
                    board.clearContents(); board.setString("late copy", forType: .string)
                }
            }
        }
        await fulfillment(of: [copyPosted], timeout: 1)
        capture.cancel()
        let replacer = SelectionReplacer(
            configuration: InternalConfiguration(restoreDelay: 0.03),
            coordinator: pbCoordinator,
            pasteboard: board,
            focusedElementProvider: { _ in nil },
            directAXReplacer: { _, _, _ in false },
            keyPoster: { _, _ in pasted = board.string(forType: .string) },
            appActivator: { _ in },
            targetActiveChecker: { _ in true },
            canPasteProvider: { _ in true }
        )
        try await replacer.replace(with: .plain("paste payload"), in: .current)
        let captured = await capture.value
        XCTAssertNil(captured)
        XCTAssertEqual(pasted, "paste payload")
        XCTAssertEqual(board.string(forType: .string), "original")
    }

    @MainActor
    func testBoundedDirectAXReplaceDistinguishesTimeoutBeforeAndDuringWrite() async {
        let runner = AXDeadlineRunner(label: "com.openselection.test-ax-replace")

        let beforeWrite = await SelectionReplacer.runBoundedDirectAXReplace(
            runner: runner,
            timeout: 0.02,
            maxConcurrent: 2
        ) { _, beginWrite in
            Thread.sleep(forTimeInterval: 0.06)
            XCTAssertFalse(beginWrite(), "Timed-out runner must abort before mutating AX attribute")
            return nil
        }
        XCTAssertEqual(beforeWrite, .notReplaced)

        let duringWrite = await SelectionReplacer.runBoundedDirectAXReplace(
            runner: runner,
            timeout: 0.02,
            maxConcurrent: 2
        ) { _, beginWrite in
            guard beginWrite() else { return nil }
            Thread.sleep(forTimeInterval: 0.06)
            return true
        }
        XCTAssertEqual(duringWrite, .unknownInFlight)
    }

    @MainActor
    func testUnknownInFlightAXReplaceDoesNotPostPasteFallback() async throws {
        testPasteboard.setString("original", forType: .string)
        var posted = false
        let replacer = SelectionReplacer(
            pasteboard: testPasteboard,
            boundedDirectAXReplacer: { _, _ in .unknownInFlight },
            keyPoster: { _, _ in posted = true },
            appActivator: { _ in },
            targetActiveChecker: { _ in true }
        )

        try await replacer.replace(with: .plain("replacement"), in: .current)
        XCTAssertFalse(posted, "Ambiguous in-flight AX write must not fall back to Cmd+V")
        XCTAssertEqual(testPasteboard.string(forType: .string), "original")
    }

    @MainActor
    func testReplaceThrowsCommandUnavailableWhenPasteabilityIsFalseWithoutTouchingPasteboard() async {
        testPasteboard.setString("original", forType: .string)
        let baselineCount = testPasteboard.changeCount
        var posted = false
        var activated = false
        let replacer = SelectionReplacer(
            pasteboard: testPasteboard,
            focusedElementProvider: { _ in nil },
            directAXReplacer: { _, _, _ in false },
            keyPoster: { _, _ in posted = true },
            appActivator: { _ in activated = true },
            targetActiveChecker: { _ in true },
            canPasteProvider: { _ in false }
        )

        do {
            try await replacer.replace(with: .plain("replacement"), in: .current)
            XCTFail("Expected OpenSelectionError.commandUnavailable")
        } catch OpenSelectionError.commandUnavailable {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertFalse(posted)
        XCTAssertFalse(activated)
        XCTAssertEqual(testPasteboard.changeCount, baselineCount)
        XCTAssertEqual(testPasteboard.string(forType: .string), "original")
    }

    @MainActor
    func testReplaceThrowsCommandUnavailableWhenPasteProbeReturnsFalse() async {
        testPasteboard.setString("original", forType: .string)
        let baselineCount = testPasteboard.changeCount
        var posted = false
        let replacer = SelectionReplacer(
            pasteboard: testPasteboard,
            focusedElementProvider: { _ in nil },
            directAXReplacer: { _, _, _ in false },
            keyPoster: { _, _ in posted = true },
            appActivator: { _ in },
            targetActiveChecker: { _ in true },
            pasteProbe: PasteAvailabilityProbe(lookup: { _ in false })
        )

        do {
            try await replacer.replace(with: .plain("replacement"), in: .current)
            XCTFail("Expected OpenSelectionError.commandUnavailable")
        } catch OpenSelectionError.commandUnavailable {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertFalse(posted)
        XCTAssertEqual(testPasteboard.changeCount, baselineCount)
        XCTAssertEqual(testPasteboard.string(forType: .string), "original")
    }

    func testDenyPasteCatalogAppsReportAllowsPasteFalse() {
        XCTAssertEqual(AppCatalog.allowsPaste(for: TargetApp(bundleID: "com.apple.Terminal")), false)
        XCTAssertEqual(AppCatalog.allowsPaste(for: TargetApp(bundleID: "com.googlecode.iterm2")), false)
        XCTAssertEqual(AppCatalog.allowsPaste(for: TargetApp(bundleID: "com.mitchellh.ghostty")), false)
        XCTAssertNil(AppCatalog.allowsPaste(for: TargetApp(bundleID: "com.apple.TextEdit")))
    }
}
