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
    private var testBoard: NSPasteboard!

    override func setUp() async throws {
        try await super.setUp()
        tempRulesURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rules-\(UUID().uuidString).json")
        await MainActor.run {
            TestIsolation.reset()
            let board = NSPasteboard(
                name: NSPasteboard.Name("OpenClipTests-Hotkey-\(UUID().uuidString)")
            )
            testBoard = board
            HotkeyManager.shared.selectionMonitor = nil
            HotkeyManager.shared.captureSelection = nil
            HotkeyManager.shared.frontmostPIDProvider = { 1001 }
            HotkeyManager.shared.clipboardPasteboard = board
            HotkeyManager.shared.pasteboardAccessProvider = { .allowed }
            HotkeyManager.shared.didLogPasteboardDenied = false
            HotkeyManager.shared.togglePopupTask?.cancel()
            HotkeyManager.shared.resetDocumentURLProviders()
        }
    }

    override func tearDown() async throws {
        HotkeyManager.shared.clipboardPasteboard = .general
        HotkeyManager.shared.frontmostPIDProvider = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        HotkeyManager.shared.captureSelection = nil
        HotkeyManager.shared.pasteboardAccessProvider = { Permissions.current.pasteboard }
        HotkeyManager.shared.didLogPasteboardDenied = false
        HotkeyManager.shared.togglePopupTask?.cancel()
        HotkeyManager.shared.resetDocumentURLProviders()
        testBoard?.releaseGlobally()
        testBoard = nil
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
        manager.captureSelection = { app in
            await MainActor.run { manager.frontmostPIDProvider = { 2002 } }
            return .selected(Selection(text: "stale text", app: TargetApp(app), source: .copy))
        }
        let result = await manager.collectTrigger(frontmostApp: MockFrontmostApp(bundleID: "com.sublimetext.4"))
        XCTAssertNil(result)
    }

    func testStructuredOutcomeExplainsTargetSwitchDuringRetrieval() async {
        let manager = HotkeyManager.shared
        manager.captureSelection = { app in
            await MainActor.run { manager.frontmostPIDProvider = { 2002 } }
            return .selected(Selection(text: "old selection", app: TargetApp(app), source: .copy))
        }
        let response = await manager.collectTriggerResponse(frontmostApp: MockFrontmostApp(bundleID: "com.sublimetext.4"))
        XCTAssertEqual(response.status, .targetChanged)
        XCTAssertNil(response.context)
    }

    func testFieldChangeDuringReadRejectsLateResult() async {
        let manager = HotkeyManager.shared
        let store = MemorySettingsStore()
        store.set(.isAppEnabled, value: true)
        let monitor = MockSelectionMonitor()
        manager.selectionMonitor = monitor
        manager.captureSelection = { app in
            await MainActor.run { monitor.clearSelection() }
            return .selected(Selection(text: "old field", app: TargetApp(app), source: .copy))
        }
        let response = await manager.collectTriggerResponse(
            frontmostApp: MockFrontmostApp(bundleID: "com.sublimetext.4"),
            settingsStore: store
        )
        XCTAssertEqual(response.status, .targetChanged)
        XCTAssertNil(response.context)
    }

    func testHotkeyPullIgnoresGenerationBumpWhenAppearAutomaticallyIsOff() async {
        let manager = HotkeyManager.shared
        let store = MemorySettingsStore()
        store.set(.isAppEnabled, value: false)
        let monitor = MockSelectionMonitor()
        manager.selectionMonitor = monitor
        manager.captureSelection = { app in
            await MainActor.run { monitor.clearSelection() }
            return .selected(Selection(text: "hotkey pull text", app: TargetApp(app), source: .copy))
        }

        let response = await manager.collectTriggerResponse(
            frontmostApp: MockFrontmostApp(bundleID: "com.sublimetext.4"),
            settingsStore: store
        )
        XCTAssertEqual(response.status, .selection)
        XCTAssertEqual(response.context?.text, "hotkey pull text")
    }

    func testClipboardFallbackRetainsReadFailure() async {
        let manager = HotkeyManager.shared
        let board = testBoard!
        board.clearContents()
        board.setString("fallback text", forType: .string)
        manager.captureSelection = { _ in .blocked(.copyBlocked) }
        let response = await manager.collectTriggerResponse(frontmostApp: MockFrontmostApp(bundleID: "com.sublimetext.4"))
        XCTAssertEqual(response.status, .clipboardFallback)
        XCTAssertEqual(response.retrievalStatus, .copyBlocked)
        XCTAssertEqual(response.context?.text, "fallback text")
    }

    func testHotkeyWaitsForPendingEventDeliveryAndReusesIt() async {
        let manager = HotkeyManager.shared
        let app = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        let store = MemorySettingsStore()
        store.set(.isMouseHoldEnabled, value: false)
        store.set(.isAppEnabled, value: true)
        let monitor = MacSelectionMonitor(settingsStore: store)
        monitor.frontmostAppProvider = { app }
        monitor.isExcludedBundle = { _ in false }
        monitor.policyResolver = { _ in .default }

        let (stream, continuation) = AsyncStream<SelectionEvent>.makeStream()
        monitor.eventStreamFactory = { _, _, _, _, _ in stream }
        monitor.start()
        defer { monitor.stop() }

        let probeStarted = expectation(description: "paste probe started")
        let gate = AsyncStream<Void>.makeStream()
        monitor.preparePasteProbe = { _, _ in
            Task { @MainActor in
                probeStarted.fulfill()
                for await _ in gate.stream { break }
                return true
            }
        }
        manager.selectionMonitor = monitor
        manager.captureSelection = { _ in
            XCTFail("Pending drag result must be reused")
            return .empty
        }

        continuation.yield(SelectionEvent(
            outcome: .selected(Selection(text: "drag selection", app: TargetApp(app), source: .accessibility)),
            gesture: .drag,
            anchor: CGPoint(x: 200, y: 150),
            app: TargetApp(app)
        ))
        await fulfillment(of: [probeStarted], timeout: 2.0)

        let triggerTask = Task { @MainActor in
            await manager.collectTriggerResponse(frontmostApp: app)
        }
        gate.continuation.finish()
        let response = await triggerTask.value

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
        monitor.latestSelection = (SelectionContext(text: "cached selection", sourceApp: TargetApp(app)), true)
        manager.selectionMonitor = monitor
        manager.captureSelection = { _ in
            XCTFail("A valid cached selection must not trigger a new read")
            return .empty
        }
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
        manager.captureSelection = { _ in
            XCTFail("A focused palette must not inspect itself or wait for AX")
            return .empty
        }
        let board = testBoard!
        defer { controller.hide() }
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
        let monitor = MockSelectionMonitor()
        manager.selectionMonitor = monitor
        let board = testBoard!
        defer { controller.hide() }
        board.clearContents()
        board.setString("clipboard at invocation", forType: .string)

        manager.handleTogglePopup(frontmostApp: MockFrontmostApp(bundleID: "com.apple.TextEdit"))

        XCTAssertTrue(monitor.cancelPendingCalled)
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
        XCTAssertFalse(HotkeyManager.triggerAllowed(frontmost: nil))
        XCTAssertFalse(HotkeyManager.triggerAllowed(frontmost: MockFrontmostApp(bundleID: nil)))
    }

    func testExcludedAppsNeverTrigger() {
        let excluded = MockFrontmostApp(bundleID: "com.adobe.photoshop")
        XCTAssertFalse(HotkeyManager.triggerAllowed(frontmost: excluded))
    }

    func testAppWithDisabledRuleNeverTriggers() {
        RuleEngine.shared.addOrUpdateRule(UserAppRule(bundleIdentifiers: ["com.test.disabled"], disabled: true), saveURL: tempRulesURL)
        let app = MockFrontmostApp(bundleID: "com.test.disabled")
        XCTAssertFalse(HotkeyManager.triggerAllowed(frontmost: app))
    }

    func testAppWithHotkeyOnlyRuleTriggers() {
        RuleEngine.shared.addOrUpdateRule(UserAppRule(bundleIdentifiers: ["com.test.hotkeyonly"], hotkeyOnly: true), saveURL: tempRulesURL)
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

        store.set(.pauseUntilTimestamp, value: 0.0)
        XCTAssertTrue(HotkeyManager.triggerAllowed(frontmost: app, settingsStore: store))

        store.set(.pauseUntilTimestamp, value: Date().timeIntervalSince1970 + 1800)
        XCTAssertFalse(HotkeyManager.triggerAllowed(frontmost: app, settingsStore: store))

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
        let app = TargetApp(NSRunningApplication.current)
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
        let app = TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit")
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
        let app = TargetApp(bundleID: "com.apple.Safari", name: "Safari")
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
        manager.captureSelection = { _ in .empty }

        let frontmost = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        let trigger = await manager.collectTrigger(frontmostApp: frontmost)
        XCTAssertNotEqual(trigger?.context.text, "safari text")
    }

    func testResolveSynchronousTriggerReusesMonitoredSelection() {
        let manager = HotkeyManager.shared
        let monitor = MockSelectionMonitor()
        let app = TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit")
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

        let pasteboard = testBoard!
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

        let pasteboard = testBoard!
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

        let pasteboard = testBoard!
        pasteboard.clearContents()
        pasteboard.setString("clipboard from Paste app", forType: .string)

        let trigger = manager.resolveSynchronousTrigger(frontmostApp: nil)

        let result = try? XCTUnwrap(trigger)
        XCTAssertEqual(result?.context.text, "clipboard from Paste app")
        XCTAssertEqual(result?.context.isClipboardFallback, true)
        XCTAssertNil(result?.context.sourceApp.bundleID)
    }

    func testResolveSynchronousTriggerFallsBackToEmptyWhenFrontmostAppNilAndClipboardEmpty() {
        let manager = HotkeyManager.shared
        let monitor = MockSelectionMonitor()
        manager.selectionMonitor = monitor

        let pasteboard = testBoard!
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

        let pasteboard = testBoard!
        pasteboard.clearContents()
        pasteboard.setString("should not appear", forType: .string)

        let trigger = manager.resolveSynchronousTrigger(frontmostApp: nil, settingsStore: store)
        XCTAssertNil(trigger)
    }

    func testCollectTriggerRejectsMismatchedRequestedPID() async throws {
        let manager = HotkeyManager.shared
        let monitor = MockSelectionMonitor()
        let app = TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit")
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
        let trigger = await manager.collectTrigger(frontmostApp: frontmost, requestedPID: 99999)
        XCTAssertNil(trigger)
    }

    func testActionHotkeyRegistrationSkipsUnchangedAndReenablesWithoutDuplicateHandlers() {
        let manager = HotkeyManager()
        var enabledNames: [KeyboardShortcuts.Name] = []
        var disabledNames: [KeyboardShortcuts.Name] = []
        var handlerInstalls = 0
        manager.enableActionHotkey = { enabledNames.append($0) }
        manager.disableActionHotkey = { disabledNames.append($0) }
        manager.installActionHotkeyHandler = { _, _ in handlerInstalls += 1 }

        let bindableIDs: Set<String> = ["test.hotkey.a", "test.hotkey.b"]
        manager.registerActionHotkeys([
            BoundTestAction(id: "test.hotkey.a") {},
            BoundTestAction(id: "test.hotkey.b") {}
        ])
        XCTAssertEqual(Set(enabledNames), Set(bindableIDs.map { KeyboardShortcuts.Name.actionHotkey($0) }))
        XCTAssertEqual(manager.enabledHotkeyIDs, bindableIDs)
        XCTAssertEqual(manager.registeredHandlerIDs, bindableIDs)
        XCTAssertEqual(handlerInstalls, 2)
        XCTAssertTrue(disabledNames.isEmpty)

        manager.registerActionHotkeys([
            BoundTestAction(id: "test.hotkey.a") {},
            BoundTestAction(id: "test.hotkey.b") {}
        ])
        XCTAssertEqual(enabledNames.count, 2, "Unchanged bindable IDs must not be re-enabled")
        XCTAssertEqual(handlerInstalls, 2, "Handlers must not be attached twice for the same ID")

        manager.registerActionHotkeys([BoundTestAction(id: "test.hotkey.a") {}])
        XCTAssertEqual(disabledNames, [.actionHotkey("test.hotkey.b")])
        XCTAssertEqual(manager.enabledHotkeyIDs, ["test.hotkey.a"])
        XCTAssertEqual(manager.registeredHandlerIDs, bindableIDs)

        manager.registerActionHotkeys([BoundTestAction(id: "test.hotkey.a") {}])
        XCTAssertEqual(disabledNames.count, 1, "Repeated unchanged emissions must not re-disable")

        manager.registerActionHotkeys([
            BoundTestAction(id: "test.hotkey.a") {},
            BoundTestAction(id: "test.hotkey.b") {}
        ])
        XCTAssertEqual(enabledNames.count, 3)
        XCTAssertEqual(enabledNames.last, .actionHotkey("test.hotkey.b"))
        XCTAssertEqual(handlerInstalls, 2, "Re-enabled action keeps its single existing handler")
        XCTAssertEqual(manager.enabledHotkeyIDs, bindableIDs)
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

        let app = TargetApp(NSRunningApplication.current)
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

        let app = TargetApp(NSRunningApplication.current)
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

        let app = TargetApp(NSRunningApplication.current)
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

        let app = TargetApp(NSRunningApplication.current)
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
            text: "sample text", sourceApp: TargetApp(NSRunningApplication.current)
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
        let sourceApp = TargetApp(app)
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
        let sourceApp = TargetApp(app)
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

        manager.captureSelection = { runningApp in
            .selected(Selection(
                text: "Fresh text",
                bounds: CGRect(x: 10, y: 20, width: 30, height: 40),
                app: TargetApp(runningApp),
                rich: RichText(
                    html: "<p>Fresh text</p>",
                    rtf: Data("{\\rtf1 Fresh text}".utf8),
                    flavors: sampleFlavors
                ),
                source: .copy
            ))
        }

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
            SelectionContext(text: "cached text", sourceApp: TargetApp(safari)),
            true
        )
        manager.selectionMonitor = monitor
        manager.documentURLProvider = { _ in URL(string: "https://claude.ai/chat/1") }
        manager.captureSelection = { _ in
            XCTFail("Disabled website must block action hotkey before retrieval")
            return .empty
        }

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
        manager.captureSelection = { app in
            .selected(Selection(text: "site hotkey text", app: TargetApp(app)))
        }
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
        let board = testBoard!
        defer { controller.hide() }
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
        let board = testBoard!
        defer { controller.hide() }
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

    func testExplicitCopyCaptureProceedsDespiteSlowTypesOnClipboard() async {
        let manager = HotkeyManager.shared
        let board = manager.clipboardPasteboard
        defer { board.releaseGlobally() }

        let rtfdItem = NSPasteboardItem()
        rtfdItem.setData(Data([0x01]), forType: NSPasteboard.PasteboardType("public.rtfd"))
        board.clearContents()
        board.writeObjects([rtfdItem])

        var capturedApp: NSRunningApplication?
        manager.captureSelection = { app in
            capturedApp = app
            return .selected(Selection(text: "copied despite rtfd", app: TargetApp(app), source: .copy))
        }

        let response = await manager.collectTriggerResponse(frontmostApp: MockFrontmostApp(bundleID: "com.sublimetext.4"))
        XCTAssertEqual(capturedApp?.bundleIdentifier, "com.sublimetext.4")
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
    var cancelPendingCalled = false

    init() {}

    func currentSelection(for bundleID: String?) async -> (context: SelectionContext, canPaste: Bool?)? {
        guard let latest = latestSelection,
              let target = bundleID,
              latest.context.sourceApp.bundleID == target else {
            return nil
        }
        return latest
    }

    func clearSelection() {
        selectionGeneration = (selectionGeneration ?? 0) &+ 1
        clearSelectionCalled = true
        latestSelection = nil
    }

    func cancelPendingSelection() {
        cancelPendingCalled = true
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
