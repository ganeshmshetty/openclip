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
    func testDisallowedDirectAXPastesWithoutAttemptingWrite() async throws {
        testPasteboard.setString("original", forType: .string)
        let board = testPasteboard!
        var attemptedDirectWrite = false
        var pastedText: String?
        let replacer = SelectionReplacer(
            configuration: InternalConfiguration(restoreDelay: 0.01),
            pasteboard: board,
            boundedDirectAXReplacer: { _, _ in
                attemptedDirectWrite = true
                return .replaced
            },
            keyPoster: { _, _ in pastedText = board.string(forType: .string) },
            appActivator: { _ in },
            targetActiveChecker: { _ in true }
        )

        try await replacer.replace(
            with: .plain("replacement"),
            in: .current,
            options: ReplaceOptions(allowsDirectAX: false)
        )

        XCTAssertFalse(attemptedDirectWrite)
        XCTAssertEqual(pastedText, "replacement")
        XCTAssertEqual(board.string(forType: .string), "original")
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
            targetActiveChecker: { _ in true }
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
            targetActiveChecker: { _ in true }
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
            targetActiveChecker: { _ in true }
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
            targetActiveChecker: { _ in true }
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
            targetActiveChecker: { _ in true }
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
            targetActiveChecker: { _ in true }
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
            targetActiveChecker: { _ in true }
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
        XCTAssertEqual(normalized, "Paragraph 1\nParagraph 2")
    }

    @MainActor
    func testCapturedSelectionReconstructsParagraphsFromRTFWhenHTMLMissing() {
        let singleLineText = "Paragraph 1 Paragraph 2"
        let rtf = Data("{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}\\f0\\fs24 Paragraph 1\\par Paragraph 2}".utf8)
        let captured = CapturedSelection(text: singleLineText, rtfData: rtf)
        let normalized = captured.normalizedText()
        XCTAssertEqual(normalized, "Paragraph 1\nParagraph 2")
    }

    func testCapturedSelectionNormalizationRunsWithoutMainActorIsolation() async {
        let captured = CapturedSelection(
            text: "Paragraph 1 Paragraph 2",
            html: "<p>Paragraph 1</p><p>Paragraph 2</p>",
            rtfData: Data("{\\rtf1\\ansi Paragraph 1\\par Paragraph 2}".utf8)
        )
        let app = TargetApp(bundleID: "com.apple.Safari", name: "Safari", pid: 42)

        let result = await Task.detached {
            let normalized = captured.normalizedText()
            let selection = captured.toSelection(app: app, formats: .text)
            return (normalized, selection.text, selection.rich == nil)
        }.value

        XCTAssertEqual(result.0, "Paragraph 1\nParagraph 2")
        XCTAssertEqual(result.1, "Paragraph 1\nParagraph 2")
        XCTAssertTrue(result.2)
    }

    @MainActor
    func testSingleBlockHTMLAndSingleLineRTFLeaveTextUnchanged() {
        let cases: [CapturedSelection] = [
            CapturedSelection(text: "Hello world", html: "<p>Hello world</p>"),
            CapturedSelection(text: "Hello", html: "<div>Hello</div>"),
            CapturedSelection(
                text: "Line one",
                rtfData: Data("{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}Line one}".utf8)
            )
        ]
        for captured in cases {
            XCTAssertEqual(captured.normalizedText(), captured.text)
            XCTAssertEqual(
                captured.toSelection(app: TargetApp(bundleID: "com.apple.Safari"), formats: .text).text,
                captured.text
            )
        }
    }

    @MainActor
    func testMultiParagraphHTMLReconstructsBreaksAndDecodesEntities() {
        let expected = "Paragraph 1\nParagraph 2"
        for html in [
            "<p>Paragraph 1</p><p>Paragraph 2</p>",
            "<div>Paragraph 1</div><div>Paragraph 2</div>",
            "<style>p { color: red }</style><p>Paragraph 1</p><p>Paragraph 2</p>",
            "<script>const x = '<br>';</script><p>Paragraph 1</p><p>Paragraph 2</p>"
        ] {
            let captured = CapturedSelection(text: "Paragraph 1 Paragraph 2", html: html)
            XCTAssertEqual(captured.normalizedText(), expected, html)
        }

        let br = CapturedSelection(text: "Line 1 Line 2", html: "<p>Line 1<br>Line 2</p>")
        XCTAssertEqual(br.normalizedText(), "Line 1\nLine 2")

        let entities = CapturedSelection(
            text: "Hello & world <3",
            html: "<p>Hello &amp; <b>world</b></p><p>Next &lt;3&gt; &#39;quoted&#39;</p>"
        )
        XCTAssertEqual(entities.normalizedText(), "Hello & world\nNext <3> 'quoted'")
    }

    @MainActor
    func testMultiParagraphRTFReconstructsBreaksAndDecodesEscapes() {
        let basic = CapturedSelection(
            text: "Paragraph 1 Paragraph 2",
            rtfData: Data("{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}\\f0\\fs24 Paragraph 1\\par Paragraph 2}".utf8)
        )
        XCTAssertEqual(basic.normalizedText(), "Paragraph 1\nParagraph 2")

        let lineBreak = CapturedSelection(
            text: "Line 1 Line 2",
            rtfData: Data("{\\rtf1\\ansi Line 1\\line Line 2}".utf8)
        )
        XCTAssertEqual(lineBreak.normalizedText(), "Line 1\nLine 2")

        let escapes = CapturedSelection(
            text: "Cafe quote",
            rtfData: Data("{\\rtf1\\ansi Caf\\'e9 \\u8217?\\par caf\\u233? \\{ok\\}}".utf8)
        )
        XCTAssertEqual(escapes.normalizedText(), "Café ’\ncafé {ok}")
    }

    func testRTFOutOfRangeUnicodeEscapePreservesOriginalText() {
        let text = "Original text"
        let negative = Data("{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}\\f0 Original\\u-65537? text\\par More}".utf8)
        XCTAssertNil(RichTextNormalizer.plainText(fromRTFData: negative))
        XCTAssertEqual(CapturedSelection(text: text, rtfData: negative).normalizedText(), text)

        let oversized = Data("{\\rtf1\\ansi Bad\\u70000?\\par More}".utf8)
        XCTAssertNil(RichTextNormalizer.plainText(fromRTFData: oversized))
        XCTAssertEqual(CapturedSelection(text: text, rtfData: oversized).normalizedText(), text)
    }

    func testRTFDecodesUTF16SurrogatePairs() {
        let rtf = Data("{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}\\f0 \\u-10179?\\u-8704?\\par Next}".utf8)
        XCTAssertEqual(RichTextNormalizer.plainText(fromRTFData: rtf), "😀\nNext")
        XCTAssertEqual(CapturedSelection(text: "Face Next", rtfData: rtf).normalizedText(), "😀\nNext")
    }

    func testRTFFallbackSkipHonorsUcAndGroupScope() {
        func rtf(_ body: String) -> Data {
            Data("{\\rtf1\\ansi \(body)}".utf8)
        }
        XCTAssertEqual(RichTextNormalizer.plainText(fromRTFData: rtf("\\u233\\'e9")), "é")
        XCTAssertEqual(RichTextNormalizer.plainText(fromRTFData: rtf("\\uc0\\u233\\'e9")), "éé")
        XCTAssertEqual(RichTextNormalizer.plainText(fromRTFData: rtf("\\uc2\\u233AB")), "é")
        XCTAssertEqual(RichTextNormalizer.plainText(fromRTFData: rtf("{\\uc0\\u233}\\'e9")), "éé")
        XCTAssertEqual(RichTextNormalizer.plainText(fromRTFData: rtf("{\\uc0}\\u233?")), "é")
        XCTAssertEqual(RichTextNormalizer.plainText(fromRTFData: rtf("\\uc0\\u233?")), "é?")
    }

    func testRTFHonorsANSICodePage() {
        let cyrillic = Data("{\\rtf1\\ansi\\ansicpg1251 \\'e8\\par Next}".utf8)
        XCTAssertEqual(RichTextNormalizer.plainText(fromRTFData: cyrillic), "и\nNext")
        XCTAssertEqual(CapturedSelection(text: "Original Next", rtfData: cyrillic).normalizedText(), "и\nNext")

        let rawBytes = Data([
            0x7B, 0x5C, 0x72, 0x74, 0x66, 0x31, 0x5C, 0x61, 0x6E, 0x73, 0x69,
            0x5C, 0x61, 0x6E, 0x73, 0x69, 0x63, 0x70, 0x67, 0x31, 0x32, 0x35, 0x31, 0x20,
            0xE8, 0x5C, 0x70, 0x61, 0x72, 0x20, 0x58, 0x7D
        ])
        XCTAssertEqual(RichTextNormalizer.plainText(fromRTFData: rawBytes), "и\nX")

        let unsupported = Data("{\\rtf1\\ansi\\ansicpg9999 \\'e8\\par Next}".utf8)
        XCTAssertNil(RichTextNormalizer.plainText(fromRTFData: unsupported))
        XCTAssertEqual(CapturedSelection(text: "Original Next", rtfData: unsupported).normalizedText(), "Original Next")
    }

    func testHTMLDecodesBroadNamedEntitiesAndRejectsUnresolved() {
        let named = CapturedSelection(
            text: "Cafe nino",
            html: "<p>Caf&eacute; &Eacute; &ntilde; &uuml; &hellip;</p><p>&mdash; &szlig;</p>"
        )
        XCTAssertEqual(named.normalizedText(), "Café É ñ ü …\n— ß")

        let unresolvedNamed = CapturedSelection(
            text: "Keep &bogus; text",
            html: "<p>Keep &bogus;</p><p>text</p>"
        )
        XCTAssertNil(RichTextNormalizer.plainText(fromHTML: "<p>Keep &bogus;</p>"))
        XCTAssertEqual(unresolvedNamed.normalizedText(), "Keep &bogus; text")

        let unresolvedNumeric = CapturedSelection(
            text: "Keep &#xZZ; text",
            html: "<p>Keep &#xZZ;</p><p>text</p>"
        )
        XCTAssertNil(RichTextNormalizer.plainText(fromHTML: "<p>Keep &#xZZ;</p>"))
        XCTAssertEqual(unresolvedNumeric.normalizedText(), "Keep &#xZZ; text")

        let literalAmpersand = CapturedSelection(
            text: "AT&T R&D",
            html: "<p>AT&T R&D</p><p>Next</p>"
        )
        XCTAssertEqual(literalAmpersand.normalizedText(), "AT&T R&D\nNext")
    }

    func testHTMLPreservesWhitespaceInsidePre() {
        let html = "<pre>a\n  b</pre><p>c</p>"
        XCTAssertEqual(RichTextNormalizer.plainText(fromHTML: html), "a\n  b\nc")
        XCTAssertEqual(CapturedSelection(text: "a b c", html: html).normalizedText(), "a\n  b\nc")
    }

    func testHTMLSeparatesAdjacentTableCells() {
        let html = "<table><tr><td>A</td><td>B</td></tr><tr><td>C</td><th>D</th></tr></table>"
        XCTAssertEqual(RichTextNormalizer.plainText(fromHTML: html), "A\tB\nC\tD")
        XCTAssertEqual(CapturedSelection(text: "A B C D", html: html).normalizedText(), "A\tB\nC\tD")
        XCTAssertEqual(RichTextNormalizer.plainText(fromHTML: "<td>A</td><td>B</td>"), "A\tB")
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
            targetActiveChecker: { _ in true }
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
            targetActiveChecker: { _ in false }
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
            targetActiveChecker: { _ in true }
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
        ) { deadline, beginWrite in
            while ContinuousClock.now < deadline {
                Thread.sleep(forTimeInterval: 0.005)
            }
            XCTAssertFalse(beginWrite(), "Timed-out runner must abort before mutating AX attribute")
            return nil
        }
        XCTAssertEqual(beforeWrite, .notReplaced)

        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let duringWrite = await SelectionReplacer.runBoundedDirectAXReplace(
            runner: runner,
            timeout: 0.1,
            maxConcurrent: 2
        ) { _, beginWrite in
            guard beginWrite() else { return nil }
            _ = release.wait(timeout: .now() + 2.0)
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
    func testReplaceSucceedsWhenInitialPasteboardIsEmptyOrNonText() async throws {
        testPasteboard.clearContents()
        var pastedText: String?
        let board = testPasteboard!
        let replacer = SelectionReplacer(
            configuration: InternalConfiguration(restoreDelay: 0.01),
            pasteboard: board,
            focusedElementProvider: { _ in nil },
            directAXReplacer: { _, _, _ in false },
            keyPoster: { _, _ in pastedText = board.string(forType: .string) },
            appActivator: { _ in },
            targetActiveChecker: { _ in true }
        )

        try await replacer.replace(with: .plain("generated text"), in: .current)
        XCTAssertEqual(pastedText, "generated text")

        let customType = NSPasteboard.PasteboardType("com.example.unsupported-blob")
        board.clearContents()
        board.setData(Data([0xDE, 0xAD, 0xBE, 0xEF]), forType: customType)
        pastedText = nil

        try await replacer.replace(with: .plain("second replacement"), in: .current)
        XCTAssertEqual(pastedText, "second replacement")
        XCTAssertEqual(board.data(forType: customType), Data([0xDE, 0xAD, 0xBE, 0xEF]))
    }

    @MainActor
    func testReplaceDoesNotBlockTerminalAppWhenInvokedExplicitly() async throws {
        final class TerminalApp: NSRunningApplication, @unchecked Sendable {
            override var bundleIdentifier: String? { "com.apple.Terminal" }
            override var processIdentifier: pid_t { 77777 }
        }
        testPasteboard.setString("original", forType: .string)
        var pastedText: String?
        let board = testPasteboard!
        let replacer = SelectionReplacer(
            configuration: InternalConfiguration(restoreDelay: 0.01),
            pasteboard: board,
            focusedElementProvider: { _ in nil },
            directAXReplacer: { _, _, _ in false },
            keyPoster: { _, _ in pastedText = board.string(forType: .string) },
            appActivator: { _ in },
            targetActiveChecker: { _ in true }
        )

        try await replacer.replace(with: .plain("override terminal paste"), in: TerminalApp())
        XCTAssertEqual(pastedText, "override terminal paste")
        XCTAssertEqual(board.string(forType: .string), "original")
    }

    func testDenyPasteCatalogAppsReportAllowsPasteFalse() {
        XCTAssertEqual(AppCatalog.allowsPaste(for: TargetApp(bundleID: "com.apple.Terminal")), false)
        XCTAssertEqual(AppCatalog.allowsPaste(for: TargetApp(bundleID: "com.googlecode.iterm2")), false)
        XCTAssertEqual(AppCatalog.allowsPaste(for: TargetApp(bundleID: "com.mitchellh.ghostty")), false)
        XCTAssertNil(AppCatalog.allowsPaste(for: TargetApp(bundleID: "com.apple.TextEdit")))
    }
}
