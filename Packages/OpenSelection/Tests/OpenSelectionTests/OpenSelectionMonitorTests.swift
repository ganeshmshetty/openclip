// OpenSelectionMonitorTests.swift
// OpenSelectionTests
import AppKit
import OpenSelectionCore
import OpenSelectionDiagnostics
import XCTest
@testable import OpenSelection

@MainActor
final class OpenSelectionMonitorTests: XCTestCase {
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

    private func makeMonitor(
        excludedBundleIDs: Set<String> = [],
        gestures: Set<GestureOption> = [.drag, .multiClick, .keyboard],
        ignoreOwnProcess: Bool = true,
        ignoredWindowFrames: @escaping @MainActor () -> [CGRect] = { [] },
        shouldMonitor: @escaping @MainActor () -> Bool = { true },
        shouldCapture: @escaping @MainActor (TargetApp) -> Bool = { _ in true },
        rule: (@MainActor (NSRunningApplication, TargetApp) async -> AppRule?)? = nil
    ) -> OpenSelectionMonitor {
        let config = InternalConfiguration(excludedBundleIDs: excludedBundleIDs)
        return OpenSelectionMonitor(
            configuration: config,
            rules: .none,
            gestures: gestures,
            ignoreOwnProcess: ignoreOwnProcess,
            ignoredWindowFrames: ignoredWindowFrames,
            shouldMonitor: shouldMonitor,
            shouldCapture: shouldCapture,
            rule: rule
        )
    }

    func testCommandATriggersSelectionRetrieval() {
        XCTAssertTrue(OpenSelectionMonitor.isSelectionTrigger(keyCode: 0x00, flags: [.command]))
        XCTAssertFalse(OpenSelectionMonitor.isSelectionTrigger(keyCode: 0x08, flags: [.command]))
        XCTAssertFalse(OpenSelectionMonitor.isSelectionTrigger(keyCode: 0x00, flags: []))
    }

    func testWindowMoveResizeOrCloseNeverRetrievesAnOldSelection() async {
        let frame = CGRect(x: 100, y: 100, width: 500, height: 400)
        let changedFrames: [CGRect?] = [
            frame.offsetBy(dx: 80, dy: 30),
            CGRect(x: 100, y: 100, width: 600, height: 400),
            nil
        ]
        for changedFrame in changedFrames {
            let monitor = makeMonitor()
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
        let monitor = makeMonitor()
        let frame = CGRect(x: 100, y: 100, width: 500, height: 400)
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.windowAtPoint = { _ in SelectionGestureWindow(id: 123, frame: frame) }
        monitor.windowFrame = { _ in frame }
        monitor.currentCursorProvider = { .unknown }
        monitor.coordinator = SelectionRetrievalCoordinator(inspect: { Self.textTarget() })
        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }
        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 150), clickCount: 1)
        await monitor.debounceTask?.value
        if case .selected(let sel) = received?.outcome {
            XCTAssertEqual(sel.text, "sample selection")
        } else {
            XCTFail("Expected selected outcome, got \(String(describing: received?.outcome))")
        }
    }

    func testNewPressIncludingChromeCancelsPendingRetrieval() {
        for chrome in [false, true] {
            let monitor = makeMonitor()
            monitor.isSystemChrome = { _ in chrome }
            let read = Task<Void, Never> { }
            monitor.debounceTask = read
            monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
            XCTAssertTrue(read.isCancelled)
            XCTAssertNil(monitor.debounceTask)
        }
    }

    func testApplicationActivationCancelsPendingRetrieval() {
        let monitor = makeMonitor()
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
        for keyCode: UInt16 in [0x7B, 0x7C, 0x7D, 0x7E] {
            XCTAssertTrue(OpenSelectionMonitor.isSelectionTrigger(keyCode: keyCode, flags: [.shift]))
            XCTAssertTrue(OpenSelectionMonitor.isSelectionTrigger(keyCode: keyCode, flags: [.shift, .command]))
            XCTAssertTrue(OpenSelectionMonitor.isSelectionTrigger(keyCode: keyCode, flags: [.shift, .option]))
            XCTAssertFalse(OpenSelectionMonitor.isSelectionTrigger(keyCode: keyCode, flags: [.shift, .control]))
        }
        for keyCode: UInt16 in [0x73, 0x77, 0x74, 0x79] {
            XCTAssertTrue(OpenSelectionMonitor.isSelectionTrigger(keyCode: keyCode, flags: [.shift, .function]))
            XCTAssertFalse(OpenSelectionMonitor.isSelectionTrigger(keyCode: keyCode, flags: [.function]))
        }
    }

    func testSelectionClearingKeyClassification() {
        XCTAssertTrue(OpenSelectionMonitor.isSelectionClearingKey(keyCode: 0x7B, flags: []))
        XCTAssertTrue(OpenSelectionMonitor.isSelectionClearingKey(keyCode: 0x35, flags: []))
        XCTAssertTrue(OpenSelectionMonitor.isSelectionClearingKey(keyCode: 0x33, flags: []))
        XCTAssertFalse(OpenSelectionMonitor.isSelectionClearingKey(keyCode: 0x08, flags: [.command]))
    }

    func testHoldStationaryRequiresButtonPressedAndWithinDriftLimit() {
        let down = CGPoint(x: 100, y: 100)
        XCTAssertFalse(OpenSelectionMonitor.holdStationary(downPoint: down, pointer: down, buttonPressed: false))
        XCTAssertTrue(OpenSelectionMonitor.holdStationary(downPoint: down, pointer: down, buttonPressed: true))
        XCTAssertTrue(OpenSelectionMonitor.holdStationary(downPoint: down, pointer: CGPoint(x: 101, y: 101), buttonPressed: true))
        XCTAssertFalse(OpenSelectionMonitor.holdStationary(downPoint: down, pointer: CGPoint(x: 103, y: 100), buttonPressed: true))
    }

    func testKeyboardAnchorCalculation() {
        let mouse = CGPoint(x: 500, y: 300)
        let selectAllAnchor = OpenSelectionMonitor.keyboardAnchor(
            bounds: CGRect(x: 10, y: 10, width: 1000, height: 1000),
            isSelectAll: true,
            mouseLocation: mouse
        )
        XCTAssertEqual(selectAllAnchor, mouse)

        let missingBoundsAnchor = OpenSelectionMonitor.keyboardAnchor(
            bounds: nil,
            isSelectAll: false,
            mouseLocation: mouse
        )
        XCTAssertEqual(missingBoundsAnchor, mouse)
    }

    func testMouseDragOverThresholdTriggersSelection() async {
        let monitor = makeMonitor()
        let dummyApp = NSRunningApplication.current
        monitor.frontmostAppProvider = { dummyApp }
        monitor.isSystemChrome = { _ in false }

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }
        monitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(selectedText: "dragged text", bounds: CGRect(x: 100, y: 100, width: 200, height: 20)) }
        )

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: dummyApp, cursor: CGPoint(x: 108, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        if case .selected(let sel) = received?.outcome {
            XCTAssertEqual(sel.text, "dragged text")
            XCTAssertEqual(received?.gesture, .drag)
        } else {
            XCTFail("Expected selected outcome")
        }
    }

    func testMouseDragUnderThresholdDoesNotTriggerSelection() async {
        let monitor = makeMonitor()
        let dummyApp = NSRunningApplication.current
        monitor.frontmostAppProvider = { dummyApp }
        monitor.isSystemChrome = { _ in false }

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: dummyApp, cursor: CGPoint(x: 102, y: 102), clickCount: 1)
        await monitor.debounceTask?.value

        XCTAssertNil(received, "Sub-threshold drag without multi-click must not trigger selection")
    }

    func testMultiClickTriggersSelectionEvenWithZeroDragDistance() async {
        let monitor = makeMonitor()
        let dummyApp = NSRunningApplication.current
        monitor.frontmostAppProvider = { dummyApp }
        monitor.isSystemChrome = { _ in false }

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }
        monitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(selectedText: "word clicked") }
        )

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: dummyApp, cursor: CGPoint(x: 100, y: 100), clickCount: 2)
        await monitor.debounceTask?.value

        if case .selected(let sel) = received?.outcome {
            XCTAssertEqual(sel.text, "word clicked")
            XCTAssertEqual(received?.gesture, .multiClick(count: 2))
        } else {
            XCTFail("Expected selected outcome")
        }
    }

    func testDragEndingOverSystemChromeStillSelects() async {
        let monitor = makeMonitor()
        let dummyApp = NSRunningApplication.current
        monitor.frontmostAppProvider = { dummyApp }
        monitor.isSystemChrome = { $0.x > 150 }

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }
        monitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(selectedText: "edge selection") }
        )

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: dummyApp, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        if case .selected(let sel) = received?.outcome {
            XCTAssertEqual(sel.text, "edge selection")
        } else {
            XCTFail("Expected selected outcome")
        }
    }

    func testPressOnSystemChromeIsIgnored() async {
        let monitor = makeMonitor()
        let dummyApp = NSRunningApplication.current
        monitor.isSystemChrome = { _ in true }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: dummyApp, cursor: CGPoint(x: 100, y: 100), clickCount: 2)

        XCTAssertNil(monitor.debounceTask)
    }

    func testAppExclusionFiltersOutExcludedBundleID() async {
        guard let bundleID = NSRunningApplication.current.bundleIdentifier else { return }
        let monitor = makeMonitor(excludedBundleIDs: [bundleID])
        let dummyApp = NSRunningApplication.current
        monitor.frontmostAppProvider = { dummyApp }
        monitor.isSystemChrome = { _ in false }

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: dummyApp, cursor: CGPoint(x: 110, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        XCTAssertNil(received, "Excluded bundle ID should be ignored")
    }

    func testSystemChromeGateOnlyTreatsStripsAsChromeUnderTheChrome() {
        let visibleFrame = CGRect(x: 0, y: 70, width: 1440, height: 830)
        let dockOnLeftEdge = [CGRect(x: 0, y: 0, width: 70, height: 900)]

        XCTAssertFalse(OpenSelectionMonitor.isSystemChrome(
            CGPoint(x: 400, y: 5), visibleFrame: visibleFrame,
            menuBarVisible: true, dockFrames: dockOnLeftEdge))

        XCTAssertTrue(OpenSelectionMonitor.isSystemChrome(
            CGPoint(x: 400, y: 5), visibleFrame: visibleFrame,
            menuBarVisible: true, dockFrames: [CGRect(x: 0, y: 0, width: 1440, height: 70)]))

        XCTAssertFalse(OpenSelectionMonitor.isSystemChrome(
            CGPoint(x: 400, y: 1085), visibleFrame: visibleFrame,
            menuBarVisible: false, dockFrames: dockOnLeftEdge))
    }

    func testShouldCaptureFalseSuppressesBeforeProbes() {
        var cursorReads = 0
        var chromeChecks = 0
        let monitor = makeMonitor(shouldCapture: { _ in false })
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in chromeChecks += 1; return false }
        monitor.currentCursorProvider = { cursorReads += 1; return .beam }
        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)

        XCTAssertEqual(chromeChecks, 0)
        XCTAssertEqual(cursorReads, 0)
        XCTAssertNil(monitor.debounceTask)
    }

    func testIgnoreOwnProcessFiltersWindowAtPointAndOwnProcessFrames() async {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let monitorByWindowPID = makeMonitor(ignoreOwnProcess: true)
        monitorByWindowPID.frontmostAppProvider = { .current }
        monitorByWindowPID.isSystemChrome = { _ in false }
        monitorByWindowPID.windowAtPoint = { _ in
            SelectionGestureWindow(id: 99, frame: CGRect(x: 0, y: 0, width: 400, height: 400), pid: ownPID)
        }
        monitorByWindowPID.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitorByWindowPID.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        XCTAssertNil(monitorByWindowPID.debounceTask)

        let monitorByOwnFrame = makeMonitor(ignoreOwnProcess: true)
        monitorByOwnFrame.frontmostAppProvider = { .current }
        monitorByOwnFrame.isSystemChrome = { _ in false }
        monitorByOwnFrame.ownProcessWindowFrames = { [CGRect(x: 50, y: 50, width: 200, height: 200)] }
        monitorByOwnFrame.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitorByOwnFrame.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        XCTAssertNil(monitorByOwnFrame.debounceTask)

        let monitorDisabled = makeMonitor(ignoreOwnProcess: false)
        monitorDisabled.frontmostAppProvider = { .current }
        monitorDisabled.isSystemChrome = { _ in false }
        monitorDisabled.ownProcessWindowFrames = { [CGRect(x: 50, y: 50, width: 200, height: 200)] }
        monitorDisabled.coordinator = SelectionRetrievalCoordinator(inspect: {
            Self.textTarget(selectedText: "own window text")
        })
        var received: SelectionEvent?
        monitorDisabled.onEvent = { received = $0 }
        monitorDisabled.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitorDisabled.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitorDisabled.debounceTask?.value
        if case .selected(let sel) = received?.outcome {
            XCTAssertEqual(sel.text, "own window text")
        } else {
            XCTFail("Expected selected outcome when ignoreOwnProcess is false")
        }
    }

    func testKeyboardTriggerEmitsGestureKeyboardWithoutPayload() async {
        let monitor = makeMonitor(gestures: [.keyboard])
        monitor.keyboardDebounceNanoseconds = 1_000_000
        monitor.frontmostAppProvider = { .current }
        monitor.coordinator = SelectionRetrievalCoordinator(inspect: {
            Self.textTarget(selectedText: "keyboard selected")
        })
        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }

        monitor.handleKeyDown(keyCode: 0x00, flags: [.command])
        await monitor.debounceTask?.value

        XCTAssertEqual(received?.gesture, .keyboard)
        if case .selected(let sel) = received?.outcome {
            XCTAssertEqual(sel.text, "keyboard selected")
        } else {
            XCTFail("Expected selected outcome for keyboard gesture")
        }
    }

    func testIgnoredWindowFramesSkipChromeProbeAndEmitSelectionEvent() async {
        var chromeProbeCalls = 0
        var capturedEvent: SelectionEvent?
        let monitor = makeMonitor(
            ignoredWindowFrames: { [CGRect(x: 0, y: 0, width: 300, height: 300)] }
        )
        monitor.isWindowChrome = { _, _ in
            chromeProbeCalls += 1
            return true
        }
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.currentCursorProvider = { .beam }
        monitor.coordinator = SelectionRetrievalCoordinator(inspect: {
            Self.textTarget(selectedText: "event payload", bounds: CGRect(x: 10, y: 10, width: 80, height: 20))
        }, copyCapture: { _ in nil })
        monitor.onEvent = { event in
            capturedEvent = event
        }

        let down = CGPoint(x: 100, y: 100)
        let up = CGPoint(x: 200, y: 120)
        monitor.handleMouseDown(at: down)
        monitor.handleMouseUp(app: .current, cursor: up, clickCount: 1)
        await monitor.debounceTask?.value

        XCTAssertEqual(chromeProbeCalls, 0)
        if case .selected(let sel) = capturedEvent?.outcome {
            XCTAssertEqual(sel.text, "event payload")
        } else {
            XCTFail("Expected selected outcome")
        }
        XCTAssertEqual(capturedEvent?.gesture, .drag)
        XCTAssertEqual(capturedEvent?.anchor, up)
        XCTAssertEqual(capturedEvent?.origin, down)
    }

    func testHoldToTriggerRespectsStationarityAndEmitsHoldEvent() async {
        var capturedEvent: SelectionEvent?
        let monitor = makeMonitor(gestures: [.hold(duration: 0.02)])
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
        }

        monitor.handleMouseDown(at: CGPoint(x: 150, y: 150))
        await monitor.mouseHoldTask?.value

        XCTAssertEqual(capturedEvent?.gesture, .hold)
        if case .selected(let sel) = capturedEvent?.outcome {
            XCTAssertEqual(sel.text, "held selection")
        } else {
            XCTFail("Expected selected outcome")
        }
        XCTAssertTrue(monitor.triggeredByHold)
    }

    func testOverlayPresentDisablesCopyFallbackWhileAllowingAXRead() async {
        let tracker = CopyCallTracker()
        let monitor = makeMonitor()
        monitor.isOverlayPresent = { _ in true }
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.currentCursorProvider = { .beam }
        monitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(role: "AXGroup", selectedText: "") },
            copyCapture: { _ in
                await tracker.record()
                return CapturedSelection(text: "should not copy", strategy: .keyboardCopy)
            }
        )
        var capturedEvent: SelectionEvent?
        monitor.onEvent = { capturedEvent = $0 }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        let copyCalls = await tracker.calls
        XCTAssertEqual(copyCalls, 0)
        if case .selected = capturedEvent?.outcome {
            XCTFail("Expected non-selected outcome when overlay suppresses copy")
        }
    }

    func testPreservingCopyBlockReasonRetainsOverlayDeniedAndSlowPasteboard() {
        let baseNoSelection = InternalReadResponse(result: nil, isEditable: false, status: .noSelection, traceID: nil)
        let baseCopyBlocked = InternalReadResponse(result: nil, isEditable: false, status: .copyBlocked, traceID: nil)

        XCTAssertEqual(
            OpenSelectionMonitor.preservingCopyBlockReason(
                baseCopyBlocked,
                overlayPresent: true,
                copySafety: .deniedByAccessPolicy
            ).status,
            .overlayActive
        )
        XCTAssertEqual(
            OpenSelectionMonitor.preservingCopyBlockReason(
                baseNoSelection,
                overlayPresent: false,
                copySafety: .deniedByAccessPolicy
            ).status,
            .pasteboardDenied
        )
        XCTAssertEqual(
            OpenSelectionMonitor.preservingCopyBlockReason(
                baseNoSelection,
                overlayPresent: false,
                copySafety: .blockedBySlowTypes([.pdf])
            ).status,
            .slowPasteboard
        )
    }

    private func axFirstRule() -> AppRule {
        AppRule(
            capture: CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false),
            gate: .lenient
        )
    }

    func testAXFirstSuccessSkipsOverlayAndPasteboardSafetyProbes() async {
        var overlayCalls = 0
        var safetyCalls = 0
        var snapshotCalls = 0
        let monitor = makeMonitor(rule: { _, _ in self.axFirstRule() })
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.currentCursorProvider = { .beam }
        monitor.isOverlayPresent = { _ in overlayCalls += 1; return false }
        monitor.captureSafetyDecision = { safetyCalls += 1; return .allowed }
        monitor.canSnapshotPasteboard = { snapshotCalls += 1; return true }
        monitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(selectedText: "AX success") },
            copyCapture: { _ in
                XCTFail("AX success must not attempt copy fallback")
                return nil
            }
        )

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }
        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        if case .selected(let selection) = received?.outcome {
            XCTAssertEqual(selection.text, "AX success")
        } else {
            XCTFail("Expected AX selection, got \(String(describing: received?.outcome))")
        }
        XCTAssertEqual(overlayCalls, 0)
        XCTAssertEqual(safetyCalls, 0)
        XCTAssertEqual(snapshotCalls, 0)
    }

    func testKeyboardAXFirstSuccessSkipsOverlayAndPasteboardSafetyProbes() async {
        var overlayCalls = 0
        var safetyCalls = 0
        var snapshotCalls = 0
        let monitor = makeMonitor(rule: { _, _ in self.axFirstRule() })
        monitor.keyboardDebounceNanoseconds = 1_000_000
        monitor.frontmostAppProvider = { .current }
        monitor.isOverlayPresent = { _ in overlayCalls += 1; return false }
        monitor.captureSafetyDecision = { safetyCalls += 1; return .allowed }
        monitor.canSnapshotPasteboard = { snapshotCalls += 1; return true }
        monitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(selectedText: "AX keyboard success") },
            copyCapture: { _ in
                XCTFail("AX success must not attempt copy fallback")
                return nil
            }
        )

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }
        monitor.handleKeyDown(keyCode: 0x00, flags: [.command])
        await monitor.debounceTask?.value

        if case .selected(let selection) = received?.outcome {
            XCTAssertEqual(selection.text, "AX keyboard success")
        } else {
            XCTFail("Expected AX keyboard selection, got \(String(describing: received?.outcome))")
        }
        XCTAssertEqual(overlayCalls, 0)
        XCTAssertEqual(safetyCalls, 0)
        XCTAssertEqual(snapshotCalls, 0)
    }

    func testDeferredCopyGatePreservesOverlayBlockReason() async {
        var overlayCalls = 0
        var safetyCalls = 0
        var snapshotCalls = 0
        let monitor = makeMonitor(rule: { _, _ in self.axFirstRule() })
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.currentCursorProvider = { .beam }
        monitor.isOverlayPresent = { _ in overlayCalls += 1; return true }
        monitor.captureSafetyDecision = { safetyCalls += 1; return .allowed }
        monitor.canSnapshotPasteboard = { snapshotCalls += 1; return true }
        monitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(role: "AXGroup", selectedText: "") },
            copyCapture: { _ in
                XCTFail("Overlay must suppress copy fallback")
                return nil
            }
        )

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }
        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        XCTAssertEqual(received?.outcome, .blocked(.overlayActive))
        XCTAssertEqual(overlayCalls, 1)
        XCTAssertEqual(safetyCalls, 0)
        XCTAssertEqual(snapshotCalls, 0)
    }

    func testDeferredCopyGatePreservesPasteboardBlockReasons() async {
        let cases: [(PasteboardCopySafety.CaptureDecision, BlockReason)] = [
            (.deniedByAccessPolicy, .pasteboardDenied),
            (.blockedBySlowTypes([.pdf]), .slowPasteboard)
        ]
        for (decision, expected) in cases {
            var overlayCalls = 0
            var safetyCalls = 0
            var snapshotCalls = 0
            let monitor = makeMonitor(rule: { _, _ in self.axFirstRule() })
            monitor.frontmostAppProvider = { .current }
            monitor.isSystemChrome = { _ in false }
            monitor.currentCursorProvider = { .beam }
            monitor.isOverlayPresent = { _ in overlayCalls += 1; return false }
            monitor.captureSafetyDecision = { safetyCalls += 1; return decision }
            monitor.canSnapshotPasteboard = { snapshotCalls += 1; return true }
            monitor.coordinator = SelectionRetrievalCoordinator(
                inspect: { Self.textTarget(role: "AXGroup", selectedText: "") },
                copyCapture: { _ in
                    XCTFail("Blocked pasteboard gate must suppress copy fallback")
                    return nil
                }
            )

            var received: SelectionEvent?
            monitor.onEvent = { received = $0 }
            monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
            monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
            await monitor.debounceTask?.value

            XCTAssertEqual(received?.outcome, .blocked(expected))
            XCTAssertEqual(overlayCalls, 1)
            XCTAssertEqual(safetyCalls, 1)
            XCTAssertEqual(snapshotCalls, 0)
        }
    }

    func testCopyFallbackGateChecksOverlaySafetyAndSnapshotOncePerGateEvaluation() async {
        var overlayCalls = 0
        var safetyCalls = 0
        let monitor = makeMonitor(rule: { _, _ in self.axFirstRule() })
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.currentCursorProvider = { .beam }
        monitor.isOverlayPresent = { _ in overlayCalls += 1; return false }
        monitor.captureSafetyDecision = { safetyCalls += 1; return .allowed }
        monitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(role: "AXGroup", selectedText: "") },
            copyCapture: { _ in CapturedSelection(text: "copied fallback", strategy: .keyboardCopy) }
        )

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }
        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        if case .selected(let selection) = received?.outcome {
            XCTAssertEqual(selection.text, "copied fallback")
        } else {
            XCTFail("Expected copy fallback selection, got \(String(describing: received?.outcome))")
        }
        XCTAssertEqual(overlayCalls, 1)
        XCTAssertEqual(safetyCalls, 1, "the deferred gate must evaluate its probes once")
    }

    func testOverlayBlockedCopyFirstRuleStillFallsBackToAXRead() async {
        var overlayCalls = 0
        let monitor = makeMonitor(rule: { _, _ in
            AppRule(
                capture: CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: true),
                gate: .lenient
            )
        })
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.currentCursorProvider = { .beam }
        monitor.isOverlayPresent = { _ in overlayCalls += 1; return true }
        monitor.captureSafetyDecision = { .allowed }
        monitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(selectedText: "AX fallback text") },
            copyCapture: { _ in
                XCTFail("Overlay must suppress copy fallback")
                return nil
            }
        )

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }
        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        if case .selected(let selection) = received?.outcome {
            XCTAssertEqual(selection.text, "AX fallback text")
        } else {
            XCTFail("Expected AX fallback selection, got \(String(describing: received?.outcome))")
        }
        XCTAssertEqual(overlayCalls, 1)
    }

    func testCopyOnlyRuleWithOverlayOrSafetyBlockedStillReturnsAXText() async {
        let cases: [(Bool, PasteboardCopySafety.CaptureDecision)] = [
            (true, .allowed),
            (false, .deniedByAccessPolicy),
            (false, .blockedBySlowTypes([.pdf]))
        ]
        for (overlayPresent, decision) in cases {
            let monitor = makeMonitor(rule: { _, _ in
                AppRule(
                    capture: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true),
                    gate: .lenient
                )
            })
            monitor.frontmostAppProvider = { .current }
            monitor.isSystemChrome = { _ in false }
            monitor.currentCursorProvider = { .beam }
            monitor.isOverlayPresent = { _ in overlayPresent }
            monitor.captureSafetyDecision = { decision }
            monitor.coordinator = SelectionRetrievalCoordinator(
                inspect: { Self.textTarget(selectedText: "AX copy-only text") },
                copyCapture: { _ in
                    XCTFail("Blocked copy gate must suppress copy fallback")
                    return nil
                }
            )

            var received: SelectionEvent?
            monitor.onEvent = { received = $0 }
            monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
            monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
            await monitor.debounceTask?.value

            if case .selected(let selection) = received?.outcome {
                XCTAssertEqual(selection.text, "AX copy-only text")
            } else {
                XCTFail("Expected AX fallback for copy-only rule, got \(String(describing: received?.outcome))")
            }
        }
    }

    func testCanSnapshotPasteboardSeamStillBlocksCopyFallback() async {
        var snapshotCalls = 0
        let monitor = makeMonitor(rule: { _, _ in self.axFirstRule() })
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.currentCursorProvider = { .beam }
        monitor.isOverlayPresent = { _ in false }
        monitor.captureSafetyDecision = { .allowed }
        monitor.canSnapshotPasteboard = { snapshotCalls += 1; return false }
        monitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(role: "AXGroup", selectedText: "") },
            copyCapture: { _ in
                XCTFail("Snapshot gate must suppress copy fallback")
                return nil
            }
        )

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }
        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        XCTAssertEqual(received?.outcome, .blocked(.copyBlocked))
        XCTAssertEqual(snapshotCalls, 1)
    }

    func testCaptureAutomaticCopyRechecksOverlayLiveDuringMenuWait() async {
        let board = NSPasteboard(name: NSPasteboard.Name("com.openselection.tests.monitor-overlay.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("Original", forType: .string)
        let initialChangeCount = board.changeCount
        let entered = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let probe = CopyMenuProbe(discover: { _, _, _ in
            entered.signal()
            _ = proceed.wait(timeout: .now() + 2)
            return .found(AXUIElementCreateApplication(42), isEnabled: true)
        })
        let monitor = OpenSelectionMonitor(
            configuration: InternalConfiguration(pasteboard: board),
            pasteboardCoordinator: PasteboardCoordinator(),
            menuProbe: probe,
            gestures: [.drag]
        )
        monitor.frontmostAppProvider = { StubRunningApp(bundleID: "com.example.editor", pid: 42) }
        final class Flag: @unchecked Sendable {
            var value = false
        }
        let overlay = Flag()
        monitor.isOverlayPresent = { _ in overlay.value }
        DispatchQueue.global().async {
            entered.wait()
            Task { @MainActor in
                overlay.value = true
                proceed.signal()
            }
        }
        var triggered = false
        let request = CopyRequest(
            trigger: { triggered = true },
            evidence: CopyEvidence(.test, .weak)
        )
        let response = await monitor.captureAutomaticCopy(request)
        XCTAssertEqual(response.status, .overlayActive)
        XCTAssertFalse(triggered)
        XCTAssertEqual(board.changeCount, initialChangeCount)
        XCTAssertEqual(board.string(forType: .string), "Original")
    }

    func testCaptureAutomaticCopyRechecksSafetyLiveBeforeSnapshot() async {
        let cases: [(PasteboardCopySafety.CaptureDecision, InternalReadStatus)] = [
            (.deniedByAccessPolicy, .pasteboardDenied),
            (.blockedBySlowTypes([.pdf]), .slowPasteboard)
        ]
        for (blockedDecision, expectedStatus) in cases {
            let board = NSPasteboard(name: NSPasteboard.Name("com.openselection.tests.monitor-safety.\(UUID().uuidString)"))
            defer { board.releaseGlobally() }
            board.setString("Original", forType: .string)
            let initialChangeCount = board.changeCount
            let entered = DispatchSemaphore(value: 0)
            let proceed = DispatchSemaphore(value: 0)
            let probe = CopyMenuProbe(discover: { _, _, _ in
                entered.signal()
                _ = proceed.wait(timeout: .now() + 2)
                return .found(AXUIElementCreateApplication(42), isEnabled: true)
            })
            let pbCoordinator = PasteboardCoordinator()
            let monitor = OpenSelectionMonitor(
                configuration: InternalConfiguration(pasteboard: board),
                pasteboardCoordinator: pbCoordinator,
                menuProbe: probe,
                gestures: [.drag]
            )
            monitor.frontmostAppProvider = { StubRunningApp(bundleID: "com.example.editor", pid: 42) }
            monitor.isOverlayPresent = { _ in false }
            final class SafetyBox: @unchecked Sendable {
                var decision: PasteboardCopySafety.CaptureDecision = .allowed
            }
            let safety = SafetyBox()
            monitor.captureSafetyDecision = { safety.decision }
            DispatchQueue.global().async {
                entered.wait()
                Task { @MainActor in
                    safety.decision = blockedDecision
                    proceed.signal()
                }
            }
            var triggered = false
            let request = CopyRequest(
                trigger: { triggered = true },
                evidence: CopyEvidence(.test, .weak)
            )
            let response = await monitor.captureAutomaticCopy(request)
            XCTAssertEqual(response.status, expectedStatus)
            XCTAssertFalse(triggered)
            XCTAssertEqual(pbCoordinator.snapshotCaptureCount, 0)
            XCTAssertEqual(board.changeCount, initialChangeCount)
            XCTAssertEqual(board.string(forType: .string), "Original")
        }
    }

    func testNoCopyPolicyAndIneligibleGestureSkipCopyGateProbes() async {
        var noCopyProbes = 0
        let noCopyMonitor = makeMonitor(rule: { _, _ in
            AppRule(capture: CapturePolicy(allowed: [.accessibility], preferCopy: false), gate: .lenient)
        })
        noCopyMonitor.frontmostAppProvider = { .current }
        noCopyMonitor.isSystemChrome = { _ in false }
        noCopyMonitor.currentCursorProvider = { .beam }
        noCopyMonitor.isOverlayPresent = { _ in noCopyProbes += 1; return false }
        noCopyMonitor.captureSafetyDecision = { noCopyProbes += 1; return .allowed }
        noCopyMonitor.canSnapshotPasteboard = { noCopyProbes += 1; return true }
        noCopyMonitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(role: "AXGroup", selectedText: "") },
            copyCapture: { _ in
                XCTFail("Rule without copy capability must not attempt copy")
                return nil
            }
        )
        noCopyMonitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        noCopyMonitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await noCopyMonitor.debounceTask?.value
        XCTAssertEqual(noCopyProbes, 0)

        var arrowProbes = 0
        let arrowMonitor = makeMonitor(rule: { _, _ in self.axFirstRule() })
        arrowMonitor.frontmostAppProvider = { .current }
        arrowMonitor.isSystemChrome = { _ in false }
        arrowMonitor.currentCursorProvider = { .arrow }
        arrowMonitor.isOverlayPresent = { _ in arrowProbes += 1; return false }
        arrowMonitor.captureSafetyDecision = { arrowProbes += 1; return .allowed }
        arrowMonitor.canSnapshotPasteboard = { arrowProbes += 1; return true }
        arrowMonitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(role: "AXGroup", selectedText: "") },
            copyCapture: { _ in
                XCTFail("Gesture ineligible for copy fallback must not attempt copy")
                return nil
            }
        )
        arrowMonitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        arrowMonitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await arrowMonitor.debounceTask?.value
        XCTAssertEqual(arrowProbes, 0)
    }

    func testInvalidateDeliveredSelectionEmitsProgrammaticEmptyOnce() {
        let monitor = OpenSelectionMonitor(
            configuration: .default,
            rules: .builtIn,
            gestures: [.drag, .keyboard]
        )
        let app = TargetApp(bundleID: "com.example.TestEditor", name: "TestEditor", pid: 4242)
        var events: [SelectionEvent] = []
        monitor.onEvent = { events.append($0) }

        let delivered = monitor.deliverResponse(
            InternalReadResponse(
                result: CapturedSelection(text: "selected text"),
                isEditable: false,
                status: .selection,
                traceID: nil
            ),
            app: app,
            gesture: .drag(from: .zero, to: CGPoint(x: 20, y: 0)),
            anchor: CGPoint(x: 20, y: 0)
        )
        XCTAssertTrue(delivered)
        XCTAssertEqual(events.count, 1)

        monitor.invalidateDeliveredSelection()
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events.last?.outcome, .empty)
        XCTAssertEqual(events.last?.gesture, .programmatic)

        monitor.invalidateDeliveredSelection()
        XCTAssertEqual(events.count, 2)
    }

    func testFloatingOwnWindowFramesExcludesNormalLevelWindows() {
        let normalWindow = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 300, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        normalWindow.level = .normal
        normalWindow.orderFront(nil)
        defer { normalWindow.orderOut(nil) }

        let floatingWindow = NSPanel(
            contentRect: NSRect(x: 500, y: 100, width: 200, height: 60),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        floatingWindow.level = .popUpMenu
        floatingWindow.orderFront(nil)
        defer { floatingWindow.orderOut(nil) }

        let frames = OpenSelectionMonitor.floatingOwnWindowFrames(in: [normalWindow, floatingWindow])
        XCTAssertEqual(frames, [floatingWindow.frame])
    }

    func testFloatingOwnWindowContainsExcludesShadowRingAndClickThroughWindows() {
        final class InsetClickableView: NSView {
            let inset: CGFloat
            init(frame: NSRect, inset: CGFloat) {
                self.inset = inset
                super.init(frame: frame)
            }
            @available(*, unavailable)
            required init?(coder: NSCoder) { fatalError() }
            override func isMousePoint(_ point: NSPoint, in rect: NSRect) -> Bool {
                bounds.insetBy(dx: inset, dy: inset).contains(point)
            }
        }

        final class HitTestExcludedRingView: NSView {
            let inset: CGFloat
            init(frame: NSRect, inset: CGFloat) {
                self.inset = inset
                super.init(frame: frame)
            }
            @available(*, unavailable)
            required init?(coder: NSCoder) { fatalError() }
            override func hitTest(_ point: NSPoint) -> NSView? {
                let local = convert(point, from: superview)
                return bounds.insetBy(dx: inset, dy: inset).contains(local) ? self : nil
            }
        }

        let insetPanel = NSPanel(
            contentRect: NSRect(x: 500, y: 100, width: 200, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        insetPanel.level = .popUpMenu
        insetPanel.contentView = InsetClickableView(frame: NSRect(x: 0, y: 0, width: 200, height: 100), inset: 28)
        insetPanel.orderFront(nil)
        defer { insetPanel.orderOut(nil) }

        XCTAssertFalse(OpenSelectionMonitor.floatingOwnWindowContains(point: CGPoint(x: 510, y: 110), in: [insetPanel]))
        XCTAssertTrue(OpenSelectionMonitor.floatingOwnWindowContains(point: CGPoint(x: 600, y: 150), in: [insetPanel]))

        insetPanel.ignoresMouseEvents = true
        XCTAssertFalse(OpenSelectionMonitor.floatingOwnWindowContains(point: CGPoint(x: 600, y: 150), in: [insetPanel]))

        let hitTestPanel = NSPanel(
            contentRect: NSRect(x: 500, y: 100, width: 200, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hitTestPanel.level = .popUpMenu
        hitTestPanel.contentView = HitTestExcludedRingView(frame: NSRect(x: 0, y: 0, width: 200, height: 100), inset: 12)
        hitTestPanel.orderFront(nil)
        defer { hitTestPanel.orderOut(nil) }

        XCTAssertFalse(OpenSelectionMonitor.floatingOwnWindowContains(point: CGPoint(x: 505, y: 105), in: [hitTestPanel]))
        XCTAssertTrue(OpenSelectionMonitor.floatingOwnWindowContains(point: CGPoint(x: 600, y: 150), in: [hitTestPanel]))
    }

    func testMonitorAppliesResolvedRuleGateBeforeRetrieval() async {
        let monitor = makeMonitor(
            rule: { _, _ in
                AppRule(
                    capture: CapturePolicy(allowed: [.accessibility], preferCopy: false),
                    gate: SelectionGate(skipRoles: [], allowedCursors: [.beam])
                )
            }
        )
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.currentCursorProvider = { .arrow }
        monitor.coordinator = SelectionRetrievalCoordinator(inspect: {
            Self.textTarget(selectedText: "arrow text")
        })

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        XCTAssertEqual(received?.outcome, .blocked(.copyBlocked))
    }

    func testMouseUpTargetsAXFocusedNonActivatingAppOverFrontmost() async {
        let console = StubRunningApp(bundleID: "com.apple.Console", pid: 16961)
        let tinycast = StubRunningApp(bundleID: "com.abueammar.tinycast", pid: 782)
        let monitor = makeMonitor(ignoreOwnProcess: true)
        monitor.frontmostAppProvider = { console }
        monitor.focusedAppProvider = { tinycast }
        monitor.isSystemChrome = { _ in false }
        monitor.coordinator = SelectionRetrievalCoordinator(inspect: {
            Self.textTarget(selectedText: "tinycast note text")
        })

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: console, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        XCTAssertEqual(received?.app.bundleID, "com.abueammar.tinycast")
        XCTAssertEqual(received?.app.pid, 782)
        if case .selected(let selection) = received?.outcome {
            XCTAssertEqual(selection.text, "tinycast note text")
        } else {
            XCTFail("Expected selected outcome from AX-focused app, got \(String(describing: received?.outcome))")
        }
    }

    func testMouseUpRejectsWhenAXFocusedAppChangesBeforeDelivery() async {
        let console = StubRunningApp(bundleID: "com.apple.Console", pid: 16961)
        let tinycast = StubRunningApp(bundleID: "com.abueammar.tinycast", pid: 782)
        let other = StubRunningApp(bundleID: "com.example.other", pid: 999)
        final class FocusBox: @unchecked Sendable {
            var current: NSRunningApplication
            init(_ app: NSRunningApplication) { self.current = app }
        }
        let focusBox = FocusBox(tinycast)
        let monitor = makeMonitor(ignoreOwnProcess: true)
        monitor.frontmostAppProvider = { console }
        monitor.focusedAppProvider = { focusBox.current }
        monitor.isSystemChrome = { _ in false }
        monitor.coordinator = SelectionRetrievalCoordinator(inspect: {
            focusBox.current = other
            return Self.textTarget(selectedText: "stale text")
        })

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: console, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        XCTAssertEqual(received?.outcome, .failed(.targetChanged))
    }

    func testMouseUpTargetsAXFocusedAppOverDisabledFrontmost() async {
        let disabledApp = StubRunningApp(bundleID: "com.example.disabled", pid: 49533)
        let floatingPanel = StubRunningApp(bundleID: "com.example.floating", pid: 70452, policy: .accessory)
        let monitor = makeMonitor(
            ignoreOwnProcess: true,
            shouldCapture: { app in app.bundleID != "com.example.disabled" }
        )
        monitor.frontmostAppProvider = { disabledApp }
        monitor.focusedAppProvider = { floatingPanel }
        monitor.isSystemChrome = { _ in false }
        monitor.coordinator = SelectionRetrievalCoordinator(inspect: {
            Self.textTarget(selectedText: "floating panel text")
        })

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: disabledApp, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        XCTAssertEqual(received?.app.bundleID, "com.example.floating")
        XCTAssertEqual(received?.app.pid, 70452)
        if case .selected(let selection) = received?.outcome {
            XCTAssertEqual(selection.text, "floating panel text")
        } else {
            XCTFail("Expected selected outcome over disabled frontmost app, got \(String(describing: received?.outcome))")
        }
    }

    func testMouseUpDeduplicatesFocusedAppLookups() async {
        let frontApp = StubRunningApp(bundleID: "com.example.regular", pid: 49533, policy: .regular)
        let floatingPanel = StubRunningApp(bundleID: "com.example.floating", pid: 70452, policy: .accessory)
        let lookups = CopyCallTracker()
        let monitor = makeMonitor(ignoreOwnProcess: true)
        monitor.frontmostAppProvider = { frontApp }
        monitor.focusedAppProvider = {
            await lookups.record()
            return floatingPanel
        }
        monitor.isSystemChrome = { _ in false }
        monitor.coordinator = SelectionRetrievalCoordinator(inspect: {
            Self.textTarget(selectedText: "deduped")
        })

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: frontApp, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        let count = await lookups.calls
        XCTAssertLessThanOrEqual(count, 2, "Expected at most 2 AX focused-app lookups per drag gesture, got \(count)")
    }

    func testIsTargetActiveRequiresFrontmostForRegularButAllowsAXFocusForAccessory() async {
        let regularApp = StubRunningApp(bundleID: "com.example.regular", pid: 100, policy: .regular)
        let accessoryApp = StubRunningApp(bundleID: "com.example.panel", pid: 200, policy: .accessory)

        let regularNotFrontmost = await FocusedAppIdentity.isTargetActive(
            regularApp,
            frontmostPID: 999,
            focusedApp: { regularApp }
        )
        XCTAssertFalse(regularNotFrontmost)

        let accessoryFocused = await FocusedAppIdentity.isTargetActive(
            accessoryApp,
            frontmostPID: 999,
            focusedApp: { accessoryApp }
        )
        XCTAssertTrue(accessoryFocused)

        let accessoryLostFocus = await FocusedAppIdentity.isTargetActive(
            accessoryApp,
            frontmostPID: 999,
            focusedApp: { regularApp }
        )
        XCTAssertFalse(accessoryLostFocus)
    }

    func testPreferredActiveAppPreservesFrontmostForNestedHelperBundle() {
        let browser = StubRunningApp(
            bundleID: "com.example.browser",
            pid: 500,
            policy: .regular,
            url: URL(fileURLWithPath: "/Applications/Browser.app")
        )
        let helper = StubRunningApp(
            bundleID: "com.example.browser.helper",
            pid: 501,
            policy: .prohibited,
            url: URL(fileURLWithPath: "/Applications/Browser.app/Contents/Frameworks/Helper.app")
        )
        let panel = StubRunningApp(
            bundleID: "com.example.panel",
            pid: 600,
            policy: .accessory,
            url: URL(fileURLWithPath: "/Applications/Panel.app")
        )

        XCTAssertEqual(
            FocusedAppIdentity.preferredActiveApp(frontmost: browser, focused: helper)?.processIdentifier,
            browser.processIdentifier
        )
        XCTAssertEqual(
            FocusedAppIdentity.preferredActiveApp(frontmost: browser, focused: panel)?.processIdentifier,
            panel.processIdentifier
        )
    }

    func testExplicitPullCopyFallbackSucceedsForNonActivatingFocusedApp() async {
        let board = NSPasteboard(name: .init("com.openselection.tests.explicit-nonactivating.\(UUID().uuidString)"))
        board.setString("old", forType: .string)
        defer { board.releaseGlobally() }

        var posted = 0
        let coordinator = SelectionRetrievalCoordinator(
            configuration: InternalConfiguration(pasteboard: board),
            pasteboardCoordinator: PasteboardCoordinator(),
            inspect: { _, _ in AXElementInspector.Target() },
            frontmostPID: { 49533 },
            targetActiveChecker: { pid in pid == 70452 },
            isOverlayPresent: { _ in false },
            waitForModifiers: {},
            postKey: { _, _ in
                posted += 1
                board.clearContents()
                board.setString("copied from panel", forType: .string)
            }
        )
        let response = await coordinator.retrieveResponse(
            for: TargetApp(bundleID: "com.example.panel", name: "Panel", pid: 70452),
            rule: AppRule(capture: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true)),
            gate: SelectionGate(skipRoles: [], allowedCursors: [.beam]),
            cursor: .beam,
            options: InternalReadOptions(trigger: .explicit, isSelectAll: false, copyFallback: .explicit, requireCopyEvidence: false)
        )
        XCTAssertEqual(posted, 1)
        XCTAssertEqual(response.result?.text, "copied from panel")
    }

    func testMouseHoldTargetsAXFocusedAppOverDisabledFrontmost() async {
        let disabledApp = StubRunningApp(bundleID: "com.example.disabled", pid: 49533)
        let floatingPanel = StubRunningApp(bundleID: "com.example.floating", pid: 70452, policy: .accessory)
        let monitor = makeMonitor(
            gestures: [.hold(duration: 0.01)],
            ignoreOwnProcess: true,
            shouldCapture: { app in app.bundleID != "com.example.disabled" }
        )
        monitor.holdStationaryConfirmDelayNanoseconds = 1_000_000
        monitor.frontmostAppProvider = { disabledApp }
        monitor.focusedAppProvider = { floatingPanel }
        monitor.currentMouseLocation = { CGPoint(x: 100, y: 100) }
        monitor.primaryButtonPressed = { true }
        monitor.isSystemChrome = { _ in false }
        monitor.coordinator = SelectionRetrievalCoordinator(inspect: {
            Self.textTarget(selectedText: "hold panel text")
        })

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        await monitor.mouseHoldTask?.value

        XCTAssertEqual(received?.app.bundleID, "com.example.floating")
        if case .selected(let selection) = received?.outcome {
            XCTAssertEqual(selection.text, "hold panel text")
        } else {
            XCTFail("Expected hold selection over disabled frontmost app, got \(String(describing: received?.outcome))")
        }
    }

    func testShouldMonitorFalseSkipsAllProbesAcrossDownDragUp() {
        var frontmostReads = 0
        var windowReads = 0
        var chromeReads = 0
        var cursorReads = 0
        var captureChecks = 0

        let monitor = makeMonitor(
            shouldMonitor: { false },
            shouldCapture: { _ in captureChecks += 1; return true }
        )
        monitor.frontmostAppProvider = { frontmostReads += 1; return .current }
        monitor.windowAtPoint = { _ in windowReads += 1; return nil }
        monitor.isSystemChrome = { _ in chromeReads += 1; return false }
        monitor.currentCursorProvider = { cursorReads += 1; return .arrow }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseDragged(at: CGPoint(x: 140, y: 100))
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 180, y: 100), clickCount: 1)

        XCTAssertEqual(frontmostReads, 0)
        XCTAssertEqual(windowReads, 0)
        XCTAssertEqual(chromeReads, 0)
        XCTAssertEqual(cursorReads, 0)
        XCTAssertEqual(captureChecks, 0)
        XCTAssertNil(monitor.debounceTask)
    }

    func testNormalOwnProcessFramesAvoidWindowAtPointWhenOutsideOwnWindows() {
        var windowReads = 0
        let monitor = makeMonitor(ignoreOwnProcess: true)
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.currentCursorProvider = { .arrow }
        monitor.normalOwnProcessWindowFrames = { [CGRect(x: 500, y: 500, width: 200, height: 200)] }
        monitor.windowAtPoint = { _ in
            windowReads += 1
            return SelectionGestureWindow(id: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 400), pid: 99999)
        }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        XCTAssertEqual(windowReads, 1, "handleMouseDown should only query windowAtPoint once for mouseDownWindow")

        monitor.handleMouseDragged(at: CGPoint(x: 150, y: 100))
        XCTAssertEqual(windowReads, 1, "handleMouseDragged outside own windows must not call windowAtPoint")

        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        XCTAssertEqual(windowReads, 1, "handleMouseUp outside own windows must not call windowAtPoint")
    }

    func testNormalOwnProcessFramesTreatOwnNormalWindowAsOwnProcess() {
        let ownFrame = CGRect(x: 500, y: 500, width: 200, height: 200)
        let monitor = makeMonitor(ignoreOwnProcess: true)
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.normalOwnProcessWindowFrames = { [ownFrame] }
        monitor.windowAtPoint = { _ in
            SelectionGestureWindow(id: 7, frame: ownFrame, pid: ProcessInfo.processInfo.processIdentifier)
        }

        monitor.handleMouseDown(at: CGPoint(x: 550, y: 550))
        XCTAssertNil(monitor.mouseDownLocation)
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 640, y: 550), clickCount: 1)

        XCTAssertNil(monitor.debounceTask)
    }

    func testQuickDragSamplesBeamOnFirstPostThresholdTick() {
        final class State: @unchecked Sendable {
            var now: TimeInterval = 10.0
            var cursor: SelectionCursor = .arrow
        }
        let state = State()
        let monitor = makeMonitor()
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.normalOwnProcessWindowFrames = { [] }
        monitor.uptimeProvider = { state.now }
        monitor.currentCursorProvider = { state.cursor }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        state.cursor = .beam
        state.now += 0.005
        monitor.handleMouseDragged(at: CGPoint(x: 105, y: 100))

        XCTAssertTrue(monitor.mouseDragSawBeam)
    }

    func testMouseDragThrottlesCursorSamplingAndSkipsWhenDeferred() {
        final class Clock: @unchecked Sendable {
            var now: TimeInterval = 10.0
        }
        let clock = Clock()
        var cursorReads = 0
        let monitor = makeMonitor()
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.normalOwnProcessWindowFrames = { [] }
        monitor.uptimeProvider = { clock.now }
        monitor.dragCursorSampleInterval = 0.06
        monitor.currentCursorProvider = { cursorReads += 1; return .arrow }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        XCTAssertEqual(cursorReads, 1)

        for step in 1...10 {
            clock.now += 0.005 // 5 ms ticks (within 60 ms throttle window)
            monitor.handleMouseDragged(at: CGPoint(x: 100 + CGFloat(step * 5), y: 100))
        }
        XCTAssertEqual(cursorReads, 2, "Expected initial post-threshold sample only within throttle window")

        clock.now += 0.07 // advance past 60 ms throttle window
        monitor.handleMouseDragged(at: CGPoint(x: 200, y: 100))
        XCTAssertEqual(cursorReads, 3, "Expected next cursor sample after throttle interval elapses")

        // Deferred frontmost (excluded/disabled app with non-activating override enabled)
        var deferredCursorReads = 0
        var deferredWindowReads = 0
        let disabledApp = StubRunningApp(bundleID: "com.example.disabled", pid: 49533)
        let floatingPanel = StubRunningApp(bundleID: "com.example.floating", pid: 70452, policy: .accessory)
        let deferredMonitor = makeMonitor(shouldCapture: { $0.bundleID != "com.example.disabled" })
        deferredMonitor.frontmostAppProvider = { disabledApp }
        deferredMonitor.focusedAppProvider = { floatingPanel }
        deferredMonitor.normalOwnProcessWindowFrames = { [] }
        deferredMonitor.windowAtPoint = { _ in deferredWindowReads += 1; return nil }
        deferredMonitor.currentCursorProvider = { deferredCursorReads += 1; return .arrow }

        deferredMonitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        XCTAssertEqual(deferredCursorReads, 0)
        XCTAssertEqual(deferredWindowReads, 1, "Deferred mouse-down must snapshot the window once")

        deferredMonitor.handleMouseDragged(at: CGPoint(x: 160, y: 100))
        XCTAssertEqual(deferredCursorReads, 1, "Deferred drags must sample for the beam cue on the first post-threshold tick")
        XCTAssertEqual(deferredWindowReads, 1, "Deferred drags must not probe windows again")
    }

    func testDeferredNonActivatingDragPreservesBeamCopyFallback() async {
        let disabledApp = StubRunningApp(bundleID: "com.example.disabled", pid: 49533)
        let floatingPanel = StubRunningApp(bundleID: "com.example.floating", pid: 70452, policy: .accessory)
        let monitor = makeMonitor(
            ignoreOwnProcess: true,
            shouldCapture: { $0.bundleID != "com.example.disabled" }
        )
        monitor.frontmostAppProvider = { disabledApp }
        monitor.focusedAppProvider = { floatingPanel }
        monitor.isSystemChrome = { _ in false }
        monitor.normalOwnProcessWindowFrames = { [] }
        monitor.windowAtPoint = { _ in nil }
        monitor.isOverlayPresent = { _ in false }
        monitor.captureSafetyDecision = { .allowed }
        monitor.canSnapshotPasteboard = { true }

        final class CursorState: @unchecked Sendable {
            var cursor: SelectionCursor = .arrow
        }
        let cursorState = CursorState()
        monitor.currentCursorProvider = { cursorState.cursor }
        monitor.coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textTarget(role: "AXGroup", selectedText: "") },
            copyCapture: { _ in
                CapturedSelection(text: "copied from panel", strategy: .keyboardCopy)
            }
        )

        var received: SelectionEvent?
        monitor.onEvent = { received = $0 }

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        cursorState.cursor = .beam
        monitor.handleMouseDragged(at: CGPoint(x: 160, y: 100))
        cursorState.cursor = .arrow
        monitor.handleMouseUp(app: disabledApp, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        XCTAssertEqual(received?.app.bundleID, "com.example.floating")
        if case .selected(let selection) = received?.outcome {
            XCTAssertEqual(selection.text, "copied from panel")
        } else {
            XCTFail("Expected beam copy fallback over disabled frontmost app, got \(String(describing: received?.outcome))")
        }
    }

    func testDeferredNonActivatingGestureRejectsWindowMove() async {
        let disabledApp = StubRunningApp(bundleID: "com.example.disabled", pid: 49533)
        let floatingPanel = StubRunningApp(bundleID: "com.example.floating", pid: 70452, policy: .accessory)
        let frame = CGRect(x: 100, y: 100, width: 500, height: 400)
        let monitor = makeMonitor(
            ignoreOwnProcess: true,
            shouldCapture: { $0.bundleID != "com.example.disabled" }
        )
        monitor.frontmostAppProvider = { disabledApp }
        monitor.focusedAppProvider = { floatingPanel }
        monitor.isSystemChrome = { _ in false }
        monitor.normalOwnProcessWindowFrames = { [] }
        monitor.windowAtPoint = { _ in SelectionGestureWindow(id: 123, frame: frame) }
        monitor.windowFrame = { _ in frame.offsetBy(dx: 60, dy: 0) }
        monitor.coordinator = SelectionRetrievalCoordinator(inspect: {
            XCTFail("Moving panel gestures must be rejected before retrieval")
            return Self.textTarget(selectedText: "old selection")
        }, copyCapture: { _ in
            XCTFail("Moving panel gestures must never attempt Copy")
            return nil
        })

        monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
        monitor.handleMouseUp(app: disabledApp, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
        await monitor.debounceTask?.value

        XCTAssertNil(monitor.debounceTask)
    }

    func testPlainSingleClickMouseUpSkipsOwnProcessAndCaptureProbesWhenNoSelection() {
        var windowReads = 0
        var captureChecks = 0
        let monitor = makeMonitor(shouldCapture: { _ in captureChecks += 1; return true })
        monitor.frontmostAppProvider = { .current }
        monitor.isSystemChrome = { _ in false }
        monitor.normalOwnProcessWindowFrames = { [] }
        monitor.windowAtPoint = { _ in windowReads += 1; return nil }

        // Simulate mouse-up with no drag and clickCount == 1 (plain click) and no delivered selection.
        monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 100, y: 100), clickCount: 1)

        XCTAssertEqual(windowReads, 0)
        XCTAssertEqual(captureChecks, 0)
        XCTAssertNil(monitor.debounceTask)
    }

    func testCopyFallbackGateDiagnosticsRecordSlowTypesDeniedAndSnapshotReasons() async throws {
        let slowTypeA = NSPasteboard.PasteboardType("public.rtfd")
        let slowTypeB = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url")

        let cases: [(PasteboardCopySafety.CaptureDecision, Bool, BlockReason?, String, String?)] = [
            (.blockedBySlowTypes([slowTypeA, slowTypeB]), true, .slowPasteboard, "slowPasteboard", "com.apple.pasteboard.promised-file-url,public.rtfd"),
            (.deniedByAccessPolicy, true, .pasteboardDenied, "pasteboardDenied", nil),
            (.allowed, false, .copyBlocked, "snapshotBlocked", nil)
        ]

        for (decision, canSnapshot, expectedBlock, expectedReason, expectedSlowTypes) in cases {
            let sink = RingBufferSink(capacity: 64, minimumLevel: .debug)
            let monitor = OpenSelectionMonitor(
                configuration: InternalConfiguration(excludedBundleIDs: []),
                rules: .none,
                gestures: [.drag],
                ignoreOwnProcess: true,
                rule: { _, _ in self.axFirstRule() },
                diagnostics: sink
            )
            monitor.frontmostAppProvider = { .current }
            monitor.isSystemChrome = { _ in false }
            monitor.currentCursorProvider = { .beam }
            monitor.isOverlayPresent = { _ in false }
            monitor.captureSafetyDecision = { decision }
            monitor.canSnapshotPasteboard = { canSnapshot }
            monitor.coordinator = SelectionRetrievalCoordinator(
                inspect: { Self.textTarget(role: "AXGroup", selectedText: "") },
                copyCapture: { _ in
                    XCTFail("Blocked gate must suppress copy fallback")
                    return nil
                },
                diagnostics: sink
            )

            var received: SelectionEvent?
            monitor.onEvent = { received = $0 }
            monitor.handleMouseDown(at: CGPoint(x: 100, y: 100))
            monitor.handleMouseUp(app: .current, cursor: CGPoint(x: 200, y: 100), clickCount: 1)
            await monitor.debounceTask?.value

            XCTAssertEqual(received?.outcome, .blocked(expectedBlock!))
            let events = sink.snapshot()
            let gateEvent = try XCTUnwrap(events.first { $0.message == "copy fallback gate blocked" })
            if expectedReason == "snapshotBlocked" {
                XCTAssertEqual(gateEvent.fields["reason"], .staticToken("snapshotBlocked"))
            } else {
                XCTAssertEqual(gateEvent.fields["reason"], .blockReason(expectedBlock!))
            }
            if let expectedSlowTypes {
                XCTAssertEqual(gateEvent.fields["slowTypes"], .privateToken(expectedSlowTypes))
            } else {
                XCTAssertNil(gateEvent.fields["slowTypes"])
            }
            let blockEvent = try XCTUnwrap(events.first { $0.message == "copy fallback blocked" })
            XCTAssertEqual(
                blockEvent.fields["blockStatus"],
                .staticToken(SelectionTrace.statusToken(expectedBlock == .slowPasteboard ? .slowPasteboard : expectedBlock == .pasteboardDenied ? .pasteboardDenied : .copyBlocked))
            )
        }
    }

    private final class StubRunningApp: NSRunningApplication, @unchecked Sendable {
        private let stubBundleID: String
        private let stubPID: pid_t
        private let stubPolicy: NSApplication.ActivationPolicy
        private let stubURL: URL?

        init(
            bundleID: String,
            pid: pid_t,
            policy: NSApplication.ActivationPolicy = .regular,
            url: URL? = nil
        ) {
            self.stubBundleID = bundleID
            self.stubPID = pid
            self.stubPolicy = policy
            self.stubURL = url
            super.init()
        }

        override var bundleIdentifier: String? { stubBundleID }
        override var processIdentifier: pid_t { stubPID }
        override var isTerminated: Bool { false }
        override var activationPolicy: NSApplication.ActivationPolicy { stubPolicy }
        override var bundleURL: URL? { stubURL }
    }

    private actor CopyCallTracker {
        var calls = 0
        func record() { calls += 1 }
    }
}
