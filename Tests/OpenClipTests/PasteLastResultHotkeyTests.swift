import XCTest
import AppKit
import KeyboardShortcuts
import OpenSelection
@testable import OpenClip
@testable import Core

@MainActor
final class PasteLastResultHotkeyTests: XCTestCase {
    private var tempRulesURL: URL!

    override func setUp() async throws {
        try await super.setUp()
        tempRulesURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rules-paste-last-\(UUID().uuidString).json")
        TestIsolation.reset()
        KeyboardShortcuts.isEnabled = true
        HotkeyManager.shared.lastResultStore = LastActionResultStore.shared
        HotkeyManager.shared.actionResultHandler = DefaultActionResultHandler()
        HotkeyManager.shared.toastPresenter = nil
        HotkeyManager.shared.focusedAppProvider = { nil }
        HotkeyManager.shared.frontmostPIDProvider = { 4242 }
        HotkeyManager.shared.resetDocumentURLProviders()
    }

    override func tearDown() async throws {
        HotkeyManager.shared.pasteLastResultTask?.cancel()
        HotkeyManager.shared.lastResultStore = LastActionResultStore.shared
        HotkeyManager.shared.actionResultHandler = DefaultActionResultHandler()
        HotkeyManager.shared.toastPresenter = nil
        HotkeyManager.shared.focusedAppProvider = { await ApplicationFocus.focusedApplication() }
        HotkeyManager.shared.frontmostPIDProvider = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        HotkeyManager.shared.resetDocumentURLProviders()
        try? FileManager.default.removeItem(at: tempRulesURL)
        try await super.tearDown()
    }

    func testDefaultShortcutIsUnbound() {
        XCTAssertNil(KeyboardShortcuts.Name.pasteLastResult.defaultShortcut)
    }

    func testEmptyStoreShowsInfoToast() {
        let manager = HotkeyManager.shared
        let handler = StubResultHandler()
        manager.actionResultHandler = handler
        var toasts: [StatusFeedback] = []
        manager.toastPresenter = { feedback, _ in toasts.append(feedback) }

        let app = MockTargetApp(bundleID: "com.apple.TextEdit")
        manager.handlePasteLastResult(frontmostApp: app, settingsStore: MemorySettingsStore())

        XCTAssertEqual(toasts.count, 1)
        XCTAssertEqual(toasts.first?.message, "No recent result to paste")
        XCTAssertEqual(toasts.first?.style, .info)
        XCTAssertEqual(toasts.first?.symbolName, "doc.on.clipboard")
        XCTAssertTrue(handler.results.isEmpty)
    }

    func testPopulatedPlainResultPastes() async {
        let manager = HotkeyManager.shared
        let handler = StubResultHandler()
        manager.actionResultHandler = handler
        var toasts: [StatusFeedback] = []
        manager.toastPresenter = { feedback, _ in toasts.append(feedback) }
        LastActionResultStore.shared.record(.plain("Hello world"))

        let app = MockTargetApp(bundleID: "com.apple.TextEdit")
        manager.handlePasteLastResult(frontmostApp: app, settingsStore: MemorySettingsStore())
        await manager.pasteLastResultTask?.value

        XCTAssertEqual(handler.results.count, 1)
        if case .paste(let text) = handler.results.first {
            XCTAssertEqual(text, "Hello world")
        } else {
            XCTFail("Expected .paste(\"Hello world\"), got \(String(describing: handler.results.first))")
        }
        XCTAssertTrue(toasts.isEmpty)
    }

    func testPopulatedRichResultPastesContent() async {
        let manager = HotkeyManager.shared
        let handler = StubResultHandler()
        manager.actionResultHandler = handler
        let payload = RichPasteboardPayload(plainText: "Rich", html: "<b>Rich</b>")
        LastActionResultStore.shared.record(.rich(payload))

        let app = MockTargetApp(bundleID: "com.apple.TextEdit")
        manager.handlePasteLastResult(frontmostApp: app, settingsStore: MemorySettingsStore())
        await manager.pasteLastResultTask?.value

        XCTAssertEqual(handler.results.count, 1)
        if case .pasteContent(let actual) = handler.results.first {
            XCTAssertEqual(actual, payload)
        } else {
            XCTFail("Expected .pasteContent, got \(String(describing: handler.results.first))")
        }
    }

    func testDenyPasteDowngradesToCopyAndShowsToast() async {
        let manager = HotkeyManager.shared
        let handler = StubResultHandler()
        manager.actionResultHandler = handler
        var toasts: [StatusFeedback] = []
        manager.toastPresenter = { feedback, _ in toasts.append(feedback) }

        RuleEngine.shared.addOrUpdateRule(
            UserAppRule(bundleIdentifiers: ["com.example.nopaste"], denyPaste: true),
            saveURL: tempRulesURL
        )
        LastActionResultStore.shared.record(.plain("secret-free"))

        let app = MockTargetApp(bundleID: "com.example.nopaste")
        manager.handlePasteLastResult(frontmostApp: app, settingsStore: MemorySettingsStore())
        await manager.pasteLastResultTask?.value

        XCTAssertEqual(handler.results.count, 1)
        if case .copy(let text) = handler.results.first {
            XCTAssertEqual(text, "secret-free")
        } else {
            XCTFail("Expected .copy downgrade, got \(String(describing: handler.results.first))")
        }
        XCTAssertEqual(toasts.count, 1)
        XCTAssertEqual(toasts.first?.message, "Copied")
        XCTAssertEqual(toasts.first?.style, .success)
    }

    func testHandlerErrorShowsErrorToast() async {
        let manager = HotkeyManager.shared
        manager.actionResultHandler = StubFailingHandler()
        var toasts: [StatusFeedback] = []
        manager.toastPresenter = { feedback, _ in toasts.append(feedback) }
        LastActionResultStore.shared.record(.plain("boom"))

        let app = MockTargetApp(bundleID: "com.apple.TextEdit")
        manager.handlePasteLastResult(frontmostApp: app, settingsStore: MemorySettingsStore())
        await manager.pasteLastResultTask?.value

        XCTAssertEqual(toasts.count, 1)
        XCTAssertEqual(toasts.first?.style, .error)
    }

    func testCancellationErrorDoesNotShowErrorToast() async {
        let manager = HotkeyManager.shared
        manager.actionResultHandler = StubCancellingHandler()
        var toasts: [StatusFeedback] = []
        manager.toastPresenter = { feedback, _ in toasts.append(feedback) }
        LastActionResultStore.shared.record(.plain("cancelled"))

        let app = MockTargetApp(bundleID: "com.apple.TextEdit")
        manager.handlePasteLastResult(frontmostApp: app, settingsStore: MemorySettingsStore())
        await manager.pasteLastResultTask?.value

        XCTAssertTrue(toasts.isEmpty)
    }

    func testPausedOrDisabledAppIsBlocked() async {
        let manager = HotkeyManager.shared
        let handler = StubResultHandler()
        manager.actionResultHandler = handler
        var toasts: [StatusFeedback] = []
        manager.toastPresenter = { feedback, _ in toasts.append(feedback) }
        LastActionResultStore.shared.record(.plain("blocked"))

        let pausedStore = MemorySettingsStore()
        pausedStore.set(.pauseUntilTimestamp, value: Date().timeIntervalSince1970 + 600)
        manager.handlePasteLastResult(frontmostApp: MockTargetApp(bundleID: "com.apple.TextEdit"), settingsStore: pausedStore)
        await manager.pasteLastResultTask?.value
        XCTAssertTrue(handler.results.isEmpty)
        XCTAssertTrue(toasts.isEmpty)

        RuleEngine.shared.addOrUpdateRule(
            UserAppRule(bundleIdentifiers: ["com.example.disabled"], disabled: true),
            saveURL: tempRulesURL
        )
        manager.handlePasteLastResult(frontmostApp: MockTargetApp(bundleID: "com.example.disabled"), settingsStore: MemorySettingsStore())
        await manager.pasteLastResultTask?.value
        XCTAssertTrue(handler.results.isEmpty)
        XCTAssertTrue(toasts.isEmpty)
    }

    func testExcludedAppIsBlocked() async {
        let manager = HotkeyManager.shared
        let handler = StubResultHandler()
        manager.actionResultHandler = handler
        var toasts: [StatusFeedback] = []
        manager.toastPresenter = { feedback, _ in toasts.append(feedback) }
        LastActionResultStore.shared.record(.plain("blocked"))

        let excluded = "com.apple.keychainaccess"
        XCTAssertTrue(AppFilter.isExcluded(bundleID: excluded))
        manager.handlePasteLastResult(frontmostApp: MockTargetApp(bundleID: excluded), settingsStore: MemorySettingsStore())
        await manager.pasteLastResultTask?.value
        XCTAssertTrue(handler.results.isEmpty)
        XCTAssertTrue(toasts.isEmpty)
    }

    func testRecordingFromHandleEffectAndExclusions() async {
        let handler = StubResultHandler()
        let popup = PopupWindowController(resultHandler: handler, settingsStore: MemorySettingsStore())
        let selection = SelectionContext(text: "input", sourceApp: TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit"))
        let delivery = popup.deliverySnapshot()

        await popup.handleEffect(.paste("pasted value"), delivery: delivery).value
        XCTAssertEqual(LastActionResultStore.shared.current, .plain("pasted value"))

        await popup.handleEffect(.copy("copied value"), delivery: delivery).value
        XCTAssertEqual(LastActionResultStore.shared.current, .plain("copied value"))

        await popup.handleEffect(.text("preview value"), delivery: nil).value
        XCTAssertEqual(LastActionResultStore.shared.current, .plain("preview value"))

        // Excluded results must not overwrite the stored result.
        await popup.handleEffect(.copySelection(selection), delivery: nil).value
        await popup.handleEffect(.cut("cut value"), delivery: nil).value
        await popup.handleEffect(.file(FileOutputPayload(url: URL(fileURLWithPath: "/tmp/a.txt"))), delivery: nil).value
        await popup.handleEffect(.openURL(URL(string: "https://example.com")!), delivery: nil).value
        XCTAssertEqual(LastActionResultStore.shared.current, .plain("preview value"))
    }

    func testFailedEffectDoesNotOverwriteStore() async {
        let popup = PopupWindowController(resultHandler: StubFailingHandler(), settingsStore: MemorySettingsStore())
        LastActionResultStore.shared.record(.plain("previous"))

        await popup.handleEffect(.paste("new attempt"), delivery: nil).value
        XCTAssertEqual(LastActionResultStore.shared.current, .plain("previous"))
    }

    func testPopupVisibleIsDismissedBeforePaste() async {
        let manager = HotkeyManager.shared
        let handler = StubResultHandler()
        manager.actionResultHandler = handler
        let popup = SpyPopupWindowController(resultHandler: handler, settingsStore: MemorySettingsStore())
        popup.simulatedVisible = true
        let monitor = SpySelectionMonitor()
        manager.setup(popupController: popup, selectionMonitor: monitor, captureTextController: nil)
        LastActionResultStore.shared.record(.plain("after hide"))

        let app = MockTargetApp(bundleID: "com.apple.TextEdit")
        manager.handlePasteLastResult(frontmostApp: app, settingsStore: MemorySettingsStore())
        XCTAssertTrue(monitor.didCancelPendingSelection)
        XCTAssertTrue(popup.didHide)
        await manager.pasteLastResultTask?.value
        XCTAssertEqual(handler.results.count, 1)
    }

    func testFloatingAppOverDisabledAppStillPastes() async {
        let manager = HotkeyManager.shared
        let handler = StubResultHandler()
        manager.actionResultHandler = handler
        LastActionResultStore.shared.record(.plain("floating text"))

        let disabledHost = MockTargetApp(bundleID: "com.example.disabledhost", pid: 4242)
        let floatingApp = MockTargetApp(bundleID: "com.example.floating", pid: 7777, activationPolicy: .accessory)
        RuleEngine.shared.addOrUpdateRule(
            UserAppRule(bundleIdentifiers: ["com.example.disabledhost"], disabled: true),
            saveURL: tempRulesURL
        )
        manager.frontmostPIDProvider = { 4242 }
        manager.focusedAppProvider = { floatingApp }

        manager.handlePasteLastResult(frontmostApp: disabledHost, settingsStore: MemorySettingsStore())
        await manager.pasteLastResultTask?.value
        XCTAssertEqual(handler.results.count, 1)
    }

    func testAISettledResponseAndStepVersionRecordWithoutChunksOrErrors() async {
        let popup = PopupWindowController(resultHandler: StubResultHandler(), settingsStore: MemorySettingsStore())
        let selection = SelectionContext(text: "orig", sourceApp: TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit"))
        popup.show(for: selection, pasteAvailable: true)

        let streamProvider = ControlledAIProvider(chunks: ["Hel", "lo ", "world"])
        AIServiceManager.shared.providerOverride = streamProvider
        popup.runAIPreset(prompt: "p", title: "Test")
        await popup.activeStreamingTask?.value
        XCTAssertEqual(LastActionResultStore.shared.current, .plain("Hello world"))

        // Refinement records final response and stepVersion tracks history.
        AIServiceManager.shared.providerOverride = ControlledAIProvider(chunks: ["Refined", " text"])
        popup.runFollowUp("make better")
        await popup.activeStreamingTask?.value
        XCTAssertEqual(LastActionResultStore.shared.current, .plain("Refined text"))

        popup.stepVersion(-1)
        XCTAssertEqual(LastActionResultStore.shared.current, .plain("Hello world"))
        popup.stepVersion(1)
        XCTAssertEqual(LastActionResultStore.shared.current, .plain("Refined text"))

        // Error response must not overwrite stored result.
        AIServiceManager.shared.providerOverride = FailingAIProvider()
        popup.runAIPreset(prompt: "p", title: "Test")
        await popup.activeStreamingTask?.value
        XCTAssertEqual(LastActionResultStore.shared.current, .plain("Refined text"))
    }

    func testDisabledWebsiteIsBlockedWhileHotkeyOnlyWebsitePastes() async {
        let manager = HotkeyManager.shared
        let handler = StubResultHandler()
        manager.actionResultHandler = handler
        LastActionResultStore.shared.record(.plain("web text"))
        RuleEngine.shared.setWebsite("blocked.example", mode: .disabled, saveURL: tempRulesURL)
        RuleEngine.shared.setWebsite("hotkey.example", mode: .hotkeyOnly, saveURL: tempRulesURL)

        let browser = MockTargetApp(bundleID: "com.apple.Safari", pid: 4242)
        manager.documentURLProvider = { _ in URL(string: "https://blocked.example/page") }
        manager.handlePasteLastResult(frontmostApp: browser, settingsStore: MemorySettingsStore())
        await manager.pasteLastResultTask?.value
        XCTAssertTrue(handler.results.isEmpty)

        manager.documentURLProvider = { _ in URL(string: "https://hotkey.example/page") }
        manager.handlePasteLastResult(frontmostApp: browser, settingsStore: MemorySettingsStore())
        await manager.pasteLastResultTask?.value
        XCTAssertEqual(handler.results.count, 1)
    }

    func testTargetAppSwitchDuringFocusLookupCancelsPaste() async {
        let manager = HotkeyManager.shared
        let handler = StubResultHandler()
        manager.actionResultHandler = handler
        LastActionResultStore.shared.record(.plain("stale target"))

        manager.focusedAppProvider = {
            await MainActor.run { manager.frontmostPIDProvider = { 9999 } }
            return nil
        }

        let app = MockTargetApp(bundleID: "com.apple.TextEdit", pid: 4242)
        manager.handlePasteLastResult(frontmostApp: app, settingsStore: MemorySettingsStore())
        await manager.pasteLastResultTask?.value
        XCTAssertTrue(handler.results.isEmpty)
    }

    func testCancelledOlderTaskDoesNotClearNewerTask() async {
        let manager = HotkeyManager.shared
        let handler = StubResultHandler()
        manager.actionResultHandler = handler
        LastActionResultStore.shared.record(.plain("overlap"))

        let firstRelease = AsyncStream<Void>.makeStream()
        let secondRelease = AsyncStream<Void>.makeStream()
        var callCount = 0
        manager.focusedAppProvider = {
            callCount += 1
            let current = callCount
            let stream = current == 1 ? firstRelease.stream : secondRelease.stream
            for await _ in stream { break }
            return nil
        }

        let app = MockTargetApp(bundleID: "com.apple.TextEdit", pid: 4242)
        manager.handlePasteLastResult(frontmostApp: app, settingsStore: MemorySettingsStore())
        let firstTask = manager.pasteLastResultTask
        manager.handlePasteLastResult(frontmostApp: app, settingsStore: MemorySettingsStore())
        let secondTask = manager.pasteLastResultTask

        firstRelease.continuation.finish()
        await firstTask?.value
        XCTAssertNotNil(manager.pasteLastResultTask)

        secondRelease.continuation.finish()
        await secondTask?.value
        XCTAssertNil(manager.pasteLastResultTask)
    }

    func testPauseDuringDocumentURLLookupCancelsPaste() async {
        let manager = HotkeyManager.shared
        let handler = StubResultHandler()
        manager.actionResultHandler = handler
        let store = MemorySettingsStore()
        LastActionResultStore.shared.record(.plain("web text"))
        RuleEngine.shared.setWebsite("blocked.example", mode: .disabled, saveURL: tempRulesURL)

        manager.documentURLProvider = { _ in
            store.set(.pauseUntilTimestamp, value: Date().timeIntervalSince1970 + 600)
            return URL(string: "https://allowed.example/page")
        }

        let browser = MockTargetApp(bundleID: "com.apple.Safari", pid: 4242)
        manager.handlePasteLastResult(frontmostApp: browser, settingsStore: store)
        await manager.pasteLastResultTask?.value
        XCTAssertTrue(handler.results.isEmpty)
    }
}

private final class MockTargetApp: NSRunningApplication, @unchecked Sendable {
    private let mockBundleID: String
    private let mockPID: pid_t
    private let mockActivationPolicy: NSApplication.ActivationPolicy

    init(bundleID: String, pid: pid_t = 4242, activationPolicy: NSApplication.ActivationPolicy = .regular) {
        self.mockBundleID = bundleID
        self.mockPID = pid
        self.mockActivationPolicy = activationPolicy
        super.init()
    }

    override var bundleIdentifier: String? { mockBundleID }
    override var localizedName: String? { mockBundleID }
    override var processIdentifier: pid_t { mockPID }
    override var activationPolicy: NSApplication.ActivationPolicy { mockActivationPolicy }
    override var isTerminated: Bool { false }
}

@MainActor
private final class StubResultHandler: ActionResultHandler, Sendable {
    private(set) var results: [ActionResult] = []
    func handle(_ result: ActionResult, in view: NSView?) async throws {
        results.append(result)
    }
    func handleWithoutDismissal(_ result: ActionResult, in view: NSView?) async {
        results.append(result)
    }
}

@MainActor
private final class StubFailingHandler: ActionResultHandler, Sendable {
    struct StubError: LocalizedError {
        var errorDescription: String? { "Paste failed" }
    }
    func handle(_ result: ActionResult, in view: NSView?) async throws {
        throw StubError()
    }
    func handleWithoutDismissal(_ result: ActionResult, in view: NSView?) async {}
}

@MainActor
private final class StubCancellingHandler: ActionResultHandler, Sendable {
    func handle(_ result: ActionResult, in view: NSView?) async throws {
        throw CancellationError()
    }
    func handleWithoutDismissal(_ result: ActionResult, in view: NSView?) async {}
}

@MainActor
private final class SpySelectionMonitor: SelectionMonitoring {
    private(set) var didCancelPendingSelection = false
    var onSelection: ((SelectionContext, Bool?) -> Void)?
    var selectionGeneration: UInt64? { 0 }
    var latestSelection: (context: SelectionContext, canPaste: Bool?)? { nil }
    func currentSelection(for bundleID: String?) async -> (context: SelectionContext, canPaste: Bool?)? { nil }
    func synchronousSelection(for bundleID: String?) -> (context: SelectionContext, canPaste: Bool?)? { nil }
    func currentSelection(for app: TargetApp) async -> (context: SelectionContext, canPaste: Bool?)? { nil }
    func synchronousSelection(for app: TargetApp) -> (context: SelectionContext, canPaste: Bool?)? { nil }
    func clearSelection() {}
    func cancelPendingSelection() { didCancelPendingSelection = true }
    func start() {}
    func stop() {}
}

@MainActor
private final class SpyPopupWindowController: PopupWindowController {
    var simulatedVisible = false
    var didHide = false

    override var isVisible: Bool { simulatedVisible }

    override func hide(reason: String = #function, callerLine: Int = #line) {
        didHide = true
        simulatedVisible = false
    }
}

@MainActor
private struct ControlledAIProvider: AIProvider {
    let type: AIProviderType = .cloud
    let chunks: [String]

    func processStream(prompt: String, text: String) -> AsyncThrowingStream<String, Error> {
        let chunks = self.chunks
        return AsyncThrowingStream { continuation in
            for chunk in chunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
    }
}

@MainActor
private struct FailingAIProvider: AIProvider {
    let type: AIProviderType = .cloud

    func processStream(prompt: String, text: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(throwing: AIError.invalidResponse)
        }
    }
}
