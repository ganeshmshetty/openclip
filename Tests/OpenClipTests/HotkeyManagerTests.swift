import XCTest
import AppKit
import KeyboardShortcuts
import OpenSelection
@testable import OpenClip
@testable import Core

/// Hotkey trigger gating: ⌥⌘C obeys Pause, app exclusion, per-app `disabled` rules and the text
/// length contract. "Appear Automatically" does not gate it.
@MainActor
final class HotkeyManagerTests: XCTestCase {
    /// Rules saved by these tests go here, never to the user's real `~/.openclip/rules.json` (#139).
    private var tempRulesURL: URL!

    override func setUp() async throws {
        try await super.setUp()
        tempRulesURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rules-\(UUID().uuidString).json")
        await MainActor.run {
            TestIsolation.reset()
            BrowserDocumentURL.clearCache()
            HotkeyManager.shared.selectionMonitor = nil
            HotkeyManager.shared.retriever = nil
            HotkeyManager.shared.frontmostPIDProvider = { 1001 }
            HotkeyManager.shared.clipboardPasteboard = NSPasteboard(
                name: NSPasteboard.Name("OpenClipTests-Hotkey-\(UUID().uuidString)")
            )
            HotkeyManager.shared.pasteboardAccess = PasteboardAccessPolicy()
            HotkeyManager.shared.didLogPasteboardDenied = false
            HotkeyManager.shared.didLogSlowPasteboard = false
            HotkeyManager.shared.togglePopupTask?.cancel()
            HotkeyManager.shared.resetDocumentURLProviders()
        }
    }

    override func tearDown() async throws {
        HotkeyManager.shared.clipboardPasteboard = .general
        HotkeyManager.shared.frontmostPIDProvider = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        HotkeyManager.shared.retriever = nil
        HotkeyManager.shared.pasteboardAccess = PasteboardAccessPolicy()
        HotkeyManager.shared.didLogPasteboardDenied = false
        HotkeyManager.shared.didLogSlowPasteboard = false
        HotkeyManager.shared.togglePopupTask?.cancel()
        HotkeyManager.shared.resetDocumentURLProviders()
        BrowserDocumentURL.clearCache()
        try? FileManager.default.removeItem(at: tempRulesURL)
        try await super.tearDown()
    }

    func testPerActionRetrievalRejectsChangedTargetWithoutRequestedPID() async {
        let manager = HotkeyManager.shared
        manager.frontmostPIDProvider = { 2002 }
        let result = await manager.collectTrigger(frontmostApp: MockFrontmostApp(bundleID: "com.apple.TextEdit"))
        XCTAssertNil(result)
    }

    func testPerActionRetrievalRejectsSwitchDuringFreshRetrieval() async {
        let manager = HotkeyManager.shared
        manager.selectionMonitor = nil
        manager.retriever = SelectionRetrievalCoordinator(
            inspect: { _ in AXElementInspector.Target() },
            copyCapture: { _ in
                await MainActor.run { manager.frontmostPIDProvider = { 2002 } }
                return SelectionResult(text: "stale text", strategy: .keyboardCopy)
            }
        )
        let result = await manager.collectTrigger(frontmostApp: MockFrontmostApp(bundleID: "com.sublimetext.4"))
        XCTAssertNil(result)
    }

    func testStructuredOutcomeExplainsTargetSwitchDuringRetrieval() async {
        let manager = HotkeyManager.shared
        manager.retriever = SelectionRetrievalCoordinator(
            inspect: { _ in AXElementInspector.Target() },
            copyCapture: { _ in
                await MainActor.run { manager.frontmostPIDProvider = { 2002 } }
                return SelectionResult(text: "old selection", strategy: .keyboardCopy)
            })
        let response = await manager.collectTriggerResponse(frontmostApp: MockFrontmostApp(bundleID: "com.sublimetext.4"))
        XCTAssertEqual(response.status, .targetChanged)
        XCTAssertNil(response.context)
    }

    func testFieldChangeDuringReadRejectsLateResult() async {
        let manager = HotkeyManager.shared
        let monitor = MockSelectionMonitor()
        manager.selectionMonitor = monitor
        manager.retriever = SelectionRetrievalCoordinator(
            inspect: { _ in AXElementInspector.Target() },
            copyCapture: { _ in
                await MainActor.run { monitor.clearSelection() }
                return SelectionResult(text: "old field", strategy: .keyboardCopy)
            })
        let response = await manager.collectTriggerResponse(frontmostApp: MockFrontmostApp(bundleID: "com.sublimetext.4"))
        XCTAssertEqual(response.status, .targetChanged)
        XCTAssertNil(response.context)
    }

    func testClipboardFallbackRetainsReadFailure() async {
        let manager = HotkeyManager.shared
        let board = HotkeyManager.shared.clipboardPasteboard
        let snapshot = PasteboardSnapshot.capture(board)
        defer { snapshot.restore(to: board) }
        board.clearContents()
        board.setString("fallback text", forType: .string)
        manager.retriever = SelectionRetrievalCoordinator(
            inspect: { _ in AXElementInspector.Target() },
            detailedCopyCapture: { _ in SelectionReadResponse(status: .copyBlocked) })
        let response = await manager.collectTriggerResponse(frontmostApp: MockFrontmostApp(bundleID: "com.sublimetext.4"))
        XCTAssertEqual(response.status, .clipboardFallback)
        XCTAssertEqual(response.retrievalStatus, .copyBlocked)
        XCTAssertEqual(response.context?.text, "fallback text")
    }

    func testHotkeyWaitsForPendingDragReadAndReusesIt() async {
        let manager = HotkeyManager.shared
        let app = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        let store = MemorySettingsStore()
        store.set(.isMouseHoldEnabled, value: false)
        store.set(.isAppEnabled, value: false)
        let monitor = MacSelectionMonitor(settingsStore: store)
        monitor.frontmostAppProvider = { app }
        monitor.isExcludedBundle = { _ in false }
        monitor.isSystemChromeAt = { _ in false }
        monitor.windowAtPoint = { _ in nil }
        monitor.currentCursorProvider = { .unknown }
        monitor.policyResolver = { _ in .default }
        monitor.retriever = SelectionRetrievalCoordinator(inspect: { _ in
            Thread.sleep(forTimeInterval: 0.01)
            return AXElementInspector.Target(role: "AXTextField", selectedText: "drag selection")
        }, copyCapture: { _ in XCTFail("AX drag must not post copy"); return nil })
        manager.selectionMonitor = monitor
        manager.retriever = SelectionRetrievalCoordinator(inspect: { _ in
            XCTFail("Pending drag result must be reused"); return AXElementInspector.Target()
        })
        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: app, cursor: CGPoint(x: 200, y: 150), clickCount: 1)
        let response = await manager.collectTriggerResponse(frontmostApp: app)
        XCTAssertEqual(response.status, .selection)
        XCTAssertEqual(response.context?.text, "drag selection")
        XCTAssertEqual(response.context?.selectionGeneration, monitor.selectionGeneration)
    }

    func testPaletteOpensSynchronouslyFromCachedSelection() {
        let manager = HotkeyManager.shared
        let controller = PopupWindowController(pasteProbe: ImmediateSearchPasteProbe())
        manager.setup(popupController: controller)
        let monitor = MockSelectionMonitor()
        let app = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        monitor.latestSelection = (SelectionContext(text: "cached selection", sourceApp: AppIdentity(app)), true)
        manager.selectionMonitor = monitor
        manager.retriever = SelectionRetrievalCoordinator(inspect: { _ in
            XCTFail("A valid cached selection must not trigger a new read")
            return AXElementInspector.Target()
        })
        defer { controller.hide() }

        manager.handleTogglePopup(frontmostApp: app)

        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.mode, .search)
        XCTAssertEqual(controller.currentActionContext?.selection.text, "cached selection")
    }

    func testColdPaletteUsesClipboardWithoutInspection() {
        let manager = HotkeyManager.shared
        let controller = PopupWindowController(pasteProbe: ImmediateSearchPasteProbe())
        manager.setup(popupController: controller)
        manager.selectionMonitor = MockSelectionMonitor()
        manager.retriever = SelectionRetrievalCoordinator(inspect: { _ in
            XCTFail("A focused palette must not inspect itself or wait for AX")
            return AXElementInspector.Target()
        }, copyCapture: { _ in XCTFail("A focused palette must not post copy"); return nil })
        let board = HotkeyManager.shared.clipboardPasteboard
        let snapshot = PasteboardSnapshot.capture(board)
        defer { controller.hide(); snapshot.restore(to: board) }
        board.clearContents()
        board.setString("clipboard at invocation", forType: .string)

        manager.handleTogglePopup(frontmostApp: MockFrontmostApp(bundleID: "com.apple.TextEdit"))
        board.clearContents()
        board.setString("new clipboard while searching", forType: .string)

        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.mode, .search)
        XCTAssertEqual(controller.currentActionContext?.selection.text, "clipboard at invocation")
        XCTAssertEqual(controller.currentActionContext?.selection.source, .clipboard)
        XCTAssertEqual(board.string(forType: .string), "new clipboard while searching")
    }

    func testOpeningPaletteCancelsPendingPassiveSelectionBeforeTakingFocus() {
        let manager = HotkeyManager.shared
        let controller = PopupWindowController(pasteProbe: ImmediateSearchPasteProbe())
        manager.setup(popupController: controller)
        let monitor = MacSelectionMonitor(settingsStore: MemorySettingsStore())
        let pending = Task<Void, Never> { @MainActor in try? await Task.sleep(for: .seconds(10)) }
        monitor.debounceTask = pending
        let generation = monitor.selectionGeneration
        manager.selectionMonitor = monitor
        manager.retriever = SelectionRetrievalCoordinator(inspect: { _ in AXElementInspector.Target() })
        // Clipboard text so the palette opens instead of the empty-clipboard toast (CI starts empty).
        let board = HotkeyManager.shared.clipboardPasteboard
        let snapshot = PasteboardSnapshot.capture(board)
        defer { controller.hide(); snapshot.restore(to: board) }
        board.clearContents()
        board.setString("clipboard at invocation", forType: .string)

        manager.handleTogglePopup(frontmostApp: MockFrontmostApp(bundleID: "com.apple.TextEdit"))

        XCTAssertTrue(pending.isCancelled)
        XCTAssertNil(monitor.debounceTask)
        XCTAssertNotEqual(monitor.selectionGeneration, generation)
        XCTAssertTrue(controller.isVisible)
    }

    /// "Appear Automatically" off stops the popup following selections; the explicit hotkey must still work.
    func testAutomaticAppearanceOffStillAllowsTheHotkey() {
        let store = MemorySettingsStore()
        store.set(.isAppEnabled, value: false)
        let app = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        XCTAssertTrue(HotkeyManager.triggerAllowed(frontmost: app, settingsStore: store))
    }

    func testNoIdentifiableTargetNeverTriggers() {
        // Covers a nil app and a nil bundle ID; neither may fall back to OpenClip itself.
        XCTAssertFalse(HotkeyManager.triggerAllowed(frontmost: nil))
        XCTAssertFalse(HotkeyManager.triggerAllowed(frontmost: MockFrontmostApp(bundleID: nil)))
    }

    func testExcludedAppsNeverTrigger() {
        // A bundle from AppFilter's exclusion list must be rejected even when enabled.
        let excluded = MockFrontmostApp(bundleID: "com.adobe.photoshop")
        XCTAssertFalse(HotkeyManager.triggerAllowed(frontmost: excluded))
    }

    func testAppWithDisabledRuleNeverTriggers() {
        RuleEngine.shared.addOrUpdateRule(AppRule(bundleIdentifiers: ["com.test.disabled"], disabled: true), saveURL: tempRulesURL)
        let app = MockFrontmostApp(bundleID: "com.test.disabled")
        XCTAssertFalse(HotkeyManager.triggerAllowed(frontmost: app))
    }

    func testAppWithHotkeyOnlyRuleTriggers() {
        RuleEngine.shared.addOrUpdateRule(AppRule(bundleIdentifiers: ["com.test.hotkeyonly"], hotkeyOnly: true), saveURL: tempRulesURL)
        let app = MockFrontmostApp(bundleID: "com.test.hotkeyonly")
        XCTAssertTrue(HotkeyManager.triggerAllowed(frontmost: app))
    }

    func testOrdinaryForegroundAppTriggers() {
        let ordinary = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        XCTAssertTrue(HotkeyManager.triggerAllowed(frontmost: ordinary))
    }

    func testPauseUntilTimestampBlocksTrigger() {
        let store = MemorySettingsStore()
        let app = MockFrontmostApp(bundleID: "com.apple.TextEdit")

        // Unpaused: allowed
        store.set(.pauseUntilTimestamp, value: 0.0)
        XCTAssertTrue(HotkeyManager.triggerAllowed(frontmost: app, settingsStore: store))

        // Paused in future: blocked
        store.set(.pauseUntilTimestamp, value: Date().timeIntervalSince1970 + 1800)
        XCTAssertFalse(HotkeyManager.triggerAllowed(frontmost: app, settingsStore: store))

        // Expired pause in past: allowed
        store.set(.pauseUntilTimestamp, value: Date().timeIntervalSince1970 - 10)
        XCTAssertTrue(HotkeyManager.triggerAllowed(frontmost: app, settingsStore: store))
    }

    func testActionHotkeyNameIsDeterministicAndUnique() {
        let nameA = KeyboardShortcuts.Name.actionHotkey("com.example.one")
        let nameA2 = KeyboardShortcuts.Name.actionHotkey("com.example.one")
        let nameB = KeyboardShortcuts.Name.actionHotkey("com.example.two")
        XCTAssertEqual(nameA, nameA2)
        XCTAssertNotEqual(nameA, nameB)
    }

    func testRunBoundActionPerformsActionOnController() async throws {
        let controller = PopupWindowController()
        let performedExpectation = expectation(description: "Bound action performed")
        let action = BoundTestAction(id: "test.bound") {
            performedExpectation.fulfill()
        }
        let app = AppIdentity(NSRunningApplication.current)
        let selection = SelectionContext(
            text: "sample text",
            sourceApp: app,
            cursorPosition: .zero,
            selectionBounds: nil,
            timestamp: Date(),
            appPolicy: .default
        )
        let context = ActionContext(selection: selection, modifiers: [])
        controller.runBoundAction(action, with: context)
        await fulfillment(of: [performedExpectation], timeout: 2.0)
    }

    func testCollectTriggerReusesMonitoredSelection() async throws {
        let manager = HotkeyManager.shared
        let monitor = MockSelectionMonitor()
        let app = AppIdentity(bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit")
        let selection = SelectionContext(
            text: "monitored text",
            sourceApp: app,
            cursorPosition: CGPoint(x: 50, y: 50),
            selectionBounds: CGRect(x: 10, y: 10, width: 100, height: 20),
            timestamp: Date(),
            appPolicy: .default
        )
        monitor.latestSelection = (context: selection, canPaste: true)
        manager.selectionMonitor = monitor

        let frontmost = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        let trigger = await manager.collectTrigger(frontmostApp: frontmost)

        let result = try XCTUnwrap(trigger)
        XCTAssertEqual(result.context.text, "monitored text")
        XCTAssertEqual(result.canPaste, true)
        XCTAssertEqual(result.context.selectionBounds, CGRect(x: 10, y: 10, width: 100, height: 20))
    }

    func testCollectTriggerIgnoresMismatchedMonitoredSelection() async throws {
        let manager = HotkeyManager.shared
        let monitor = MockSelectionMonitor()
        let app = AppIdentity(bundleIdentifier: "com.apple.Safari", localizedName: "Safari")
        let selection = SelectionContext(
            text: "safari text",
            sourceApp: app,
            cursorPosition: .zero,
            selectionBounds: nil,
            timestamp: Date(),
            appPolicy: .default
        )
        monitor.latestSelection = (context: selection, canPaste: false)
        manager.selectionMonitor = monitor

        let frontmost = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        // Mismatched bundle IDs yield no monitored selection.
        let trigger = await manager.collectTrigger(frontmostApp: frontmost)
        XCTAssertNotEqual(trigger?.context.text, "safari text")
    }

    func testResolveSynchronousTriggerReusesMonitoredSelection() {
        let manager = HotkeyManager.shared
        let monitor = MockSelectionMonitor()
        let app = AppIdentity(bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit")
        let selection = SelectionContext(
            text: "monitored sync text",
            sourceApp: app,
            cursorPosition: CGPoint(x: 50, y: 50),
            selectionBounds: CGRect(x: 10, y: 10, width: 100, height: 20),
            timestamp: Date(),
            appPolicy: .default
        )
        monitor.latestSelection = (context: selection, canPaste: true)
        manager.selectionMonitor = monitor

        let frontmost = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        let trigger = manager.resolveSynchronousTrigger(frontmostApp: frontmost)

        let result = try? XCTUnwrap(trigger)
        XCTAssertEqual(result?.context.text, "monitored sync text")
        XCTAssertEqual(result?.canPaste, true)
    }

    func testResolveSynchronousTriggerFallsBackToClipboardWhenNoMonitoredSelection() {
        let manager = HotkeyManager.shared
        let monitor = MockSelectionMonitor()
        manager.selectionMonitor = monitor

        let pasteboard = HotkeyManager.shared.clipboardPasteboard
        pasteboard.clearContents()
        pasteboard.setString("fallback clipboard text", forType: .string)

        let frontmost = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        let trigger = manager.resolveSynchronousTrigger(frontmostApp: frontmost)

        let result = try? XCTUnwrap(trigger)
        XCTAssertEqual(result?.context.text, "fallback clipboard text")
        XCTAssertEqual(result?.context.isClipboardFallback, true)
    }

    func testResolveSynchronousTriggerFallsBackToEmptyContextWhenClipboardEmpty() {
        let manager = HotkeyManager.shared
        let monitor = MockSelectionMonitor()
        manager.selectionMonitor = monitor

        let pasteboard = HotkeyManager.shared.clipboardPasteboard
        pasteboard.clearContents()

        let frontmost = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        let trigger = manager.resolveSynchronousTrigger(frontmostApp: frontmost)

        let result = try? XCTUnwrap(trigger)
        XCTAssertEqual(result?.context.text, "")
        XCTAssertEqual(result?.context.isClipboardFallback, false)
    }

    /// Issue #74: a clipboard manager dismissing itself can report a nil frontmost app; the hotkey must still fire from the clipboard.
    func testResolveSynchronousTriggerFallsBackToClipboardWhenFrontmostAppIsNil() {
        let manager = HotkeyManager.shared
        let monitor = MockSelectionMonitor()
        manager.selectionMonitor = monitor

        let pasteboard = HotkeyManager.shared.clipboardPasteboard
        pasteboard.clearContents()
        pasteboard.setString("clipboard from Paste app", forType: .string)

        let trigger = manager.resolveSynchronousTrigger(frontmostApp: nil)

        let result = try? XCTUnwrap(trigger)
        XCTAssertEqual(result?.context.text, "clipboard from Paste app")
        XCTAssertEqual(result?.context.isClipboardFallback, true)
        // No identifiable app → sourceApp has nil bundle ID
        XCTAssertNil(result?.context.sourceApp.bundleIdentifier)
    }

    func testResolveSynchronousTriggerFallsBackToEmptyWhenFrontmostAppNilAndClipboardEmpty() {
        let manager = HotkeyManager.shared
        let monitor = MockSelectionMonitor()
        manager.selectionMonitor = monitor

        let pasteboard = HotkeyManager.shared.clipboardPasteboard
        pasteboard.clearContents()

        let trigger = manager.resolveSynchronousTrigger(frontmostApp: nil)

        let result = try? XCTUnwrap(trigger)
        XCTAssertEqual(result?.context.text, "")
        XCTAssertEqual(result?.context.isClipboardFallback, false)
    }

    func testResolveSynchronousTriggerRespectsGlobalPauseEvenWithNilFrontmostApp() {
        let manager = HotkeyManager.shared
        let store = MemorySettingsStore()
        store.set(.pauseUntilTimestamp, value: Date().timeIntervalSince1970 + 1800)

        let pasteboard = HotkeyManager.shared.clipboardPasteboard
        pasteboard.clearContents()
        pasteboard.setString("should not appear", forType: .string)

        let trigger = manager.resolveSynchronousTrigger(frontmostApp: nil, settingsStore: store)
        XCTAssertNil(trigger)
    }

    func testCollectTriggerRejectsMismatchedRequestedPID() async throws {
        let manager = HotkeyManager.shared
        let monitor = MockSelectionMonitor()
        let app = AppIdentity(bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit")
        let selection = SelectionContext(
            text: "monitored text",
            sourceApp: app,
            cursorPosition: CGPoint(x: 50, y: 50),
            selectionBounds: CGRect(x: 10, y: 10, width: 100, height: 20),
            timestamp: Date(),
            appPolicy: .default
        )
        monitor.latestSelection = (context: selection, canPaste: true)
        manager.selectionMonitor = monitor

        let frontmost = MockFrontmostApp(bundleID: "com.apple.TextEdit", pid: 99999)
        // With a requestedPID that does not match the actual frontmost app, trigger is refused
        let trigger = await manager.collectTrigger(frontmostApp: frontmost, requestedPID: 99999)
        XCTAssertNil(trigger)
    }

    func testHandleActionHotkeyExecutesWhenEnabled() async throws {
        let manager = HotkeyManager.shared
        let controller = PopupWindowController()
        manager.setup(popupController: controller)

        let performedExpectation = expectation(description: "Action executed")
        let action = BoundTestAction(id: "test.enabled.hotkey") {
            performedExpectation.fulfill()
        }
        ActionCoordinator.shared.register(action: action)

        let app = AppIdentity(NSRunningApplication.current)
        let selection = SelectionContext(
            text: "sample text",
            sourceApp: app,
            cursorPosition: .zero,
            selectionBounds: nil,
            timestamp: Date(),
            appPolicy: .default
        )
        controller.startTestSession(for: selection)

        let store = MemorySettingsStore()
        manager.handleActionHotkey("test.enabled.hotkey", settingsStore: store)
        await fulfillment(of: [performedExpectation], timeout: 2.0)
    }

    func testHandleActionHotkeyRejectsDisabledAction() async throws {
        let manager = HotkeyManager.shared
        let controller = PopupWindowController()
        manager.setup(popupController: controller)

        var performed = false
        let action = BoundTestAction(id: "test.disabled.hotkey") {
            performed = true
        }
        ActionCoordinator.shared.register(action: action)

        let app = AppIdentity(NSRunningApplication.current)
        let selection = SelectionContext(
            text: "sample text",
            sourceApp: app,
            cursorPosition: .zero,
            selectionBounds: nil,
            timestamp: Date(),
            appPolicy: .default
        )
        controller.startTestSession(for: selection)

        let store = MemorySettingsStore()
        store.set(.disabledActionIDs, value: ["test.disabled.hotkey"])

        manager.handleActionHotkey("test.disabled.hotkey", settingsStore: store)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(performed)
    }

    func testHandleActionHotkeyRejectsDisabledPackage() async throws {
        let manager = HotkeyManager.shared
        let controller = PopupWindowController()
        manager.setup(popupController: controller)

        var performed = false
        let action = BoundTestAction(
            id: "pkg123.action",
            chrome: ActionChrome(source: .extensionPkg(packageID: "pkg123"))
        ) {
            performed = true
        }
        ActionCoordinator.shared.register(action: action)

        let app = AppIdentity(NSRunningApplication.current)
        let selection = SelectionContext(
            text: "sample text",
            sourceApp: app,
            cursorPosition: .zero,
            selectionBounds: nil,
            timestamp: Date(),
            appPolicy: .default
        )
        controller.startTestSession(for: selection)

        let store = MemorySettingsStore()
        store.set(.disabledPackages, value: ["pkg123"])

        manager.handleActionHotkey("pkg123.action", settingsStore: store)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(performed)
    }

    func testHandleActionHotkeyRejectsDisabledExtensionGroupParent() async throws {
        let manager = HotkeyManager.shared
        let controller = PopupWindowController()
        manager.setup(popupController: controller)

        var performed = false
        let parentGroup = BoundTestAction(
            id: "pkg123.group",
            chrome: ActionChrome(popupBehavior: .showSubActions)
        ) {}
        let childAction = BoundTestAction(
            id: "pkg123.group.child",
            chrome: ActionChrome()
        ) {
            performed = true
        }
        ActionCoordinator.shared.register(action: parentGroup)
        ActionCoordinator.shared.register(action: childAction)

        let app = AppIdentity(NSRunningApplication.current)
        let selection = SelectionContext(
            text: "sample text",
            sourceApp: app,
            cursorPosition: .zero,
            selectionBounds: nil,
            timestamp: Date(),
            appPolicy: .default
        )
        controller.startTestSession(for: selection)

        let store = MemorySettingsStore()
        store.set(.disabledActionIDs, value: ["pkg123.group"])

        manager.handleActionHotkey("pkg123.group.child", settingsStore: store)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(performed)
    }

    func testHandleActionHotkeyRespectsProviderDeclaredParentMembership() async throws {
        let manager = HotkeyManager.shared
        let controller = PopupWindowController()
        manager.setup(popupController: controller)
        let performed = expectation(description: "Enabled child executes")
        var executions = 0
        let child = BoundTestAction(id: "test.canonical.child") {
            executions += 1
            performed.fulfill()
        }
        let parent = CustomGroupAction(
            id: "test.provider.group", title: "Tools", iconName: "folder", memberActionIDs: [child.id]
        )
        ActionCoordinator.shared.register(action: parent)
        ActionCoordinator.shared.register(action: child)
        controller.startTestSession(for: SelectionContext(
            text: "sample text", sourceApp: AppIdentity(NSRunningApplication.current)
        ))
        let store = MemorySettingsStore()
        store.set(.disabledActionIDs, value: [parent.id])

        manager.handleActionHotkey(child.id, settingsStore: store)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(executions, 0)

        store.set(.disabledActionIDs, value: [])
        manager.handleActionHotkey(child.id, settingsStore: store)
        await fulfillment(of: [performed], timeout: 2)
        XCTAssertEqual(executions, 1)
    }

    func testCollectTriggerPreservesCompletePayloadInCachedPath() async throws {
        let manager = HotkeyManager.shared
        let mockMonitor = MockSelectionMonitor()
        manager.selectionMonitor = mockMonitor

        let app = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        let sourceApp = AppIdentity(app)
        let sampleFlavors = [PasteboardFlavor(type: "public.utf8-plain-text", data: Data("Cached sample text".utf8))]
        let context = SelectionContext(
            text: "Cached sample text",
            sourceApp: sourceApp,
            cursorPosition: CGPoint(x: 100, y: 100),
            mouseDownLocation: CGPoint(x: 90, y: 90),
            selectionBounds: CGRect(x: 10, y: 20, width: 100, height: 30),
            timestamp: Date(),
            appPolicy: .default,
            isClipboardFallback: false,
            html: "<p>Cached sample text</p>",
            rtf: "{\\rtf1 Cached sample text}",
            flavors: sampleFlavors
        )
        mockMonitor.latestSelection = (context: context, canPaste: true)

        let trigger = await manager.collectTrigger(frontmostApp: app)
        let resolved = try XCTUnwrap(trigger)
        XCTAssertEqual(resolved.context.text, "Cached sample text")
        XCTAssertEqual(resolved.context.html, "<p>Cached sample text</p>")
        XCTAssertEqual(resolved.context.rtf, "{\\rtf1 Cached sample text}")
        XCTAssertEqual(resolved.context.flavors, sampleFlavors)
    }

    func testResolveSynchronousTriggerPreservesCompletePayloadInCachedPath() throws {
        let manager = HotkeyManager.shared
        let mockMonitor = MockSelectionMonitor()
        manager.selectionMonitor = mockMonitor

        let app = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        let sourceApp = AppIdentity(app)
        let sampleFlavors = [PasteboardFlavor(type: "public.utf8-plain-text", data: Data("Sync sample text".utf8))]
        let context = SelectionContext(
            text: "Sync sample text",
            sourceApp: sourceApp,
            cursorPosition: CGPoint(x: 100, y: 100),
            mouseDownLocation: CGPoint(x: 90, y: 90),
            selectionBounds: CGRect(x: 10, y: 20, width: 100, height: 30),
            timestamp: Date(),
            appPolicy: .default,
            isClipboardFallback: false,
            html: "<p>Sync sample text</p>",
            rtf: "{\\rtf1 Sync sample text}",
            flavors: sampleFlavors
        )
        mockMonitor.latestSelection = (context: context, canPaste: true)

        let trigger = manager.resolveSynchronousTrigger(frontmostApp: app)
        let resolved = try XCTUnwrap(trigger)
        XCTAssertEqual(resolved.context.text, "Sync sample text")
        XCTAssertEqual(resolved.context.html, "<p>Sync sample text</p>")
        XCTAssertEqual(resolved.context.rtf, "{\\rtf1 Sync sample text}")
        XCTAssertEqual(resolved.context.flavors, sampleFlavors)
    }

    func testCollectTriggerPreservesCompletePayloadInFreshPath() async throws {
        let manager = HotkeyManager.shared
        manager.selectionMonitor = nil

        let app = MockFrontmostApp(bundleID: "com.sublimetext.4")
        let sampleFlavors = [
            PasteboardFlavor(type: "public.html", data: Data("<p>Fresh text</p>".utf8)),
            PasteboardFlavor(type: "com.apple.custom", data: Data([10, 20, 30]))
        ]

        manager.retriever = SelectionRetrievalCoordinator(
            inspect: { _ in
                AXElementInspector.Target()
            },
            copyCapture: { _ in
                SelectionResult(
                    text: "Fresh text",
                    bounds: CGRect(x: 10, y: 20, width: 30, height: 40),
                    html: "<p>Fresh text</p>",
                    rtf: "{\\rtf1 Fresh text}",
                    flavors: sampleFlavors,
                    strategy: .keyboardCopy
                )
            }
        )

        let trigger = await manager.collectTrigger(frontmostApp: app)
        let resolved = try XCTUnwrap(trigger)
        XCTAssertEqual(resolved.context.text, "Fresh text")
        XCTAssertEqual(resolved.context.html, "<p>Fresh text</p>")
        XCTAssertEqual(resolved.context.rtf, "{\\rtf1 Fresh text}")
        XCTAssertEqual(resolved.context.flavors, sampleFlavors)
    }

    func testCollectTriggerBlockedOnDisabledWebsiteEvenWithCachedSelection() async {
        let manager = HotkeyManager.shared
        RuleEngine.shared.setWebsite("claude.ai", mode: .disabled, saveURL: tempRulesURL)
        let safari = MockFrontmostApp(bundleID: "com.apple.Safari")
        let monitor = MockSelectionMonitor()
        monitor.latestSelection = (
            SelectionContext(text: "cached text", sourceApp: AppIdentity(safari)),
            true
        )
        manager.selectionMonitor = monitor
        manager.documentURLProvider = { _ in URL(string: "https://claude.ai/chat/1") }
        manager.retriever = SelectionRetrievalCoordinator(inspect: {
            XCTFail("Disabled website must block action hotkey before retrieval")
            return AXElementInspector.Target()
        })

        let response = await manager.collectTriggerResponse(frontmostApp: safari)
        XCTAssertEqual(response.status, .policyBlocked)
        XCTAssertNil(response.context)
    }

    func testCollectTriggerAllowedOnHotkeyOnlyWebsiteAndSectionOverride() async throws {
        let manager = HotkeyManager.shared
        let safari = MockFrontmostApp(bundleID: "com.apple.Safari")

        // Only a .hotkeyOnly rule: skips document URL inspection and allows retrieval.
        RuleEngine.shared.setWebsite("claude.ai", mode: .hotkeyOnly, saveURL: tempRulesURL)
        manager.documentURLProvider = { _ in
            XCTFail("URL lookup is skipped when no disabled website rule exists")
            return nil
        }
        manager.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXTextArea", selectedText: "site hotkey text") },
            copyCapture: { _ in nil }
        )
        let first = await manager.collectTriggerResponse(frontmostApp: safari)
        XCTAssertEqual(first.status, .selection)
        XCTAssertEqual(first.context?.text, "site hotkey text")

        // Site .disabled + section .hotkeyOnly: inspects URL and allows the matching section.
        RuleEngine.shared.setWebsite("claude.ai", mode: .disabled, saveURL: tempRulesURL)
        RuleEngine.shared.setWebsite("claude.ai/artifacts/*", mode: .hotkeyOnly, saveURL: tempRulesURL)
        manager.documentURLProvider = { _ in URL(string: "https://claude.ai/artifacts/123") }

        let second = await manager.collectTriggerResponse(frontmostApp: safari)
        XCTAssertEqual(second.status, .selection)
        XCTAssertEqual(second.context?.text, "site hotkey text")
    }

    func testTogglePopupIgnoresStaleCacheAndBlocksDisabledWebsite() async {
        let manager = HotkeyManager.shared
        let controller = PopupWindowController(pasteProbe: ImmediateSearchPasteProbe())
        manager.setup(popupController: controller)
        let board = HotkeyManager.shared.clipboardPasteboard
        let snapshot = PasteboardSnapshot.capture(board)
        defer { controller.hide(); snapshot.restore(to: board) }
        board.clearContents()
        board.setString("clipboard text", forType: .string)

        RuleEngine.shared.setWebsite("claude.ai", mode: .disabled, saveURL: tempRulesURL)
        let safari = MockFrontmostApp(bundleID: "com.apple.Safari")
        let store = MemorySettingsStore()

        // Stale cached URL from an allowed tab must NOT bypass fresh documentURLProvider inspection.
        manager.documentURLProvider = { _ in URL(string: "https://claude.ai/chat/1") }
        manager.cachedDocumentURLProvider = { _ in .some(URL(string: "https://allowed.example.com")) }
        manager.handleTogglePopup(frontmostApp: safari, settingsStore: store)
        await manager.togglePopupTask?.value
        XCTAssertFalse(controller.isVisible)

        // Switching back to an allowed tab opens once fresh documentURLProvider confirms it.
        manager.documentURLProvider = { _ in URL(string: "https://allowed.example.com") }
        manager.handleTogglePopup(frontmostApp: safari, settingsStore: store)
        await manager.togglePopupTask?.value
        XCTAssertTrue(controller.isVisible)
    }

    func testTogglePopupAllowsHotkeyOnlyWebsiteAndNonBrowserApps() async {
        let manager = HotkeyManager.shared
        let controller = PopupWindowController(pasteProbe: ImmediateSearchPasteProbe())
        manager.setup(popupController: controller)
        let board = HotkeyManager.shared.clipboardPasteboard
        let snapshot = PasteboardSnapshot.capture(board)
        defer { controller.hide(); snapshot.restore(to: board) }
        board.clearContents()
        board.setString("clipboard text", forType: .string)
        let store = MemorySettingsStore()

        // 1. Hotkey-only site opens synchronously without URL lookup.
        RuleEngine.shared.setWebsite("claude.ai", mode: .hotkeyOnly, saveURL: tempRulesURL)
        manager.documentURLProvider = { _ in
            XCTFail("URL lookup is skipped when no disabled website rule exists")
            return nil
        }
        let safari = MockFrontmostApp(bundleID: "com.apple.Safari")
        manager.handleTogglePopup(frontmostApp: safari, settingsStore: store)
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.mode, .search)
        controller.hide()

        // 2. Disabled site + hotkey-only section resolves async and opens palette.
        RuleEngine.shared.setWebsite("claude.ai", mode: .disabled, saveURL: tempRulesURL)
        RuleEngine.shared.setWebsite("claude.ai/code/*", mode: .hotkeyOnly, saveURL: tempRulesURL)
        manager.documentURLProvider = { _ in URL(string: "https://claude.ai/code/abc") }
        manager.handleTogglePopup(frontmostApp: safari, settingsStore: store)
        await manager.togglePopupTask?.value
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.mode, .search)
        controller.hide()

        // 3. Non-browser skips website check even when a disabled website rule exists.
        manager.documentURLProvider = { _ in
            XCTFail("Non-browser must not inspect document URL")
            return URL(string: "https://claude.ai")
        }
        manager.handleTogglePopup(frontmostApp: MockFrontmostApp(bundleID: "com.apple.TextEdit"), settingsStore: store)
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.mode, .search)
    }

    func testExplicitCopyCaptureReachesRealPasteboardEngineDespiteSlowTypes() async {
        let manager = HotkeyManager.shared
        let board = manager.clipboardPasteboard
        let boardName = board.name
        defer { board.releaseGlobally() }

        let rtfdItem = NSPasteboardItem()
        rtfdItem.setData(Data([0x01]), forType: NSPasteboard.PasteboardType("public.rtfd"))
        board.clearContents()
        board.writeObjects([rtfdItem])

        let copyCapture = ExplicitSelectionTrigger.makeCopyCapture(
            allowCopyFallback: true,
            pasteboardAccess: PasteboardAccessPolicy(read: { .allowed }),
            pasteboard: board,
            isTriggerAuthorized: { true },
            copyTriggerOverride: {
                let targetBoard = NSPasteboard(name: boardName)
                targetBoard.clearContents()
                targetBoard.setString("copied despite rtfd", forType: .string)
            }
        )
        manager.retriever = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target(role: "AXGroup", selectedText: nil) },
            detailedCopyCapture: copyCapture
        )

        let response = await manager.collectTriggerResponse(frontmostApp: MockFrontmostApp(bundleID: "com.sublimetext.4"))
        XCTAssertEqual(response.status, .selection)
        XCTAssertEqual(response.context?.text, "copied despite rtfd")
    }
}


@MainActor
private final class MockSelectionMonitor: SelectionMonitoring {
    var onSelection: ((SelectionContext, Bool?) -> Void)?
    var latestSelection: (context: SelectionContext, canPaste: Bool?)?
    var selectionGeneration: UInt64? = 0
    var clearSelectionCalled = false

    init() {}

    func currentSelection(for bundleID: String?) async -> (context: SelectionContext, canPaste: Bool?)? {
        guard let latest = latestSelection,
              let target = bundleID,
              latest.context.sourceApp.bundleIdentifier == target else {
            return nil
        }
        return latest
    }

    func clearSelection() {
        selectionGeneration = (selectionGeneration ?? 0) &+ 1
        clearSelectionCalled = true
        latestSelection = nil
    }

    func start() {}
    func stop() {}
}

private struct ImmediateSearchPasteProbe: PasteAvailabilityProbing {
    func canPaste(in app: NSRunningApplication?, policy: AppPolicyContext) async -> Bool? { true }
}

private struct BoundTestAction: Action {
    let id: String
    var title: String = "Test Bound"
    var icon = ActionIcon.symbol("star")
    var chrome: ActionChrome = ActionChrome()
    let onPerform: @MainActor () -> Void

    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func matchInfo(for context: ActionContext) -> ActionMatchInfo? { nil }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult {
        onPerform()
        return .success
    }
}

/// `NSRunningApplication` can't take an arbitrary bundle ID, so this stand-in subclasses it for hermetic tests.
private final class MockFrontmostApp: NSRunningApplication {
    private let bundleID: String?
    private let pid: pid_t

    init(bundleID: String?, pid: pid_t = 1001) {
        self.bundleID = bundleID
        self.pid = pid
        super.init()
    }

    override var bundleIdentifier: String? { bundleID }
    override var processIdentifier: pid_t { pid }
}
