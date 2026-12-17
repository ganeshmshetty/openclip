import XCTest
import AppKit
import OpenSelection
import os
@testable import OpenClip
@testable import Core

@MainActor
final class DoubleTapModifierMonitorTests: XCTestCase {
    private var activeController: PopupWindowController?
    private var activeMonitor: DoubleTapModifierMonitor?
    private var pasteboardName: NSPasteboard.Name?

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            TestIsolation.reset()
            BrowserDocumentURL.clearCache()
        }
    }

    override func tearDown() async throws {
        activeMonitor?.stop()
        activeMonitor = nil
        activeController?.hide()
        activeController = nil
        pasteboardName = nil
        BrowserDocumentURL.clearCache()
        try await super.tearDown()
    }

    func testModifierFlagTranslationStripsNonModifierBits() {
        let translated = DoubleTapModifierMonitor.coreModifiers(
            from: [.option, .capsLock, .function, .numericPad, .help]
        )
        XCTAssertEqual(translated, [.option])

        let empty = DoubleTapModifierMonitor.coreModifiers(
            from: [.capsLock, .function, .numericPad, .help]
        )
        XCTAssertEqual(empty, [])

        let multi = DoubleTapModifierMonitor.coreModifiers(
            from: [.command, .shift, .control, .function]
        )
        XCTAssertEqual(multi, [.command, .shift, .control])
    }

    func testDoubleTapRespectsConfiguredModifierLiveAndShowsActionBar() async {
        let store = MemorySettingsStore()
        let controller = makeController()
        let monitor = makeMonitor(settingsStore: store, popupController: controller)
        monitor.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXTextField", selectedText: "double tap text") },
            copyCapture: { _ in nil }
        )

        // Default is .none: double-tapping Option does nothing.
        performDoubleTap(.option, on: monitor)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)

        // Switch live to .command and verify double-tap Option still does nothing, Command fires.
        store.set(.doubleTapModifier, value: DoubleTapModifier.command.rawValue)
        performDoubleTap(.option, on: monitor)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)

        performDoubleTap(.command, on: monitor, startAt: 10.0)
        await monitor.triggerTask?.value
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.mode, .actions)
        XCTAssertEqual(controller.currentActionContext?.selection.text, "double tap text")
    }

    func testInterruptionsCancelInProgressDoubleTapSequence() async {
        let store = MemorySettingsStore()
        store.set(.doubleTapModifier, value: DoubleTapModifier.option.rawValue)
        let controller = makeController()
        let monitor = makeMonitor(settingsStore: store, popupController: controller)
        monitor.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXTextField", selectedText: "selected") },
            copyCapture: { _ in nil }
        )

        func performFirstTap(at time: TimeInterval) {
            monitor.handleFlagsChanged(.option, timestamp: time)
            monitor.handleFlagsChanged([], timestamp: time + 0.05)
        }

        // Non-modifier keyDown resets sequence.
        performFirstTap(at: 1.0)
        monitor.handleKeyDown(keyCode: 0x00)
        monitor.handleFlagsChanged(.option, timestamp: 1.12)
        monitor.handleFlagsChanged([], timestamp: 1.17)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)

        // Mouse down resets sequence.
        performFirstTap(at: 2.0)
        monitor.handleMouseDown()
        monitor.handleFlagsChanged(.option, timestamp: 2.12)
        monitor.handleFlagsChanged([], timestamp: 2.17)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)

        // Real scroll resets sequence.
        performFirstTap(at: 3.0)
        monitor.handleScrollWheel(phase: .changed, deltaX: 0, deltaY: 4)
        monitor.handleFlagsChanged(.option, timestamp: 3.12)
        monitor.handleFlagsChanged([], timestamp: 3.17)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)

        // App activation resets sequence.
        performFirstTap(at: 4.0)
        monitor.handleApplicationActivation(MockApp(bundleID: "com.apple.Safari", pid: 2222))
        monitor.handleFlagsChanged(.option, timestamp: 4.12)
        monitor.handleFlagsChanged([], timestamp: 4.17)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)

        // Phantom zero-delta trackpad touch does not cancel sequence.
        performFirstTap(at: 5.0)
        monitor.handleScrollWheel(phase: .mayBegin, deltaX: 0, deltaY: 0)
        monitor.handleFlagsChanged(.option, timestamp: 5.12)
        monitor.handleFlagsChanged([], timestamp: 5.17)
        await monitor.triggerTask?.value
        XCTAssertTrue(controller.isVisible)
    }

    func testDoubleTapTriggersWhenAppearAutomaticallyIsOff() async {
        let store = MemorySettingsStore()
        store.set(.doubleTapModifier, value: DoubleTapModifier.option.rawValue)
        store.set(.isAppEnabled, value: false)
        let controller = makeController()
        let monitor = makeMonitor(settingsStore: store, popupController: controller)
        monitor.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXTextField", selectedText: "manual popup") },
            copyCapture: { _ in nil }
        )

        let copyAction = CopyAction()
        ActionCoordinator.shared.register(action: copyAction)
        defer { ActionCoordinator.shared.unregister(actionID: copyAction.id) }

        performDoubleTap(.option, on: monitor)
        await monitor.triggerTask?.value

        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.mode, .actions)
        XCTAssertTrue(controller.modeStore.keyboardNavigation.isActive)
        XCTAssertFalse(controller.modeStore.keyboardNavigation.isCommandHintsActive)
        XCTAssertEqual(controller.currentActionContext?.selection.text, "manual popup")
    }

    func testDoubleTapGatingPausedExcludedDisabledCapturingModalSearchAndToggleDismiss() async {
        let store = MemorySettingsStore()
        store.set(.doubleTapModifier, value: DoubleTapModifier.option.rawValue)
        let controller = makeController()
        let monitor = makeMonitor(settingsStore: store, popupController: controller)
        let retrievals = OSAllocatedUnfairLock(initialState: 0)
        monitor.retriever = SelectionRetrievalCoordinator(
            inspect: {
                retrievals.withLock { $0 += 1 }
                return AXElementInspector.Target(role: "AXTextField", selectedText: "hello")
            },
            copyCapture: { _ in nil }
        )

        // 1. Paused
        let baseNow = Date(timeIntervalSince1970: 1_000)
        monitor.now = { baseNow }
        store.set(.pauseUntilTimestamp, value: baseNow.timeIntervalSince1970 + 60)
        performDoubleTap(.option, on: monitor, startAt: 1.0)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(retrievals.withLock { $0 }, 0)
        store.set(.pauseUntilTimestamp, value: 0)

        // 2. Capture Text active
        var capturing = true
        monitor.isCaptureTextActive = { capturing }
        performDoubleTap(.option, on: monitor, startAt: 2.0)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(retrievals.withLock { $0 }, 0)
        capturing = false

        // 3. Excluded app
        monitor.isExcludedBundle = { AppFilter.isExcluded(bundleID: $0) }
        monitor.frontmostAppProvider = { MockApp(bundleID: "com.apple.dock", pid: 3001) }
        performDoubleTap(.option, on: monitor, startAt: 3.0)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(retrievals.withLock { $0 }, 0)
        monitor.isExcludedBundle = { _ in false }

        // 4. Nil bundleID / nil ruleIdentifier
        monitor.frontmostAppProvider = { MockApp(bundleID: nil, pid: 3002) }
        performDoubleTap(.option, on: monitor, startAt: 4.0)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(retrievals.withLock { $0 }, 0)

        // 5. App disabled policy
        monitor.frontmostAppProvider = { MockApp(bundleID: "com.apple.TextEdit", pid: 3003) }
        monitor.policyResolver = { _ in AppPolicyContext(disabled: true) }
        performDoubleTap(.option, on: monitor, startAt: 5.0)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(retrievals.withLock { $0 }, 0)
        monitor.policyResolver = { _ in .default }

        // 6. cardIsModal for the active app is ignored
        let modalSelection = SelectionContext(
            text: "card",
            sourceApp: AppIdentity(bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", processIdentifier: 3003)
        )
        controller.startTestSession(for: modalSelection, initialMode: .content)
        controller.pinCard()
        XCTAssertTrue(controller.cardIsModal)
        performDoubleTap(.option, on: monitor, startAt: 6.0)
        await monitor.triggerTask?.value
        XCTAssertEqual(controller.modeStore.mode, .content)
        XCTAssertEqual(retrievals.withLock { $0 }, 0)
        controller.hide()

        // 7. Search mode open is ignored
        controller.startTestSession(for: modalSelection, initialMode: .search)
        performDoubleTap(.option, on: monitor, startAt: 7.0)
        await monitor.triggerTask?.value
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.mode, .search)
        XCTAssertEqual(retrievals.withLock { $0 }, 0)
        controller.hide()

        // 8. Opening via double-tap enters keyboard focus directly (without superscripts), and a 2nd double-tap dismisses;
        // when already open passively, double-tap focuses first action without dismissing.
        let copyAction = CopyAction()
        ActionCoordinator.shared.register(action: copyAction)
        defer { ActionCoordinator.shared.unregister(actionID: copyAction.id) }
        performDoubleTap(.option, on: monitor, startAt: 8.0)
        await monitor.triggerTask?.value
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.mode, .actions)
        XCTAssertTrue(controller.modeStore.keyboardNavigation.isActive)
        XCTAssertFalse(controller.modeStore.keyboardNavigation.isCommandHintsActive)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.zone, .mainBar)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedMainActionID, copyAction.id)
        XCTAssertNotNil(controller.modeStore.keyboardNavigation.mainBarTarget)
        XCTAssertEqual(retrievals.withLock { $0 }, 1)

        performDoubleTap(.option, on: monitor, startAt: 9.0)
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.modeStore.keyboardNavigation.isActive)
        XCTAssertEqual(retrievals.withLock { $0 }, 1)

        // Passive auto-popup open -> 1st double-tap enters keyboard focus, 2nd dismisses.
        controller.show(for: modalSelection, pasteAvailable: true)
        XCTAssertTrue(controller.isVisible)
        XCTAssertFalse(controller.modeStore.keyboardNavigation.isActive)
        performDoubleTap(.option, on: monitor, startAt: 10.0)
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.modeStore.keyboardNavigation.isActive)
        XCTAssertFalse(controller.modeStore.keyboardNavigation.isCommandHintsActive)
        performDoubleTap(.option, on: monitor, startAt: 11.0)
        XCTAssertFalse(controller.isVisible)
    }

    func testDoubleTapAllowsHotkeyOnlyAppAndWebsiteWithCopyFallbackAndBlocksDisabledSite() async {
        let store = MemorySettingsStore()
        store.set(.doubleTapModifier, value: DoubleTapModifier.option.rawValue)
        let controller = makeController()
        let monitor = makeMonitor(settingsStore: store, popupController: controller)
        let safari = MockApp(bundleID: "com.apple.Safari", pid: 4001)
        monitor.frontmostAppProvider = { safari }

        // 1. App hotkeyOnly uses copy fallback when AX returns nil.
        monitor.policyResolver = { _ in AppPolicyContext(hotkeyOnly: true, retrievalMode: .keyboardCopy) }
        monitor.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXGroup", selectedText: nil) },
            detailedCopyCapture: { _ in
                SelectionReadResponse(
                    result: SelectionResult(text: "app hotkeyOnly copy", strategy: .keyboardCopy),
                    status: .selection
                )
            }
        )
        performDoubleTap(.option, on: monitor, startAt: 1.0)
        await monitor.triggerTask?.value
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.mode, .actions)
        XCTAssertEqual(controller.currentActionContext?.selection.text, "app hotkeyOnly copy")
        controller.hide()

        // 2. Site .disabled blocks even when cached selection exists.
        let cachedMonitor = MockSelectionMonitor()
        cachedMonitor.latestSelection = (
            SelectionContext(text: "stale site selection", sourceApp: AppIdentity(safari)),
            true
        )
        monitor.selectionMonitor = cachedMonitor
        monitor.policyResolver = { _ in
            AppPolicyContext(websiteRules: [WebsiteRule(pattern: "claude.ai", mode: .disabled)])
        }
        monitor.documentURLProvider = { _ in URL(string: "https://claude.ai/chat/1") }
        monitor.retriever = SelectionRetrievalCoordinator(inspect: {
            XCTFail("Disabled site must block before retrieval")
            return AXElementInspector.Target()
        })
        performDoubleTap(.option, on: monitor, startAt: 2.0)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)

        // 3. Site .hotkeyOnly (or section .hotkeyOnly overriding site .disabled) allows copy fallback.
        monitor.selectionMonitor = nil
        monitor.policyResolver = { _ in
            AppPolicyContext(
                retrievalMode: .axWebArea,
                websiteRules: [
                    WebsiteRule(pattern: "claude.ai", mode: .disabled),
                    WebsiteRule(pattern: "claude.ai/artifacts/*", mode: .hotkeyOnly)
                ]
            )
        }
        monitor.documentURLProvider = { _ in URL(string: "https://claude.ai/artifacts/1") }
        monitor.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXGroup", selectedText: nil) },
            detailedCopyCapture: { _ in
                SelectionReadResponse(
                    result: SelectionResult(text: "site hotkeyOnly copy", strategy: .keyboardCopy),
                    status: .selection
                )
            }
        )
        performDoubleTap(.option, on: monitor, startAt: 3.0)
        await monitor.triggerTask?.value
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.currentActionContext?.selection.text, "site hotkeyOnly copy")
    }

    func testDoubleTapHasNoClipboardFallbackAndNoToastWhenNothingSelectedOrTooLarge() async {
        let store = MemorySettingsStore()
        store.set(.doubleTapModifier, value: DoubleTapModifier.option.rawValue)
        let controller = makeController()
        let monitor = makeMonitor(settingsStore: store, popupController: controller)

        let board = monitor.clipboardPasteboard
        board.clearContents()
        board.setString("clipboard should not pop up", forType: .string)

        // Empty selection -> no popup, no toast.
        monitor.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXTextField", selectedText: "   ") },
            copyCapture: { _ in nil }
        )
        performDoubleTap(.option, on: monitor, startAt: 1.0)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.toastController.isShowing)

        // Over-length selection -> no popup, no toast.
        let oversized = String(repeating: "a", count: Constants.maxTextLength + 1)
        monitor.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXTextField", selectedText: oversized) },
            copyCapture: { _ in nil }
        )
        performDoubleTap(.option, on: monitor, startAt: 2.0)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.toastController.isShowing)
    }

    func testDoubleTapReusesFreshCachedSelectionAndIgnoresCachedClipboardFallback() async {
        let store = MemorySettingsStore()
        store.set(.doubleTapModifier, value: DoubleTapModifier.option.rawValue)
        let controller = makeController()
        let monitor = makeMonitor(settingsStore: store, popupController: controller)
        let app = MockApp(bundleID: "com.apple.TextEdit", pid: 5001)
        monitor.frontmostAppProvider = { app }
        monitor.currentMouseLocation = { CGPoint(x: 320, y: 240) }

        let cachedMonitor = MockSelectionMonitor()
        cachedMonitor.latestSelection = (
            SelectionContext(text: "cached live selection", sourceApp: AppIdentity(app)),
            nil
        )
        monitor.selectionMonitor = cachedMonitor
        monitor.retriever = SelectionRetrievalCoordinator(inspect: {
            XCTFail("Cached selection must avoid fresh retrieval")
            return AXElementInspector.Target()
        })

        performDoubleTap(.option, on: monitor, startAt: 1.0)
        await monitor.triggerTask?.value
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.currentActionContext?.selection.text, "cached live selection")
        XCTAssertEqual(controller.currentActionContext?.selection.cursorPosition, CGPoint(x: 320, y: 240))
        controller.hide()

        // Cached clipboard fallback is ignored so explicit retrieval runs.
        cachedMonitor.latestSelection = (
            SelectionContext(text: "stale clipboard", sourceApp: AppIdentity(app), isClipboardFallback: true),
            true
        )
        monitor.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXTextField", selectedText: "fresh ax") },
            copyCapture: { _ in nil }
        )
        performDoubleTap(.option, on: monitor, startAt: 2.0)
        await monitor.triggerTask?.value
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.currentActionContext?.selection.text, "fresh ax")
    }

    func testDoubleTapRespectsPasteboardDenialSlowTypeAndTargetSwitch() async {
        let store = MemorySettingsStore()
        store.set(.doubleTapModifier, value: DoubleTapModifier.option.rawValue)
        let controller = makeController()
        let monitor = makeMonitor(settingsStore: store, popupController: controller)
        let textEdit = MockApp(bundleID: "com.apple.TextEdit", pid: 6001)
        monitor.frontmostAppProvider = { textEdit }

        // Denied pasteboard disables copy fallback while still permitting AX reads.
        let copyAttempts = OSAllocatedUnfairLock(initialState: 0)
        monitor.pasteboardAccess = PasteboardAccessPolicy(read: { .denied })
        monitor.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXWebArea", selectedText: nil) },
            detailedCopyCapture: { _ in
                copyAttempts.withLock { $0 += 1 }
                return SelectionReadResponse(status: .copyBlocked)
            }
        )
        performDoubleTap(.option, on: monitor, startAt: 1.0)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(copyAttempts.withLock { $0 }, 0, "Denied pasteboard must withhold copy fallback")

        // Explicit triggers bypass slow pasteboard types, so the copy is attempted (and here
        // blocked downstream) instead of being withheld like a denied read.
        monitor.pasteboardAccess = PasteboardAccessPolicy(read: { .allowed })
        let item = NSPasteboardItem()
        item.setData(Data([0x01]), forType: NSPasteboard.PasteboardType("public.rtfd"))
        monitor.clipboardPasteboard.clearContents()
        monitor.clipboardPasteboard.writeObjects([item])
        performDoubleTap(.option, on: monitor, startAt: 2.0)
        await monitor.triggerTask?.value
        XCTAssertEqual(copyAttempts.withLock { $0 }, 1, "Explicit double-tap must attempt copy despite slow types")
        XCTAssertFalse(controller.isVisible)

        // App switch mid-retrieval aborts delivery.
        monitor.clipboardPasteboard.clearContents()
        monitor.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXGroup", selectedText: nil) },
            copyCapture: { _ in
                await MainActor.run {
                    monitor.frontmostAppProvider = { MockApp(bundleID: "com.apple.Safari", pid: 6002) }
                }
                return SelectionResult(text: "stale selection", strategy: .keyboardCopy)
            }
        )
        performDoubleTap(.option, on: monitor, startAt: 3.0)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)

        // Selection generation change mid-retrieval aborts delivery.
        let cachedMonitor = MockSelectionMonitor()
        monitor.selectionMonitor = cachedMonitor
        monitor.frontmostAppProvider = { textEdit }
        monitor.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXGroup", selectedText: nil) },
            copyCapture: { _ in
                await MainActor.run {
                    cachedMonitor.clearSelection()
                }
                return SelectionResult(text: "invalidated selection", strategy: .keyboardCopy)
            }
        )
        performDoubleTap(.option, on: monitor, startAt: 4.0)
        await monitor.triggerTask?.value
        XCTAssertFalse(controller.isVisible)

        monitor.start()
        monitor.stop()
    }

    func testScrollWheelCancelsInFlightTriggerWhileZeroDeltaMayBeginPreservesIt() async {
        let store = MemorySettingsStore()
        store.set(.doubleTapModifier, value: DoubleTapModifier.option.rawValue)
        let controller = makeController()
        let monitor = makeMonitor(settingsStore: store, popupController: controller)
        let safari = MockApp(bundleID: "com.apple.Safari", pid: 7001)
        monitor.frontmostAppProvider = { safari }
        monitor.policyResolver = { _ in
            AppPolicyContext(websiteRules: [WebsiteRule(pattern: "blocked.example.com", mode: .disabled)])
        }
        monitor.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXTextField", selectedText: "scroll check") },
            copyCapture: { _ in nil }
        )

        // 1. Real scroll cancels in-flight triggerTask before delivery.
        monitor.documentURLProvider = { _ in
            try? await Task.sleep(nanoseconds: 40_000_000)
            return URL(string: "https://allowed.example.com")
        }
        performDoubleTap(.option, on: monitor, startAt: 1.0)
        XCTAssertNotNil(monitor.triggerTask)
        monitor.handleScrollWheel(phase: .changed, deltaX: 0, deltaY: 5)
        XCTAssertNil(monitor.triggerTask)
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertFalse(controller.isVisible)

        // 2. Phantom zero-delta touch does not cancel in-flight triggerTask.
        performDoubleTap(.option, on: monitor, startAt: 2.0)
        XCTAssertNotNil(monitor.triggerTask)
        monitor.handleScrollWheel(phase: .mayBegin, deltaX: 0, deltaY: 0)
        await monitor.triggerTask?.value
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.currentActionContext?.selection.text, "scroll check")
    }

    func testSyntheticCopyKeyDownDoesNotCancelInFlightTrigger() async {
        let store = MemorySettingsStore()
        store.set(.doubleTapModifier, value: DoubleTapModifier.command.rawValue)
        let controller = makeController()
        let monitor = makeMonitor(settingsStore: store, popupController: controller)
        let whatsapp = MockApp(bundleID: "net.whatsapp.WhatsApp", pid: 7002)
        monitor.frontmostAppProvider = { whatsapp }
        monitor.policyResolver = { _ in AppPolicyContext(retrievalMode: .keyboardCopy) }
        monitor.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXGroup", selectedText: nil) },
            copyCapture: { _ in
                try? await Task.sleep(nanoseconds: 40_000_000)
                return SelectionResult(text: "copied from whatsapp", strategy: .keyboardCopy)
            }
        )

        performDoubleTap(.command, on: monitor, startAt: 1.0)
        XCTAssertNotNil(monitor.triggerTask)
        monitor.handleKeyDown(keyCode: 0x08, eventSourceUserData: KeyboardEventPoster.syntheticEventTag)
        XCTAssertNotNil(monitor.triggerTask)
        await monitor.triggerTask?.value
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.currentActionContext?.selection.text, "copied from whatsapp")

        controller.hide()
        performDoubleTap(.command, on: monitor, startAt: 2.0)
        XCTAssertNotNil(monitor.triggerTask)
        monitor.handleKeyDown(keyCode: 0x08)
        XCTAssertNil(monitor.triggerTask)
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertFalse(controller.isVisible)
    }

    // MARK: - Helpers

    private func makeController() -> PopupWindowController {
        let controller = PopupWindowController(pasteProbe: ImmediatePasteProbe())
        activeController = controller
        return controller
    }

    private func makeMonitor(
        settingsStore: MemorySettingsStore,
        popupController: PopupWindowController
    ) -> DoubleTapModifierMonitor {
        let name = NSPasteboard.Name("OpenClipTests-DoubleTap-\(UUID().uuidString)")
        pasteboardName = name
        let monitor = DoubleTapModifierMonitor(
            popupController: popupController,
            settingsStore: settingsStore
        )
        monitor.frontmostAppProvider = { MockApp(bundleID: "com.apple.TextEdit", pid: 1001) }
        monitor.isExcludedBundle = { _ in false }
        monitor.policyResolver = { _ in .default }
        monitor.currentCursorProvider = { .beam }
        monitor.clipboardPasteboard = NSPasteboard(name: name)
        activeMonitor = monitor
        return monitor
    }

    private func performDoubleTap(
        _ flags: NSEvent.ModifierFlags,
        on monitor: DoubleTapModifierMonitor,
        startAt time: TimeInterval = 1.0
    ) {
        monitor.handleFlagsChanged(flags, timestamp: time)
        monitor.handleFlagsChanged([], timestamp: time + 0.05)
        monitor.handleFlagsChanged(flags, timestamp: time + 0.12)
        monitor.handleFlagsChanged([], timestamp: time + 0.17)
    }
}

@MainActor
private final class MockSelectionMonitor: SelectionMonitoring {
    var onSelection: ((SelectionContext, Bool?) -> Void)?
    var latestSelection: (context: SelectionContext, canPaste: Bool?)?
    var selectionGeneration: UInt64? = 0

    func currentSelection(for bundleID: String?) async -> (context: SelectionContext, canPaste: Bool?)? {
        synchronousSelection(for: bundleID)
    }

    func clearSelection() {
        selectionGeneration = (selectionGeneration ?? 0) &+ 1
        latestSelection = nil
    }

    func start() {}
    func stop() {}
}

private struct ImmediatePasteProbe: PasteAvailabilityProbing {
    func canPaste(in app: NSRunningApplication?, policy: AppPolicyContext) async -> Bool? { true }
}

private final class MockApp: NSRunningApplication {
    private let bundleID: String?
    private let pid: pid_t

    init(bundleID: String?, pid: pid_t) {
        self.bundleID = bundleID
        self.pid = pid
        super.init()
    }

    override var bundleIdentifier: String? { bundleID }
    override var processIdentifier: pid_t { pid }
}
