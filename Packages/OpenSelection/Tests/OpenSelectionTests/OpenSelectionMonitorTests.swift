// OpenSelectionMonitorTests.swift
// OpenSelectionTests
import XCTest
import AppKit
@testable import OpenSelection

@MainActor
final class OpenSelectionMonitorTests: XCTestCase {

    private final class ResultBox: @unchecked Sendable {
        var result: SelectionResult?
    }

    nonisolated private static func textTarget(
        role: String = "AXTextField",
        selectedText: String = "sample selection",
        bounds: CGRect? = nil
    ) -> AXElementInspector.Target {
        AXElementInspector.Target(
            focusedApp: nil,
            focusedElement: nil,
            role: role,
            subRole: nil,
            parentRoles: [],
            containedInRoles: [],
            webArea: nil,
            selectedText: selectedText,
            selectedTextMarkerRange: nil,
            value: nil,
            selectedTextRange: nil,
            bounds: bounds
        )
    }

    func testCommandATriggersSelectionRetrieval() {
        XCTAssertTrue(OpenSelectionMonitor.isSelectionTrigger(keyCode: 0x00, flags: [.command]))
        XCTAssertFalse(OpenSelectionMonitor.isSelectionTrigger(keyCode: 0x08, flags: [.command]))
        XCTAssertFalse(OpenSelectionMonitor.isSelectionTrigger(keyCode: 0x00, flags: []))
    }

    func testWindowMoveResizeOrCloseNeverRetrievesAnOldSelection() async {
        let frame = CGRect(x: 100, y: 100, width: 500, height: 400)
        let changedFrames: [CGRect?] = [frame.offsetBy(dx: 80, dy: 30),
                                       CGRect(x: 100, y: 100, width: 600, height: 400), nil]
        for changedFrame in changedFrames {
            let monitor = OpenSelectionMonitor()
            monitor.isSystemChrome = { _ in false }
            monitor.windowAtPoint = { _ in SelectionGestureWindow(id: 123, frame: frame) }
            monitor.windowFrame = { _ in changedFrame }
            monitor.coordinator = SelectionRetrievalCoordinator(inspect: {
                XCTFail("Window gestures must be rejected before retrieval")
                return Self.textTarget(selectedText: "old selection")
            }, copyCapture: { _ in
                XCTFail("Window gestures must never attempt Copy")
                return nil
            })
            monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
            monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 150), clickCount: 1)
            await monitor.debounceTask?.value
            XCTAssertNil(monitor.debounceTask)
        }
    }

    func testTextDragInStationaryWindowStillDelivers() async {
        let monitor = OpenSelectionMonitor()
        let frame = CGRect(x: 100, y: 100, width: 500, height: 400)
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.windowAtPoint = { _ in SelectionGestureWindow(id: 123, frame: frame) }
        monitor.windowFrame = { _ in frame }
        monitor.currentCursorProvider = { .unknown }
        monitor.coordinator = SelectionRetrievalCoordinator(inspect: { Self.textTarget() })
        let box = ResultBox()
        monitor.onSelection = { box.result = $0 }
        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 150), clickCount: 1)
        await monitor.debounceTask?.value
        XCTAssertEqual(box.result?.text, "sample selection")
    }

    func testNewPressIncludingChromeCancelsPendingRetrieval() {
        for chrome in [false, true] {
            let monitor = OpenSelectionMonitor()
            monitor.isSystemChrome = { _ in chrome }
            let read = Task<Void, Never> { }
            monitor.debounceTask = read
            monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
            XCTAssertTrue(read.isCancelled)
            XCTAssertNil(monitor.debounceTask)
        }
    }

    func testApplicationActivationCancelsPendingRetrieval() {
        let monitor = OpenSelectionMonitor()
        let read = Task<Void, Never> { }
        monitor.debounceTask = read
        monitor.cancelPendingSelection()
        XCTAssertTrue(read.isCancelled)
        XCTAssertNil(monitor.debounceTask)
    }

    func testCommandLTriggersSelectionRetrieval() {
        XCTAssertTrue(OpenSelectionMonitor.isSelectionTrigger(keyCode: 0x25, flags: [.command]))
        XCTAssertTrue(OpenSelectionMonitor.isSelectAllKey(keyCode: 0x25, flags: [.command]))
        XCTAssertFalse(OpenSelectionMonitor.isSelectionTrigger(keyCode: 0x25, flags: []))
        XCTAssertFalse(OpenSelectionMonitor.isSelectionTrigger(keyCode: 0x25, flags: [.command, .shift]))
    }

    func testShiftArrowAndJumpKeysTriggerSelectionRetrieval() {
        // Arrow keys
        for keyCode: UInt16 in [0x7B, 0x7C, 0x7D, 0x7E] {
            XCTAssertTrue(OpenSelectionMonitor.isSelectionTrigger(keyCode: keyCode, flags: [.shift]))
            XCTAssertTrue(OpenSelectionMonitor.isSelectionTrigger(keyCode: keyCode, flags: [.shift, .command]))
            XCTAssertTrue(OpenSelectionMonitor.isSelectionTrigger(keyCode: keyCode, flags: [.shift, .option]))
            XCTAssertFalse(OpenSelectionMonitor.isSelectionTrigger(keyCode: keyCode, flags: [.shift, .control]))
        }
        // Home / End / PageUp / PageDown
        for keyCode: UInt16 in [0x73, 0x77, 0x74, 0x79] {
            XCTAssertTrue(OpenSelectionMonitor.isSelectionTrigger(keyCode: keyCode, flags: [.shift, .function]))
            XCTAssertFalse(OpenSelectionMonitor.isSelectionTrigger(keyCode: keyCode, flags: [.function]))
        }
    }

    func testSelectionClearingKeyClassification() {
        // Navigation keys without Shift clear selection
        XCTAssertTrue(OpenSelectionMonitor.isSelectionClearingKey(keyCode: 0x7B, flags: []))
        // Editing keys clear selection
        XCTAssertTrue(OpenSelectionMonitor.isSelectionClearingKey(keyCode: 0x35, flags: [])) // Escape
        XCTAssertTrue(OpenSelectionMonitor.isSelectionClearingKey(keyCode: 0x33, flags: [])) // Delete
        // Command combinations (shortcuts) do NOT clear selection
        XCTAssertFalse(OpenSelectionMonitor.isSelectionClearingKey(keyCode: 0x08, flags: [.command])) // ⌘C
    }

    func testHoldStationaryRequiresButtonPressedAndWithinDriftLimit() {
        let down = CGPoint(x: 100, y: 100)
        // Button not pressed
        XCTAssertFalse(OpenSelectionMonitor.holdStationary(downPoint: down, pointer: down, buttonPressed: false))
        // Button pressed, exactly at down point
        XCTAssertTrue(OpenSelectionMonitor.holdStationary(downPoint: down, pointer: down, buttonPressed: true))
        // Button pressed, 1 pt drift (1^2 + 1^2 = 2 <= 4)
        XCTAssertTrue(OpenSelectionMonitor.holdStationary(downPoint: down, pointer: CGPoint(x: 101, y: 101), buttonPressed: true))
        // Button pressed, 3 pt drift (3^2 = 9 > 4)
        XCTAssertFalse(OpenSelectionMonitor.holdStationary(downPoint: down, pointer: CGPoint(x: 103, y: 100), buttonPressed: true))
    }

    func testKeyboardAnchorCalculation() {
        let mouse = CGPoint(x: 500, y: 300)
        // Select-all always anchors at mouse position
        let selectAllAnchor = OpenSelectionMonitor.keyboardAnchor(
            bounds: CGRect(x: 10, y: 10, width: 1000, height: 1000),
            isSelectAll: true,
            mouseLocation: mouse
        )
        XCTAssertEqual(selectAllAnchor, mouse)

        // Missing bounds falls back to mouse position
        let missingBoundsAnchor = OpenSelectionMonitor.keyboardAnchor(
            bounds: nil,
            isSelectAll: false,
            mouseLocation: mouse
        )
        XCTAssertEqual(missingBoundsAnchor, mouse)
    }

    func testMouseDragOver5ptThresholdTriggersSelection() async {
        let monitor = OpenSelectionMonitor(excludedBundleIDs: [])
        let dummyApp = NSRunningApplication.current
        monitor.frontmostAppProvider = { dummyApp }

        let box = ResultBox()
        monitor.onSelection = { result in
            box.result = result
        }

        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(selectedText: "dragged text", bounds: CGRect(x: 100, y: 100, width: 200, height: 20)) }
        )
        monitor.coordinator = coordinator

        // Mouse down at (100, 100)
        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        // Mouse up at (108, 100) -> distance dx = 8 pt (> 5 pt threshold)
        monitor.handleMouseUp(app: dummyApp, cursor: CGPoint(x: 108, y: 100), clickCount: 1)

        if let debounce = monitor.debounceTask {
            _ = await debounce.value
        }

        XCTAssertNotNil(box.result)
        XCTAssertEqual(box.result?.text, "dragged text")
    }

    func testMouseDragUnder5ptThresholdDoesNotTriggerSelection() async {
        let monitor = OpenSelectionMonitor(excludedBundleIDs: [])
        let dummyApp = NSRunningApplication.current
        monitor.frontmostAppProvider = { dummyApp }

        let box = ResultBox()
        monitor.onSelection = { result in
            box.result = result
        }

        // Mouse down at (100, 100)
        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        // Mouse up at (102, 102) -> distance squared = 4 + 4 = 8 <= 25 (under 5 pt threshold)
        monitor.handleMouseUp(app: dummyApp, cursor: CGPoint(x: 102, y: 102), clickCount: 1)

        if let debounce = monitor.debounceTask {
            _ = await debounce.value
        }

        XCTAssertNil(box.result, "Sub-5pt drag without multi-click must not trigger selection")
    }

    func testMultiClickTriggersSelectionEvenWithZeroDragDistance() async {
        let monitor = OpenSelectionMonitor(excludedBundleIDs: [])
        let dummyApp = NSRunningApplication.current
        monitor.frontmostAppProvider = { dummyApp }

        let box = ResultBox()
        monitor.onSelection = { result in
            box.result = result
        }

        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(selectedText: "word clicked") }
        )
        monitor.coordinator = coordinator

        // Double-click at the exact same location
        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: dummyApp, cursor: CGPoint(x: 100, y: 100), clickCount: 2)

        if let debounce = monitor.debounceTask {
            _ = await debounce.value
        }

        XCTAssertNotNil(box.result)
        XCTAssertEqual(box.result?.text, "word clicked")
    }

    /// Regression: a drag that starts in a window and overshoots onto the menu bar or Dock — the
    /// normal way of selecting text against a screen edge — was discarded because the *release*
    /// point tested as chrome. Only the press decides whether the interaction is chrome.
    func testDragEndingOverSystemChromeStillSelects() async {
        let monitor = OpenSelectionMonitor(excludedBundleIDs: [])
        let dummyApp = NSRunningApplication.current
        monitor.frontmostAppProvider = { dummyApp }
        monitor.isSystemChrome = { $0.x > 150 }   // only the release point classifies as chrome

        let box = ResultBox()
        monitor.onSelection = { box.result = $0 }
        monitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(selectedText: "edge selection") }
        )

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: dummyApp, cursor: CGPoint(x: 200, y: 100), clickCount: 1)

        if let debounce = monitor.debounceTask { _ = await debounce.value }
        XCTAssertEqual(box.result?.text, "edge selection")
    }

    /// An interaction that begins on the menu bar or Dock is not a selection and must not trigger,
    /// including a multi-click that would otherwise pass the click-count shortcut.
    func testPressOnSystemChromeIsIgnored() async {
        let monitor = OpenSelectionMonitor(excludedBundleIDs: [])
        let dummyApp = NSRunningApplication.current
        monitor.isSystemChrome = { _ in true }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: dummyApp, cursor: CGPoint(x: 100, y: 100), clickCount: 2)

        XCTAssertNil(monitor.debounceTask)
    }

    func testAppExclusionFiltersOutExcludedBundleID() async {
        guard let bundleID = NSRunningApplication.current.bundleIdentifier else { return }
        let monitor = OpenSelectionMonitor(excludedBundleIDs: [bundleID])
        let dummyApp = NSRunningApplication.current
        monitor.frontmostAppProvider = { dummyApp }

        let box = ResultBox()
        monitor.onSelection = { result in
            box.result = result
        }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: dummyApp, cursor: CGPoint(x: 110, y: 100), clickCount: 1)

        if let debounce = monitor.debounceTask {
            _ = await debounce.value
        }

        XCTAssertNil(box.result, "Excluded bundle ID should be ignored")
    }

    func testAsyncStreamYieldsSelections() async {
        let monitor = OpenSelectionMonitor(excludedBundleIDs: [])
        let dummyApp = NSRunningApplication.current
        monitor.frontmostAppProvider = { dummyApp }

        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(selectedText: "streamed text") }
        )
        monitor.coordinator = coordinator

        let streamTask = Task<SelectionResult?, Never> {
            for await item in monitor.selections {
                return item
            }
            return nil
        }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: dummyApp, cursor: CGPoint(x: 120, y: 100), clickCount: 1)

        if let debounce = monitor.debounceTask {
            _ = await debounce.value
        }

        let result = await streamTask.value
        XCTAssertEqual(result?.text, "streamed text")
    }

    func testCustomSelectionTriggerYieldsResult() async {
        final class MockTrigger: SelectionTrigger {
            var handler: (@MainActor (SelectionTriggerSignal) -> Void)?
            func start(onTrigger: @escaping @MainActor (SelectionTriggerSignal) -> Void) {
                self.handler = onTrigger
            }
            func stop() {
                self.handler = nil
            }
        }

        let trigger = MockTrigger()
        let monitor = OpenSelectionMonitor(excludedBundleIDs: [])
        monitor.addTrigger(trigger)
        let dummyApp = NSRunningApplication.current
        monitor.frontmostAppProvider = { dummyApp }

        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(selectedText: "triggered text") }
        )
        monitor.coordinator = coordinator

        final class Box: @unchecked Sendable {
            var result: SelectionResult?
        }
        let box = Box()
        monitor.onSelection = { box.result = $0 }

        monitor.start()
        trigger.handler?(SelectionTriggerSignal(app: dummyApp))

        if let debounce = monitor.debounceTask {
            _ = await debounce.value
        }

        XCTAssertEqual(box.result?.text, "triggered text")
        monitor.stop()
    }

    /// Regression: the chrome gate must treat the reserved strips as chrome only where the chrome
    /// actually is. `visibleFrame` reserves the Dock's strip along the docked edge, but a window can
    /// extend into that strip — so a boolean "is the Dock on screen" check discarded valid selections
    /// anywhere along it (e.g. a chat box at the bottom of the screen with the Dock on the left).
    func testSystemChromeGateOnlyTreatsStripsAsChromeUnderTheChrome() {
        // Dock strip reserved along the bottom edge; menu-bar strip along the top.
        let visibleFrame = CGRect(x: 0, y: 70, width: 1440, height: 830)
        let dockOnLeftEdge = [CGRect(x: 0, y: 0, width: 70, height: 900)]

        // A press in the bottom strip where a window extends over it — the Dock is on the left, so
        // this is not chrome and the selection must survive.
        XCTAssertFalse(OpenSelectionMonitor.isSystemChrome(
            CGPoint(x: 400, y: 5), visibleFrame: visibleFrame,
            menuBarVisible: true, dockFrames: dockOnLeftEdge))

        // The same press with the Dock actually docked along that bottom edge: now it is chrome.
        XCTAssertTrue(OpenSelectionMonitor.isSystemChrome(
            CGPoint(x: 400, y: 5), visibleFrame: visibleFrame,
            menuBarVisible: true, dockFrames: [CGRect(x: 0, y: 0, width: 1440, height: 70)]))

        // Menu bar hidden (auto-hide / full-screen window): the top strip is not chrome either.
        XCTAssertFalse(OpenSelectionMonitor.isSystemChrome(
            CGPoint(x: 400, y: 1085), visibleFrame: visibleFrame,
            menuBarVisible: false, dockFrames: dockOnLeftEdge))
    }

    func testResolvePolicyNilSuppressesBeforeProbes() {
        var cursorReads = 0
        var chromeChecks = 0
        let monitor = OpenSelectionMonitor(
            hooks: SelectionMonitorHooks(
                resolvePolicy: { _ in nil }
            )
        )
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in chromeChecks += 1; return false }
        monitor.currentCursorProvider = { cursorReads += 1; return .beam }
        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)

        XCTAssertEqual(chromeChecks, 0)
        XCTAssertEqual(cursorReads, 0)
        XCTAssertNil(monitor.debounceTask)
    }

    func testIgnoredWindowFramesSkipChromeProbeAndEmitSelectionEvent() async {
        var chromeProbeCalls = 0
        var capturedEvent: SelectionEvent?
        let monitor = OpenSelectionMonitor(
            hooks: SelectionMonitorHooks(
                ignoredWindowFrames: { [CGRect(x: 0, y: 0, width: 300, height: 300)] },
                isWindowChrome: { _, _ in
                    chromeProbeCalls += 1
                    return true
                }
            )
        )
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.currentCursorProvider = { .beam }
        monitor.coordinator = SelectionRetrievalCoordinator(inspect: {
            Self.textTarget(selectedText: "event payload", bounds: CGRect(x: 10, y: 10, width: 80, height: 20))
        }, copyCapture: { _ in nil })
        monitor.onEvent = { event in
            capturedEvent = event
            return true
        }

        let down = CGPoint(x: 100, y: 100)
        let up = CGPoint(x: 200, y: 120)
        monitor.handleMouseDown(at: down)
        monitor.handleMouseUp(app: .current, cursor: up, clickCount: 1)
        await monitor.debounceTask?.value

        XCTAssertEqual(chromeProbeCalls, 0)
        XCTAssertEqual(capturedEvent?.response.result?.text, "event payload")
        XCTAssertEqual(capturedEvent?.gesture, .drag(from: down, to: up))
        XCTAssertEqual(capturedEvent?.anchor, up)
        XCTAssertEqual(capturedEvent?.mouseDownPoint, down)
    }

    func testHoldToTriggerRespectsStationarityAndEmitsHoldEvent() async {
        var capturedEvent: SelectionEvent?
        let monitor = OpenSelectionMonitor(
            hooks: SelectionMonitorHooks(
                holdDuration: { 0.02 }
            )
        )
        monitor.holdStationaryConfirmDelayNanoseconds = 5_000_000
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.primaryButtonPressed = { true }
        monitor.currentMouseLocation = { CGPoint(x: 150, y: 150) }
        monitor.currentCursorProvider = { .beam }
        monitor.coordinator = SelectionRetrievalCoordinator(inspect: {
            Self.textTarget(selectedText: "held selection")
        }, copyCapture: { _ in nil })
        monitor.onEvent = { event in
            capturedEvent = event
            return true
        }

        monitor.handleMouseDown(at: CGPoint(x: 150, y: 150))
        await monitor.mouseHoldTask?.value

        XCTAssertEqual(capturedEvent?.gesture, .mouseHold(at: CGPoint(x: 150, y: 150)))
        XCTAssertEqual(capturedEvent?.response.result?.text, "held selection")
        XCTAssertTrue(monitor.triggeredByHold)
    }

    func testOverlayPresentDisablesCopyFallbackWhileAllowingAXRead() async {
        let tracker = CopyCallTracker()
        let monitor = OpenSelectionMonitor(
            hooks: SelectionMonitorHooks(
                isOverlayPresent: { _ in true }
            )
        )
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.currentCursorProvider = { .beam }
        monitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(role: "AXGroup", selectedText: "") },
            copyCapture: { _ in
                await tracker.record()
                return SelectionResult(text: "should not copy", strategy: .keyboardCopy)
            }
        )
        let box = ResultBox()
        monitor.onSelection = { box.result = $0 }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        let copyCalls = await tracker.calls
        XCTAssertEqual(copyCalls, 0)
        XCTAssertNil(box.result)
    }

    private actor CopyCallTracker {
        var calls = 0
        func record() { calls += 1 }
    }
}
