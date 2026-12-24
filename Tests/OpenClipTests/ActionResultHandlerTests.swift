import XCTest
import OpenSelection
@testable import Core
@testable import OpenClip

private final class SmartEditFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var state: Bool

    init(_ initial: Bool) {
        state = initial
    }

    func set(_ value: Bool) {
        lock.lock()
        state = value
        lock.unlock()
    }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state
    }
}

private final class SmartEditEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []

    func append(_ event: String) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

@MainActor
final class ActionResultHandlerTests: XCTestCase {
    @MainActor
    private final class RecordingPoster: KeyboardEventPosting {
        var keys: [CGKeyCode] = []
        var onPost: (() -> Void)?
        func postKey(keyCode: CGKeyCode, flags: CGEventFlags) {
            keys.append(keyCode)
            onPost?()
        }
    }

    private final class SourceApp: NSRunningApplication {
        override var processIdentifier: pid_t { 99999 }
        override var bundleIdentifier: String? { "md.obsidian" }
    }

    func testCapturePickerRefusalIsNotReportedAsChangedSource() async throws {
        let board = NSPasteboard(name: .init("OpenClipNativeCopy-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("Original", forType: .string)
        let source = SourceApp()
        var copyCalled = false
        let handler = DefaultActionResultHandler(
            settingsStore: MemorySettingsStore(), pasteboard: board,
            pasteboardRestoreDelay: 0.01, copyOverlayPresent: { true },
            copyExecutor: { _, _ in copyCalled = true }
        )
        do {
            try await handler.handle(.copySelection(SelectionContext(text: "Text", sourceApp: TargetApp(source))),
                                     in: nil, targetApp: source)
            XCTFail("A capture picker must block Copy")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Finish the screen capture before copying.")
        }
        XCTAssertFalse(copyCalled)
        XCTAssertEqual(board.string(forType: .string), "Original")
    }

    func testScreenshotOverlayDetectionCoversAllKnownCaptureToolsAndIgnoresStaleBackdrop() {
        let display = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let point = CGPoint(x: 500, y: 400)

        for bundleID in [
            "com.cleanshot.app",
            "pl.maketheweb.cleanshotx",
            "cc.ffitch.shottr",
            "com.macshot.app",
            "com.Snipaste",
            "com.ch3.snipaste",
            "com.TechSmith.Snagit",
            "net.telestream.screenflow",
            "com.wulkano.kap",
            "com.x-art.Xnip",
            "com.monosnap.monosnap",
            "org.flameshot.flameshot",
            "com.skillbrains.lightshot"
        ] {
            let windows = [
                DefaultActionResultHandler.ScreenOverlayWindow(
                    ownerPID: 999,
                    ownerBundleID: bundleID,
                    layer: 100,
                    frame: display
                )
            ]
            XCTAssertTrue(
                DefaultActionResultHandler.isScreenshotOverlayPresent(windows: windows, at: point, displayBounds: display),
                "Expected \(bundleID) full-screen overlay to block Copy"
            )
        }

        let staleSystemBackdrop = [
            DefaultActionResultHandler.ScreenOverlayWindow(
                ownerPID: 999,
                ownerBundleID: "com.apple.screencaptureui",
                layer: 24,
                frame: display
            )
        ]
        XCTAssertFalse(
            DefaultActionResultHandler.isScreenshotOverlayPresent(
                windows: staleSystemBackdrop,
                at: point,
                displayBounds: display
            )
        )

        let liveSystemCapture = staleSystemBackdrop + [
            DefaultActionResultHandler.ScreenOverlayWindow(
                ownerPID: 999,
                ownerBundleID: "com.apple.screencaptureui",
                layer: 1000,
                frame: CGRect(x: 200, y: 200, width: 80, height: 80)
            )
        ]
        XCTAssertTrue(
            DefaultActionResultHandler.isScreenshotOverlayPresent(
                windows: liveSystemCapture,
                at: point,
                displayBounds: display
            )
        )
    }

    func testLiveCopyPostsNativeCommandAndLeavesSourceFormatsIntact() async throws {
        let board = NSPasteboard(name: .init("OpenClipNativeCopy-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("Old clipboard", forType: .string)
        let source = SourceApp()
        let custom = NSPasteboard.PasteboardType("com.test.obsidian-table")
        var copiedCount = 0
        var capturedOptions: CopyOptions?
        let handler = DefaultActionResultHandler(
            settingsStore: MemorySettingsStore(), pasteboard: board,
            pasteboardRestoreDelay: 0.01, copyOverlayPresent: { false },
            copyExecutor: { app, options in
                XCTAssertEqual(app.processIdentifier, source.processIdentifier)
                XCTAssertEqual(options.shouldProceed?(), true)
                capturedOptions = options
                let item = NSPasteboardItem()
                item.setString("**Bold**", forType: .string)
                item.setString("<b>Bold</b>", forType: .html)
                item.setData(Data([1, 2, 3]), forType: custom)
                board.clearContents()
                board.writeObjects([item])
                copiedCount = board.changeCount
            }
        )
        let selection = SelectionContext(text: "AX plain text", sourceApp: TargetApp(source), selectionGeneration: 12)
        try await handler.handle(.copySelection(selection), in: nil, targetApp: source,
                                 isSelectionCurrent: { $0.selectionGeneration == 12 })
        XCTAssertEqual(capturedOptions?.timeout, 0.25)
        XCTAssertEqual(capturedOptions?.preferMenuCopy, false)
        XCTAssertEqual(capturedOptions?.activateIfNeeded, true)
        XCTAssertEqual(board.changeCount, copiedCount)
        XCTAssertEqual(board.data(forType: custom), Data([1, 2, 3]))
        XCTAssertEqual(board.string(forType: .html), "<b>Bold</b>")
        XCTAssertEqual(board.string(forType: .string), "**Bold**")
    }

    func testLiveCopyRejectsSelectionChangedBeforeAndDuringCopy() async throws {
        let board = NSPasteboard(name: .init("OpenClipNativeCopy-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("Original", forType: .string)
        let source = SourceApp()
        var current = true
        var copyCalled = false
        let handler = DefaultActionResultHandler(
            settingsStore: MemorySettingsStore(), pasteboard: board,
            pasteboardRestoreDelay: 0.01, copyOverlayPresent: { false },
            copyExecutor: { _, options in
                copyCalled = true
                current = false
                if options.shouldProceed?() == false {
                    throw OpenSelectionError.targetUnavailable
                }
            }
        )
        let selection = SelectionContext(text: "Old selection", sourceApp: TargetApp(source))
        do {
            try await handler.handle(.copySelection(selection), in: nil, targetApp: source,
                                     isSelectionCurrent: { _ in current })
            XCTFail("A stale selection must not trigger Copy")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The source selection is no longer available.")
        }
        XCTAssertTrue(copyCalled)
        XCTAssertEqual(board.string(forType: .string), "Original")

        copyCalled = false
        do {
            try await handler.handle(.copySelection(selection), in: nil, targetApp: source,
                                     isSelectionCurrent: { _ in false })
            XCTFail("A stale selection must be rejected before calling copyExecutor")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The source selection is no longer available.")
        }
        XCTAssertFalse(copyCalled)
    }

    func testLiveCopyMapsOpenSelectionErrorsToLocalizedMessages() async throws {
        let source = SourceApp()
        let cases: [(OpenSelectionError, String)] = [
            (.targetUnavailable, "The source selection is no longer available."),
            (.cancelled, "The source selection is no longer available."),
            (.commandUnavailable, "The application's Copy command is unavailable."),
            (.pasteboardDenied, "The application's Copy command is unavailable."),
            (.timedOut, "The application did not confirm Copy in time."),
            (.copyBlocked, "Finish the screen capture before copying.")
        ]
        for (sdkError, expected) in cases {
            let handler = DefaultActionResultHandler(
                settingsStore: MemorySettingsStore(),
                copyOverlayPresent: { false },
                copyExecutor: { _, _ in throw sdkError }
            )
            do {
                try await handler.handle(
                    .copySelection(SelectionContext(text: "Text", sourceApp: TargetApp(source))),
                    in: nil,
                    targetApp: source
                )
                XCTFail("Expected localized error for \(sdkError)")
            } catch {
                XCTAssertEqual(error.localizedDescription, expected)
            }
        }
    }

    func testLiveCopyUsesMenuCopyAndBrowserTimeout() async throws {
        let source = SourceApp()
        var captured: CopyOptions?
        let handler = DefaultActionResultHandler(
            settingsStore: MemorySettingsStore(),
            copyOverlayPresent: { false },
            copyExecutor: { _, options in captured = options }
        )
        let selection = SelectionContext(
            text: "Text",
            sourceApp: TargetApp(bundleID: "com.apple.Safari", pid: source.processIdentifier),
            appPolicy: AppPolicyContext(useMenuCopy: true)
        )
        try await handler.handle(.copySelection(selection), in: nil, targetApp: source)
        XCTAssertEqual(captured?.preferMenuCopy, true)
        XCTAssertEqual(captured?.timeout, 0.4)
    }

    private func makeHandler(
        settingsStore: SettingsStore = MemorySettingsStore(),
        pasteboard: NSPasteboard = .general,
        dictionaryLookup: @escaping DefaultActionResultHandler.DictionaryLookup = { _ in nil },
        pasteboardRestoreDelay: TimeInterval = 0.01,
        replaceExecutor: DefaultActionResultHandler.ReplaceExecutor? = nil
    ) -> DefaultActionResultHandler {
        let defaultReplace: DefaultActionResultHandler.ReplaceExecutor = { replacement, _, _ in
            pasteboard.clearContents()
            let item = NSPasteboardItem()
            switch replacement {
            case .plain(let text):
                item.setString(text, forType: .string)
            case .rich(let plainText, let content):
                if let rtf = content.rtf { item.setData(rtf, forType: .rtf) }
                if let html = content.html { item.setString(html, forType: .html) }
                item.setString(plainText, forType: .string)
            }
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
            pasteboard.writeObjects([item])
        }
        return DefaultActionResultHandler(
            settingsStore: settingsStore,
            keyboardPoster: RecordingPoster(),
            pasteboard: pasteboard,
            dictionaryLookup: dictionaryLookup,
            pasteboardRestoreDelay: pasteboardRestoreDelay,
            appActivator: { _ in },
            targetActiveChecker: { _ in true },
            replaceExecutor: replaceExecutor ?? defaultReplace
        )
    }

    func testCopyResultHandler() async throws {
        let isolatedPasteboard = NSPasteboard(name: NSPasteboard.Name("OpenClipTest-\(UUID().uuidString)"))
        defer { isolatedPasteboard.releaseGlobally() }
        let handler = makeHandler(pasteboard: isolatedPasteboard)
        let result = ActionResult.copy("Test Copy")
        try await handler.handle(result, in: nil)

        let pasteboardText = isolatedPasteboard.string(forType: .string)
        XCTAssertEqual(pasteboardText, "Test Copy")
    }

    func testCopyDefinitionHandlerWritesLookupToPasteboard() async throws {
        let isolatedPasteboard = NSPasteboard(name: NSPasteboard.Name("OpenClipTest-\(UUID().uuidString)"))
        defer { isolatedPasteboard.releaseGlobally() }
        let handler = makeHandler(
            pasteboard: isolatedPasteboard,
            dictionaryLookup: { word in "The definition of \(word)." }
        )
        try await handler.handle(.copyDefinition("epiphany"), in: nil)

        XCTAssertEqual(isolatedPasteboard.string(forType: .string), "The definition of epiphany.")
    }

    func testCopyDefinitionHandlerThrowsWhenLookupEmpty() async throws {
        let isolatedPasteboard = NSPasteboard(name: NSPasteboard.Name("OpenClipTest-\(UUID().uuidString)"))
        defer { isolatedPasteboard.releaseGlobally() }
        let handler = makeHandler(
            pasteboard: isolatedPasteboard,
            dictionaryLookup: { _ in nil }
        )

        do {
            try await handler.handle(.copyDefinition("zzznotaword"), in: nil)
            XCTFail("Expected empty definition lookup to throw")
        } catch {
        }
        XCTAssertNil(isolatedPasteboard.string(forType: .string))
    }

    func testCopyContentHandlerWritesMultiTypePasteboard() async throws {
        let isolatedPasteboard = NSPasteboard(name: NSPasteboard.Name("OpenClipTest-\(UUID().uuidString)"))
        defer { isolatedPasteboard.releaseGlobally() }
        let handler = makeHandler(pasteboard: isolatedPasteboard)
        let payload = RichPasteboardPayload(plainText: "Plain copy", rtf: "{\\rtf1 RTF copy}", html: "<b>HTML copy</b>")
        try await handler.handle(.copyContent(payload), in: nil)

        XCTAssertEqual(isolatedPasteboard.string(forType: .string), "Plain copy")
        XCTAssertEqual(isolatedPasteboard.string(forType: .html), "<b>HTML copy</b>")
        XCTAssertEqual(isolatedPasteboard.string(forType: .rtf), "{\\rtf1 RTF copy}")
    }

    func testCopyContentHandlerWritesRawFlavorsVerbatim() async throws {
        let isolatedPasteboard = NSPasteboard(name: NSPasteboard.Name("OpenClipTest-\(UUID().uuidString)"))
        defer { isolatedPasteboard.releaseGlobally() }
        let handler = makeHandler(pasteboard: isolatedPasteboard)
        let proprietaryType = "com.apple.notes.richtext"
        let proprietaryData = Data([0x00, 0x01, 0xFE, 0xFF])
        let payload = RichPasteboardPayload(
            plainText: "Checklist",
            flavors: [
                PasteboardFlavor(type: "public.utf8-plain-text", data: Data("Checklist".utf8)),
                PasteboardFlavor(type: proprietaryType, data: proprietaryData)
            ]
        )
        try await handler.handle(.copyContent(payload), in: nil)

        XCTAssertEqual(isolatedPasteboard.data(forType: NSPasteboard.PasteboardType(proprietaryType)), proprietaryData)
        XCTAssertEqual(isolatedPasteboard.string(forType: .string), "Checklist")
    }

    func testPasteContentHandlerForwardsRichReplacementAndOptions() async throws {
        let isolatedPasteboard = NSPasteboard(name: NSPasteboard.Name("OpenClipTest-\(UUID().uuidString)"))
        defer { isolatedPasteboard.releaseGlobally() }
        let store = MemorySettingsStore()
        store.set(.completionCopyToClipboard, value: true)

        var capturedReplacement: Replacement?
        var capturedOptions: ReplaceOptions?
        let handler = makeHandler(
            settingsStore: store,
            pasteboard: isolatedPasteboard,
            pasteboardRestoreDelay: 0.42
        ) { replacement, _, options in
            capturedReplacement = replacement
            capturedOptions = options
        }
        let payload = RichPasteboardPayload(plainText: "Plain paste", rtf: "{\\rtf1 RTF paste}", html: "<i>HTML paste</i>")
        try await handler.handle(.pasteContent(payload), in: nil)

        XCTAssertEqual(
            capturedReplacement,
            .rich(
                plainText: "Plain paste",
                content: RichText(html: "<i>HTML paste</i>", rtf: Data("{\\rtf1 RTF paste}".utf8))
            )
        )
        XCTAssertEqual(capturedOptions, ReplaceOptions(restorePasteboard: false, restoreDelay: 0.42, allowsDirectAX: false))
    }

    func testPasteResultHandlerPassesTargetAppAndRestorePreferenceToSelectionCenter() async throws {
        let board = NSPasteboard(name: .init("OpenClipTest-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let app = NSRunningApplication.current
        let store = MemorySettingsStore()
        store.set(.completionCopyToClipboard, value: false)

        var capturedReplacement: Replacement?
        var capturedApp: NSRunningApplication?
        var capturedOptions: ReplaceOptions?
        let handler = makeHandler(
            settingsStore: store,
            pasteboard: board,
            pasteboardRestoreDelay: 0.25
        ) { replacement, target, options in
            capturedReplacement = replacement
            capturedApp = target
            capturedOptions = options
        }
        try await handler.handle(.paste("TargetAppText"), in: nil, targetApp: app)

        XCTAssertEqual(capturedReplacement, .plain("TargetAppText"))
        XCTAssertEqual(capturedApp?.processIdentifier, app.processIdentifier)
        XCTAssertEqual(capturedOptions, ReplaceOptions(restorePasteboard: true, restoreDelay: 0.25, allowsDirectAX: false))
    }

    func testFailedReplacePropagatesErrorWithoutTouchingPasteboard() async {
        let board = NSPasteboard(name: .init("OpenClipTest-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let handler = makeHandler(pasteboard: board, replaceExecutor: { _, _, _ in
            throw OpenSelectionError.targetUnavailable
        })
        do {
            try await handler.handle(.paste("payload"), in: nil, targetApp: .current)
            XCTFail("Expected activation failure")
        } catch let error as OpenSelectionError {
            XCTAssertEqual(error, .targetUnavailable)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(board.string(forType: .string), "original")
    }

    func testCutWritesTextWithSmartPasteMarkerAndDeletesSelection() async throws {
        let board = NSPasteboard(name: .init("OpenClipCut-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let poster = RecordingPoster()
        let handler = DefaultActionResultHandler(
            settingsStore: MemorySettingsStore(), keyboardPoster: poster, pasteboard: board,
            pasteboardRestoreDelay: 0.01, appActivator: { _ in }, targetActiveChecker: { _ in true },
            frontmostPID: { 99999 }
        )
        try await handler.handle(.cut("word"), in: nil, targetApp: nil)
        XCTAssertEqual(board.string(forType: .string), "word")
        let smartType = NSPasteboard.PasteboardType(SmartCopyPaste.pasteboardTypeName)
        XCTAssertTrue(board.types?.contains(smartType) ?? false)
        XCTAssertEqual(poster.keys, [Constants.deleteVirtualKey])
    }

    func testSmartCutWaitsForAXProbeBeforePostingDelete() async throws {
        let board = NSPasteboard(name: .init("OpenClipCutOrdering-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let poster = RecordingPoster()
        let log = SmartEditEventLog()
        let handler = DefaultActionResultHandler(
            settingsStore: MemorySettingsStore(), keyboardPoster: poster, pasteboard: board,
            pasteboardRestoreDelay: 0.01, appActivator: { _ in }, targetActiveChecker: { _ in true },
            frontmostPID: { 99999 }
        )
        handler.smartAXTimeout = 1.0
        handler.smartEditProbe = SmartEditAXProbe(
            readPasteState: { _, _ in nil },
            readCutPlan: { pid, deadline in
                log.append("probe-start")
                Thread.sleep(forTimeInterval: 0.02)
                log.append("probe-end")
                return SmartCutAXPlan(
                    targetPID: pid,
                    element: AXUIElementCreateSystemWide(),
                    targetRange: NSRange(location: 0, length: 1),
                    deadline: deadline
                )
            },
            applyCutPlan: { _ in
                log.append("apply-cut")
                return true
            }
        )
        poster.onPost = { log.append("post-delete") }

        try await handler.handle(.cut("word"), in: nil, targetApp: SourceApp())

        XCTAssertEqual(poster.keys, [Constants.deleteVirtualKey])
        XCTAssertEqual(log.values, ["probe-start", "probe-end", "apply-cut", "post-delete"])
    }

    func testSmartCutFailsOpenOnAXTimeoutAndStillPostsDelete() async throws {
        let board = NSPasteboard(name: .init("OpenClipCutTimeout-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let poster = RecordingPoster()
        let probeFinished = XCTestExpectation(description: "cut AX probe finishes")
        let handler = DefaultActionResultHandler(
            settingsStore: MemorySettingsStore(), keyboardPoster: poster, pasteboard: board,
            pasteboardRestoreDelay: 0.01, appActivator: { _ in }, targetActiveChecker: { _ in true },
            frontmostPID: { 99999 }
        )
        handler.smartAXTimeout = 0.03
        let applied = SmartEditFlag(false)
        handler.smartEditProbe = SmartEditAXProbe(
            readPasteState: { _, _ in nil },
            readCutPlan: { _, _ in
                Thread.sleep(forTimeInterval: 0.2)
                probeFinished.fulfill()
                return nil
            },
            applyCutPlan: { _ in
                applied.set(true)
                return true
            }
        )

        let started = Date()
        try await handler.handle(.cut("word"), in: nil, targetApp: SourceApp())
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(poster.keys, [Constants.deleteVirtualKey])
        XCTAssertLessThan(elapsed, 0.12, "a stalled AX probe must fail open quickly")
        await fulfillment(of: [probeFinished], timeout: 1.0)
        XCTAssertFalse(applied.value, "an expired probe must never reach selection mutation")
    }

    func testSmartPasteWaitsForAXProbeBeforePostingPaste() async throws {
        let board = NSPasteboard(name: .init("OpenClipPasteOrdering-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let smartType = NSPasteboard.PasteboardType(SmartCopyPaste.pasteboardTypeName)
        board.declareTypes([.string, smartType], owner: nil)
        board.setString("Word", forType: .string)
        board.setData(Data(), forType: smartType)

        let poster = RecordingPoster()
        let log = SmartEditEventLog()
        let handler = DefaultActionResultHandler(
            settingsStore: MemorySettingsStore(), keyboardPoster: poster, pasteboard: board,
            pasteboardRestoreDelay: 0.01, appActivator: { _ in }, targetActiveChecker: { _ in true },
            frontmostPID: { 99999 }
        )
        handler.smartAXTimeout = 1.0
        handler.smartEditProbe = SmartEditAXProbe(
            readPasteState: { _, _ in
                log.append("probe-start")
                Thread.sleep(forTimeInterval: 0.02)
                log.append("probe-end")
                return SmartPasteAXSnapshot(value: "one two", selection: NSRange(location: 2, length: 0))
            },
            readCutPlan: { _, _ in nil },
            applyCutPlan: { _ in false }
        )
        poster.onPost = { log.append("post-paste") }

        try await handler.handle(.simulatePaste, in: nil, targetApp: SourceApp())

        XCTAssertEqual(poster.keys, [KeyboardEventPoster.pasteVirtualKey])
        XCTAssertEqual(log.values, ["probe-start", "probe-end", "post-paste"])
    }

    func testSmartPasteFailsOpenOnAXTimeoutAndStillPostsPaste() async throws {
        let board = NSPasteboard(name: .init("OpenClipPasteTimeout-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let smartType = NSPasteboard.PasteboardType(SmartCopyPaste.pasteboardTypeName)
        board.declareTypes([.string, smartType], owner: nil)
        board.setString("Word", forType: .string)
        board.setData(Data(), forType: smartType)

        let poster = RecordingPoster()
        let probeFinished = XCTestExpectation(description: "paste AX probe finishes")
        let handler = DefaultActionResultHandler(
            settingsStore: MemorySettingsStore(), keyboardPoster: poster, pasteboard: board,
            pasteboardRestoreDelay: 0.01, appActivator: { _ in }, targetActiveChecker: { _ in true },
            frontmostPID: { 99999 }
        )
        handler.smartAXTimeout = 0.03
        handler.smartEditProbe = SmartEditAXProbe(
            readPasteState: { _, _ in
                Thread.sleep(forTimeInterval: 0.2)
                probeFinished.fulfill()
                return SmartPasteAXSnapshot(value: "one two", selection: NSRange(location: 2, length: 0))
            },
            readCutPlan: { _, _ in nil },
            applyCutPlan: { _ in false }
        )

        let started = Date()
        try await handler.handle(.simulatePaste, in: nil, targetApp: SourceApp())
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(poster.keys, [KeyboardEventPoster.pasteVirtualKey])
        XCTAssertLessThan(elapsed, 0.12, "a stalled AX probe must fail open quickly")
        await fulfillment(of: [probeFinished], timeout: 1.0)
    }

    func testSmartCutAbortsWhenTargetChangesDuringAXProbe() async throws {
        let board = NSPasteboard(name: .init("OpenClipCutTargetChange-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("Original", forType: .string)
        let poster = RecordingPoster()
        let active = SmartEditFlag(true)
        let handler = DefaultActionResultHandler(
            settingsStore: MemorySettingsStore(), keyboardPoster: poster, pasteboard: board,
            pasteboardRestoreDelay: 0.01, appActivator: { _ in },
            targetActiveChecker: { _ in active.value }, frontmostPID: { 99999 }
        )
        handler.smartAXTimeout = 1.0
        handler.smartEditProbe = SmartEditAXProbe(
            readPasteState: { _, _ in nil },
            readCutPlan: { _, _ in
                Thread.sleep(forTimeInterval: 0.02)
                active.set(false)
                return nil
            },
            applyCutPlan: { _ in false }
        )

        do {
            try await handler.handle(.cut("word"), in: nil, targetApp: SourceApp())
            XCTFail("Cut must abort if the target loses focus during the AX probe")
        } catch {}
        XCTAssertTrue(poster.keys.isEmpty)
        XCTAssertEqual(board.string(forType: .string), "Original")
    }

    func testSmartPasteAbortsWhenTargetChangesDuringAXProbe() async throws {
        let board = NSPasteboard(name: .init("OpenClipPasteTargetChange-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let smartType = NSPasteboard.PasteboardType(SmartCopyPaste.pasteboardTypeName)
        board.declareTypes([.string, smartType], owner: nil)
        board.setString("Word", forType: .string)
        board.setData(Data(), forType: smartType)
        let poster = RecordingPoster()
        let active = SmartEditFlag(true)
        let handler = DefaultActionResultHandler(
            settingsStore: MemorySettingsStore(), keyboardPoster: poster, pasteboard: board,
            pasteboardRestoreDelay: 0.01, appActivator: { _ in },
            targetActiveChecker: { _ in active.value }, frontmostPID: { 99999 }
        )
        handler.smartAXTimeout = 1.0
        handler.smartEditProbe = SmartEditAXProbe(
            readPasteState: { _, _ in
                Thread.sleep(forTimeInterval: 0.02)
                active.set(false)
                return SmartPasteAXSnapshot(value: "one two", selection: NSRange(location: 2, length: 0))
            },
            readCutPlan: { _, _ in nil },
            applyCutPlan: { _ in false }
        )

        do {
            try await handler.handle(.simulatePaste, in: nil, targetApp: SourceApp())
            XCTFail("Paste must abort if the target loses focus during the AX probe")
        } catch {}
        XCTAssertTrue(poster.keys.isEmpty)
        XCTAssertEqual(board.string(forType: .string), "Word")
    }

    func testCutDoesNothingWhenTargetCannotBeActivated() async throws {
        let board = NSPasteboard(name: .init("OpenClipCut-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("Original", forType: .string)
        let poster = RecordingPoster()
        let handler = DefaultActionResultHandler(
            settingsStore: MemorySettingsStore(), keyboardPoster: poster, pasteboard: board,
            pasteboardRestoreDelay: 0.01, appActivator: { _ in }, targetActiveChecker: { _ in false },
            frontmostPID: { 99999 }
        )
        do {
            try await handler.handle(.cut("word"), in: nil, targetApp: SourceApp())
            XCTFail("Cut must not delete when the target app is unavailable")
        } catch {}
        XCTAssertTrue(poster.keys.isEmpty)
        XCTAssertEqual(board.string(forType: .string), "Original")
    }

    func testOpenURLHonorsGlobalLinkBrowserPreference() async throws {
        let httpsURL = URL(string: "https://example.com")!
        let customURL = URL(string: "scratchpad:append?text=hi")!
        let board = NSPasteboard(name: .init("OpenClipLinkBrowser-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }

        let store = MemorySettingsStore()
        var openedDefault: [URL] = []
        var openedInApp: [(URL, String)] = []
        let handler = DefaultActionResultHandler(
            settingsStore: store,
            keyboardPoster: RecordingPoster(),
            pasteboard: board,
            openURL: { openedDefault.append($0) },
            openURLInApp: { url, bundleID in openedInApp.append((url, bundleID)) }
        )

        // Auto: keeps requested browser when present, otherwise system default.
        try await handler.handle(.openURL(httpsURL), in: nil)
        try await handler.handle(.openURLInApp(url: httpsURL, appBundleIdentifier: "com.apple.Safari"), in: nil)
        XCTAssertEqual(openedDefault, [httpsURL])
        XCTAssertEqual(openedInApp.count, 1)
        XCTAssertEqual(openedInApp.first?.1, "com.apple.Safari")

        // System Default: overrides requested source browser for http(s) URLs.
        openedDefault.removeAll()
        openedInApp.removeAll()
        store.set(.linkBrowser, value: LinkBrowserPreference.systemDefaultStorageValue)
        try await handler.handle(.openURLInApp(url: httpsURL, appBundleIdentifier: "com.apple.Safari"), in: nil)
        XCTAssertEqual(openedDefault, [httpsURL])
        XCTAssertTrue(openedInApp.isEmpty)

        // Specific browser: overrides both .openURL and .openURLInApp for http(s), leaves custom schemes alone.
        openedDefault.removeAll()
        openedInApp.removeAll()
        store.set(.linkBrowser, value: "com.google.Chrome")
        try await handler.handle(.openURL(httpsURL), in: nil)
        try await handler.handle(.openURLInApp(url: httpsURL, appBundleIdentifier: "com.apple.Safari"), in: nil)
        try await handler.handle(.openURL(customURL), in: nil)
        XCTAssertEqual(openedInApp.map(\.1), ["com.google.Chrome", "com.google.Chrome"])
        XCTAssertEqual(openedDefault, [customURL])
    }

    func testRichTextCodingPreservesNonUTF8RTFBytes() {
        let rawRTF = Data([0x7B, 0x5C, 0x72, 0x74, 0x66, 0x31, 0x80, 0x9F, 0xFF, 0x7D])
        let encoded = RichTextCoding.string(from: rawRTF)
        XCTAssertNotNil(encoded)
        XCTAssertEqual(encoded.flatMap(RichTextCoding.data(from:)), rawRTF)

        let utf8RTF = Data(#"{\rtf1 café}"#.utf8)
        let encodedUTF8 = RichTextCoding.string(from: utf8RTF)
        XCTAssertNotNil(encodedUTF8)
        XCTAssertEqual(encodedUTF8.flatMap(RichTextCoding.data(from:)), utf8RTF)

        let asciiRTF = Data(#"{\rtf1 hello}"#.utf8)
        let encodedASCII = RichTextCoding.string(from: asciiRTF)
        XCTAssertEqual(encodedASCII, #"{\rtf1 hello}"#)
        XCTAssertEqual(encodedASCII.flatMap(RichTextCoding.data(from:)), asciiRTF)
    }
}
