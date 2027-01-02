// PopupPageSwipeRecognizerTests.swift
// OpenClipTests
import XCTest
import AppKit
import SwiftUI
import CoreGraphics
import Core
@testable import OpenClip

@MainActor
final class PopupPageSwipeRecognizerTests: XCTestCase {
    override func setUp() {
        super.setUp()
        TestIsolation.reset()
    }

    // MARK: - Pure Recognizer

    func testHorizontalTrackpadSwipeStepsNextOnceAndIgnoresMomentum() {
        var recognizer = PopupPageSwipeRecognizer()

        XCTAssertEqual(recognizer.handle(.init(deltaX: 0, phase: .began, timestamp: 1)), .undecided)
        XCTAssertEqual(recognizer.handle(.init(deltaX: -20, phase: .changed, timestamp: 1.01)), .horizontal(step: nil))
        XCTAssertEqual(recognizer.handle(.init(deltaX: -24, phase: .changed, timestamp: 1.02)), .horizontal(step: .next))
        XCTAssertEqual(recognizer.handle(.init(deltaX: -30, phase: .changed, timestamp: 1.03)), .horizontal(step: nil))
        XCTAssertEqual(recognizer.handle(.init(deltaX: -10, phase: .ended, timestamp: 1.04)), .horizontal(step: nil))

        // Momentum keeps the claim alive but never turns extra pages.
        XCTAssertEqual(
            recognizer.handle(.init(deltaX: -60, momentumPhase: .began, timestamp: 1.05)),
            .horizontal(step: nil)
        )
        XCTAssertEqual(
            recognizer.handle(.init(deltaX: -40, momentumPhase: .changed, timestamp: 1.06)),
            .horizontal(step: nil)
        )
        XCTAssertEqual(
            recognizer.handle(.init(deltaX: 0, momentumPhase: .ended, timestamp: 1.07)),
            .horizontal(step: nil)
        )

        // A fresh physical gesture may step again in either direction.
        XCTAssertEqual(recognizer.handle(.init(deltaX: 0, phase: .began, timestamp: 2)), .undecided)
        XCTAssertEqual(recognizer.handle(.init(deltaX: 50, phase: .changed, timestamp: 2.01)), .horizontal(step: .previous))
    }

    func testHorizontalSwipeBelowThresholdIsConsumedWithoutStepping() {
        var recognizer = PopupPageSwipeRecognizer()
        XCTAssertEqual(recognizer.handle(.init(deltaX: 0, phase: .began, timestamp: 1)), .undecided)
        XCTAssertEqual(recognizer.handle(.init(deltaX: 20, phase: .changed, timestamp: 1.01)), .horizontal(step: nil))
        XCTAssertEqual(recognizer.handle(.init(deltaX: 10, phase: .changed, timestamp: 1.02)), .horizontal(step: nil))
        XCTAssertEqual(recognizer.handle(.init(deltaX: 0, phase: .ended, timestamp: 1.03)), .horizontal(step: nil))
    }

    func testVerticalGestureStaysVertical() {
        var recognizer = PopupPageSwipeRecognizer()
        XCTAssertEqual(recognizer.handle(.init(deltaY: 0, phase: .began, timestamp: 1)), .undecided)
        XCTAssertEqual(recognizer.handle(.init(deltaX: 1, deltaY: 12, phase: .changed, timestamp: 1.01)), .vertical)
        XCTAssertEqual(recognizer.handle(.init(deltaX: 2, deltaY: 20, phase: .changed, timestamp: 1.02)), .vertical)
        XCTAssertEqual(recognizer.handle(.init(deltaY: 0, phase: .ended, timestamp: 1.03)), .vertical)
    }

    func testAmbiguousDiagonalGestureFallsBackToVertical() {
        var recognizer = PopupPageSwipeRecognizer()
        XCTAssertEqual(recognizer.handle(.init(deltaX: 10, deltaY: 10, phase: .began, timestamp: 1)), .undecided)
        XCTAssertEqual(recognizer.handle(.init(deltaX: 4, deltaY: 4, phase: .changed, timestamp: 1.01)), .vertical)
    }

    func testSlightlyDiagonalHorizontalSwipeLocksHorizontalInsteadOfVertical() {
        var recognizer = PopupPageSwipeRecognizer()
        XCTAssertEqual(recognizer.handle(.init(deltaX: 0, deltaY: 0, phase: .began, timestamp: 1)), .undecided)
        XCTAssertEqual(recognizer.handle(.init(deltaX: -14, deltaY: 11, phase: .changed, timestamp: 1.01)), .horizontal(step: nil))
        XCTAssertEqual(recognizer.handle(.init(deltaX: -32, deltaY: 8, phase: .changed, timestamp: 1.02)), .horizontal(step: .next))
    }

    @MainActor
    func testControllerVerticalFallbackOverBarIgnoresHorizontalDeltaForDismissal() {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer { coordinator.replaceActions(matching: { _ in true }, with: originalActions) }
        coordinator.replaceActions(
            matching: { _ in true },
            with: (0..<5).map { SwipeMockAction(id: "diag.item\($0)", title: "Item \($0)") }
        )

        let controller = PopupWindowController(
            resultHandler: SwipeMockResultHandler(),
            pasteProbe: SwipeImmediatePasteProbe(),
            settingsStore: MemorySettingsStore()
        )
        defer { controller.hide() }
        controller.show(for: SwipeTestSupport.selection(text: "diag"), pasteAvailable: true)
        controller.pagedBarSurfaceOverride = { _ in .mainBar }
        controller.pointerLocationProvider = { .zero }

        // Starts vertical enough to lock `.vertical`, and must neither dismiss nor leak over the bar.
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: 0, dy: 0, phase: 1)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: 0, dy: -11, phase: 2)))
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: -20, dy: 0, phase: 2)))
        XCTAssertTrue(controller.isVisible, "scrolling over a bar must not dismiss the popup")
    }

    func testDiscreteWheelStepsAfterAccumulatedTravelAndResetsAfterIdleGap() {
        var recognizer = PopupPageSwipeRecognizer()
        XCTAssertEqual(recognizer.handle(.init(deltaX: -20, timestamp: 1.0)), .horizontal(step: nil))
        XCTAssertEqual(recognizer.handle(.init(deltaX: -20, timestamp: 1.05)), .horizontal(step: nil))
        XCTAssertEqual(recognizer.handle(.init(deltaX: -20, timestamp: 1.10)), .horizontal(step: .next))
        // The travel resets after a step, so another step needs another threshold's worth.
        XCTAssertEqual(recognizer.handle(.init(deltaX: -20, timestamp: 1.15)), .horizontal(step: nil))
        // A gap longer than the idle window begins a fresh gesture.
        XCTAssertEqual(recognizer.handle(.init(deltaX: 20, timestamp: 1.50)), .horizontal(step: nil))
        XCTAssertEqual(recognizer.handle(.init(deltaX: 20, timestamp: 1.55)), .horizontal(step: nil))
        XCTAssertEqual(recognizer.handle(.init(deltaX: 20, timestamp: 1.60)), .horizontal(step: .previous))
    }

    func testNormalizedDeltasScaleLineBasedWheelEvents() {
        let points = PopupPageSwipeRecognizer.normalizedScrollDeltas(
            scrollingDeltaX: -1,
            scrollingDeltaY: 0,
            fallbackDeltaX: 0,
            fallbackDeltaY: 0,
            isPrecise: false
        )
        XCTAssertEqual(points.x, -PopupPageSwipeRecognizer.nonPreciseLinePoints)
        XCTAssertEqual(points.y, 0)

        let precise = PopupPageSwipeRecognizer.normalizedScrollDeltas(
            scrollingDeltaX: -25,
            scrollingDeltaY: 2,
            fallbackDeltaX: 0,
            fallbackDeltaY: 0,
            isPrecise: true
        )
        XCTAssertEqual(precise.x, -25)
        XCTAssertEqual(precise.y, 2)

        let fallback = PopupPageSwipeRecognizer.normalizedScrollDeltas(
            scrollingDeltaX: 0,
            scrollingDeltaY: 0,
            fallbackDeltaX: 1,
            fallbackDeltaY: 0,
            isPrecise: false
        )
        XCTAssertEqual(fallback.x, PopupPageSwipeRecognizer.nonPreciseLinePoints)
    }

    func testCancelledGestureResetsClaimAndMayBeginIsIgnored() {
        var recognizer = PopupPageSwipeRecognizer()
        XCTAssertEqual(recognizer.handle(.init(deltaX: 0, phase: .began, timestamp: 1)), .undecided)
        XCTAssertEqual(recognizer.handle(.init(deltaX: -20, phase: .changed, timestamp: 1.01)), .horizontal(step: nil))
        XCTAssertEqual(recognizer.handle(.init(deltaX: 0, phase: .cancelled, timestamp: 1.02)), .horizontal(step: nil))
        XCTAssertEqual(recognizer.handle(.init(deltaX: 0, phase: .mayBegin, timestamp: 1.03)), .undecided)
        XCTAssertEqual(recognizer.handle(.init(deltaX: 0, phase: .began, timestamp: 2)), .undecided)
        XCTAssertEqual(recognizer.handle(.init(deltaX: 50, phase: .changed, timestamp: 2.01)), .horizontal(step: .previous))
    }

    func testPausingMidTrackpadGestureDoesNotResetClaimOrStepLimit() {
        var recognizer = PopupPageSwipeRecognizer()
        XCTAssertEqual(recognizer.handle(.init(deltaX: 0, phase: .began, timestamp: 1.0)), .undecided)
        XCTAssertEqual(recognizer.handle(.init(deltaX: -50, phase: .changed, timestamp: 1.02)), .horizontal(step: .next))

        // Pause longer than the discrete mouse-wheel idle gap without lifting fingers.
        recognizer.resetIfIdle(at: 2.0)
        XCTAssertEqual(recognizer.handle(.init(deltaX: -50, phase: .changed, timestamp: 2.0)), .horizontal(step: nil))
        XCTAssertEqual(recognizer.handle(.init(deltaX: 0, phase: .ended, timestamp: 2.05)), .horizontal(step: nil))

        // Once the trackpad gesture ends, a later phase-less mouse-wheel scroll resets cleanly.
        XCTAssertEqual(recognizer.handle(.init(deltaX: 50, timestamp: 3.0)), .horizontal(step: .previous))
    }

    func testSwipeEventDirectionMapping() {
        XCTAssertEqual(PopupPageSwipeRecognizer.swipeStep(deltaX: 1, deltaY: 0), .next)
        XCTAssertEqual(PopupPageSwipeRecognizer.swipeStep(deltaX: -1, deltaY: 0), .previous)
        XCTAssertNil(PopupPageSwipeRecognizer.swipeStep(deltaX: 0, deltaY: 1))
        XCTAssertNil(PopupPageSwipeRecognizer.swipeStep(deltaX: 1, deltaY: 2))
    }

    func testSteppedPageWrapsAcrossAvailablePages() {
        XCTAssertEqual(PopupPageLayout.steppedPage(currentPage: 0, delta: 1, pageCount: 3), 1)
        XCTAssertEqual(PopupPageLayout.steppedPage(currentPage: 2, delta: 1, pageCount: 3), 0)
        XCTAssertEqual(PopupPageLayout.steppedPage(currentPage: 0, delta: -1, pageCount: 3), 2)
        XCTAssertEqual(PopupPageLayout.steppedPage(currentPage: 1, delta: 5, pageCount: 3), 2)
        XCTAssertEqual(PopupPageLayout.steppedPage(currentPage: 0, delta: 1, pageCount: 1), 0)
        XCTAssertEqual(PopupPageLayout.steppedPage(currentPage: 0, delta: 1, pageCount: 0), 0)
    }

    func testModeStoreRequestGetsFreshIdentityAndClampedDirection() {
        let store = PopupModeStore()
        store.requestPageStep(.next, on: .mainBar)
        let first = store.pageStepRequest
        XCTAssertEqual(first?.surface, .mainBar)
        XCTAssertEqual(first?.delta, 1)

        store.requestPageStep(.previous, on: .subBar)
        let second = store.pageStepRequest
        XCTAssertEqual(second?.surface, .subBar)
        XCTAssertEqual(second?.delta, -1)
        XCTAssertNotEqual(first?.id, second?.id)
    }

    // MARK: - Controller Integration

    @MainActor
    func testControllerHorizontalScrollRequestsPageInsteadOfDismissing() {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer { coordinator.replaceActions(matching: { _ in true }, with: originalActions) }

        coordinator.replaceActions(
            matching: { _ in true },
            with: (0..<5).map { SwipeMockAction(id: "swipe.item\($0)", title: "Item \($0)") }
        )

        let settings = MemorySettingsStore()
        settings.set(.popupPageSize, value: 3)
        let controller = PopupWindowController(
            resultHandler: SwipeMockResultHandler(),
            pasteProbe: SwipeImmediatePasteProbe(),
            settingsStore: settings
        )
        defer { controller.hide() }
        controller.show(for: SwipeTestSupport.selection(text: "swipe"), pasteAvailable: true)
        controller.pagedBarSurfaceOverride = { _ in .mainBar }
        controller.pointerLocationProvider = { .zero }

        let began = makeScrollEvent(dx: 0, phase: 1)
        let drift = makeScrollEvent(dx: -20, phase: 2)
        let step = makeScrollEvent(dx: -24, phase: 2)
        XCTAssertFalse(controller.handleEventAndShouldSwallow(began))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(drift))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(step))
        XCTAssertTrue(controller.isVisible, "paging must not dismiss the popup")
        XCTAssertEqual(controller.modeStore.pageStepRequest?.surface, .mainBar)
        XCTAssertEqual(controller.modeStore.pageStepRequest?.delta, 1)
        let firstRequestID = controller.modeStore.pageStepRequest?.id

        // Momentum after the step is swallowed and must not turn another page.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: -40, momentum: 1)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: -30, momentum: 2)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: 0, momentum: 3)))
        XCTAssertEqual(controller.modeStore.pageStepRequest?.id, firstRequestID)
        XCTAssertTrue(controller.isVisible)

        // A new gesture in the opposite direction steps back.
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: 0, phase: 1)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: 50, phase: 2)))
        XCTAssertEqual(controller.modeStore.pageStepRequest?.delta, -1)
        XCTAssertNotEqual(controller.modeStore.pageStepRequest?.id, firstRequestID)
        XCTAssertTrue(controller.isVisible)
    }

    @MainActor
    func testControllerVerticalScrollOverBarDoesNotDismiss() {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer { coordinator.replaceActions(matching: { _ in true }, with: originalActions) }
        coordinator.replaceActions(
            matching: { _ in true },
            with: (0..<4).map { SwipeMockAction(id: "vertical.item\($0)", title: "Item \($0)") }
        )

        let controller = PopupWindowController(
            resultHandler: SwipeMockResultHandler(),
            pasteProbe: SwipeImmediatePasteProbe(),
            settingsStore: MemorySettingsStore()
        )
        defer { controller.hide() }
        controller.show(for: SwipeTestSupport.selection(text: "vertical"), pasteAvailable: true)
        controller.pagedBarSurfaceOverride = { _ in .mainBar }
        controller.pointerLocationProvider = { .zero }

        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dy: 0, phase: 1)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dy: -15, phase: 2)))
        XCTAssertTrue(controller.isVisible, "vertical scroll directly over the bar must not dismiss the popup")
    }

    @MainActor
    func testControllerHorizontalScrollOutsideBarDismissesWithoutStepping() {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer { coordinator.replaceActions(matching: { _ in true }, with: originalActions) }
        coordinator.replaceActions(
            matching: { _ in true },
            with: (0..<4).map { SwipeMockAction(id: "outside.item\($0)", title: "Item \($0)") }
        )

        let controller = PopupWindowController(
            resultHandler: SwipeMockResultHandler(),
            pasteProbe: SwipeImmediatePasteProbe(),
            settingsStore: MemorySettingsStore()
        )
        defer { controller.hide() }
        controller.show(for: SwipeTestSupport.selection(text: "outside"), pasteAvailable: true)
        controller.pagedBarSurfaceOverride = { _ in nil }
        controller.pointerLocationProvider = { .zero }

        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: 0, phase: 1)))
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: -30, phase: 2)))
        XCTAssertFalse(controller.isVisible, "scrolling outside the bars must dismiss the popup")
        XCTAssertNil(controller.modeStore.pageStepRequest, "outside horizontal scrolls must not page a bar")
    }

    @MainActor
    func testControllerLatchesPagingSurfaceWhenPointerLeavesBarMidGesture() {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer { coordinator.replaceActions(matching: { _ in true }, with: originalActions) }
        coordinator.replaceActions(
            matching: { _ in true },
            with: (0..<5).map { SwipeMockAction(id: "latch.item\($0)", title: "Item \($0)") }
        )

        let settings = MemorySettingsStore()
        settings.set(.popupPageSize, value: 3)
        let controller = PopupWindowController(
            resultHandler: SwipeMockResultHandler(),
            pasteProbe: SwipeImmediatePasteProbe(),
            settingsStore: settings
        )
        defer { controller.hide() }
        controller.show(for: SwipeTestSupport.selection(text: "latch"), pasteAvailable: true)
        var pointerIsOverBar = true
        controller.pagedBarSurfaceOverride = { _ in pointerIsOverBar ? .mainBar : nil }
        controller.pointerLocationProvider = { .zero }

        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: 0, phase: 1)))
        // The bar may shrink under the pointer after a page flip; the gesture keeps its claim.
        pointerIsOverBar = false
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: -30, phase: 2)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: -20, phase: 2)))
        XCTAssertEqual(controller.modeStore.pageStepRequest?.delta, 1)
        let requestID = controller.modeStore.pageStepRequest?.id

        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: -40, momentum: 1)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: -30, momentum: 2)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: 0, momentum: 3)))
        XCTAssertTrue(controller.isVisible, "momentum after the bar shrank must not dismiss the popup")
        XCTAssertEqual(controller.modeStore.pageStepRequest?.id, requestID)
    }

    @MainActor
    func testControllerVerticalScrollOutsideBarStillDismisses() {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer { coordinator.replaceActions(matching: { _ in true }, with: originalActions) }
        coordinator.replaceActions(
            matching: { _ in true },
            with: (0..<4).map { SwipeMockAction(id: "outside.vertical\($0)", title: "Item \($0)") }
        )

        let controller = PopupWindowController(
            resultHandler: SwipeMockResultHandler(),
            pasteProbe: SwipeImmediatePasteProbe(),
            settingsStore: MemorySettingsStore()
        )
        defer { controller.hide() }
        controller.show(for: SwipeTestSupport.selection(text: "vertical outside"), pasteAvailable: true)
        controller.pagedBarSurfaceOverride = { _ in nil }
        controller.pointerLocationProvider = { .zero }

        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dy: 0, phase: 1)))
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dy: -15, phase: 2)))
        XCTAssertFalse(controller.isVisible)
    }

    @MainActor
    func testControllerHorizontalScrollStartingOutsideCannotClaimBarMidGesture() {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer { coordinator.replaceActions(matching: { _ in true }, with: originalActions) }
        coordinator.replaceActions(
            matching: { _ in true },
            with: (0..<5).map { SwipeMockAction(id: "outside.claim\($0)", title: "Item \($0)") }
        )

        let settings = MemorySettingsStore()
        settings.set(.popupPageSize, value: 3)
        let controller = PopupWindowController(
            resultHandler: SwipeMockResultHandler(),
            pasteProbe: SwipeImmediatePasteProbe(),
            settingsStore: settings
        )
        defer { controller.hide() }
        controller.show(for: SwipeTestSupport.selection(text: "outside claim"), pasteAvailable: true)

        var surface: PopupPageSurface? = nil
        controller.pagedBarSurfaceOverride = { _ in surface }
        controller.pointerLocationProvider = { .zero }

        // Gesture begins outside both bars, then pointer moves over the main bar before stepping.
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: 0, phase: 1)))
        surface = .mainBar
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: -5, phase: 2)))
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: -5, phase: 2)))
        XCTAssertTrue(controller.isVisible)
        XCTAssertNil(controller.modeStore.pageStepRequest, "gesture that started outside must stay outside")

        // Once outside scrolling passes the dismissal threshold, further events over the bar cannot page.
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: -20, phase: 2)))
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: -30, phase: 2)))
        XCTAssertNil(controller.modeStore.pageStepRequest)
    }

    @MainActor
    func testGlobalScrollWheelNeverPagesPopupBar() {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer { coordinator.replaceActions(matching: { _ in true }, with: originalActions) }
        coordinator.replaceActions(
            matching: { _ in true },
            with: (0..<5).map { SwipeMockAction(id: "global.scroll\($0)", title: "Item \($0)") }
        )

        let settings = MemorySettingsStore()
        settings.set(.popupPageSize, value: 3)
        let controller = PopupWindowController(
            resultHandler: SwipeMockResultHandler(),
            pasteProbe: SwipeImmediatePasteProbe(),
            settingsStore: settings
        )
        defer { controller.hide() }
        controller.show(for: SwipeTestSupport.selection(text: "global scroll"), pasteAvailable: true)
        controller.pagedBarSurfaceOverride = { _ in .mainBar }
        controller.pointerLocationProvider = { .zero }

        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: 0, phase: 1), isLocal: false))
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: -50, phase: 2), isLocal: false))
        XCTAssertFalse(controller.isVisible, "global scroll outside the popup must dismiss")
        XCTAssertNil(controller.modeStore.pageStepRequest, "global scroll events must never page popup bars")
    }

    @MainActor
    func testRealBarRoutingHandlesUnattachedScrollHeldMorphMarginAndSubBarSwipe() {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer { coordinator.replaceActions(matching: { _ in true }, with: originalActions) }
        coordinator.replaceActions(
            matching: { _ in true },
            with: (0..<5).map { SwipeMockAction(id: "real.route\($0)", title: "Item \($0)") }
        )

        let settings = MemorySettingsStore()
        settings.set(.popupPageSize, value: 3)
        let visibleMainPanel = SwipeVisiblePopupPanel()
        let visibleSubPanel = SwipeVisibleSubBarPanel()
        let controller = PopupWindowController(
            resultHandler: SwipeMockResultHandler(),
            pasteProbe: SwipeImmediatePasteProbe(),
            subBarController: SubBarPanelController(panel: visibleSubPanel),
            settingsStore: settings
        )
        controller.panel = visibleMainPanel
        defer { controller.hide() }
        controller.show(for: SwipeTestSupport.selection(text: "real route"), pasteAvailable: true)

        guard let panel = controller.panel else {
            XCTFail("Expected popup panel after show")
            return
        }
        let panelFrame = NSRect(x: 200, y: 200, width: 320, height: 100)
        panel.horizontalAnchor = .none
        panel.setFrame(panelFrame, display: false)
        controller.pagedBarSurfaceOverride = nil

        let cardCenter = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        controller.pointerLocationProvider = { cardCenter }
        XCTAssertTrue(controller.isOverPanelContent(cardCenter), "panel=\(panel.frame) content=\(String(describing: panel.contentView?.bounds)) center=\(cardCenter)")

        // Unattached (event.window == nil) local scroll inside the real bar frame routes to .mainBar and pages.
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: 0, phase: 1)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: -50, phase: 2)))
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.pageStepRequest?.surface, .mainBar)
        XCTAssertEqual(controller.modeStore.pageStepRequest?.delta, 1)
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: 0, phase: 3)))

        // Shrinking morph leaves a held transparent margin that still belongs to the bar for back-to-back swipes.
        controller.reduceMotionProvider = { false }
        let preShrinkFrame = panel.frame
        controller.widthMorph.paginate(to: .panel(200), anchor: .right) {}
        XCTAssertTrue(controller.widthMorph.isMorphing)
        let heldMarginPoint = CGPoint(
            x: preShrinkFrame.minX + PopupMetrics.popupShadowInset + 10,
            y: preShrinkFrame.midY
        )
        XCTAssertFalse(controller.isOverPanelContent(heldMarginPoint), "held margin must stay click-through")
        XCTAssertTrue(controller.isOverBarForSwipe(heldMarginPoint, isSubBar: false), "held margin must still catch swipes (panel=\(panel.frame) point=\(heldMarginPoint))")

        controller.pointerLocationProvider = { heldMarginPoint }
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: 0, phase: 1)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeScrollEvent(dx: 50, phase: 2)))
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.pageStepRequest?.surface, .mainBar)
        XCTAssertEqual(controller.modeStore.pageStepRequest?.delta, -1)
        controller.widthMorph.reset()

        // Swipe over an open real sub-bar panel does not dismiss the popup; outside still does.
        let shownSubBar = controller.subBarController.show(
            for: SwipeMockAction(id: "group.test", title: "Group"),
            parentIndex: 0,
            subActions: (0..<4).map { SwipeMockAction(id: "sub.route\($0)", title: "Sub \($0)") },
            parentButtonScreenFrame: NSRect(x: 300, y: 260, width: 40, height: 32),
            isPinned: true,
            effectiveTheme: "dark",
            effectiveColorScheme: .dark,
            scale: 1.0,
            context: ActionContext(selection: SwipeTestSupport.selection(text: "real route")),
            presenter: ActionCustomizationManager.shared,
            modeStore: controller.modeStore,
            settingsStore: settings,
            onResult: { _ in },
            onRunAI: { _ in },
            onRunLoadingAction: { _, _ in },
            onWillPerformAction: { _, _ in true },
            onActionPerformed: { _ in },
            onClickIntent: { .primary }
        )
        XCTAssertTrue(shownSubBar)
        let subFrame = controller.subBarController.panelFrame
        let subCenter = CGPoint(x: subFrame.midX, y: subFrame.midY)
        XCTAssertFalse(controller.shouldDismissOnSwipe(at: subCenter), "swipe over an open sub-bar must not dismiss")
        XCTAssertTrue(controller.shouldDismissOnSwipe(at: CGPoint(x: 10, y: 10)), "swipe outside both bars must dismiss")
    }

    // MARK: - Helpers

    @MainActor
    private func makeScrollEvent(
        dx: Double = 0,
        dy: Double = 0,
        phase: Int64 = 0,
        momentum: Int64 = 0
    ) -> NSEvent {
        let cgEvent = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: Int32(dy),
            wheel2: Int32(dx),
            wheel3: 0
        )!
        cgEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cgEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cgEvent.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        cgEvent.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
        cgEvent.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
        return NSEvent(cgEvent: cgEvent)!
    }
}

private enum SwipeTestSupport {
    @MainActor
    static func selection(text: String) -> SelectionContext {
        SelectionContext(
            text: text,
            sourceApp: TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 9100),
            cursorPosition: CGPoint(x: 400, y: 300)
        )
    }
}

private struct SwipeMockAction: Action, Sendable {
    let id: String
    let title: String
    var icon: ActionIcon { .symbol("star") }
    var chrome: ActionChrome { ActionChrome(popupBehavior: .perform) }

    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .none }
}

private struct SwipeImmediatePasteProbe: PasteAvailabilityProbing {
    func canPaste(in app: NSRunningApplication?, policy: AppPolicyContext) async -> Bool? { true }
}

private struct SwipeMockResultHandler: ActionResultHandler {
    @MainActor func handle(_ result: ActionResult, in view: NSView?) async throws {}
    @MainActor func handleWithoutDismissal(_ result: ActionResult, in view: NSView?) async {}
}

@MainActor
private final class SwipeVisiblePopupPanel: PopupPanel {
    override var isVisible: Bool { true }
    override func orderOut(_ sender: Any?) {}
    override func orderFront(_ sender: Any?) {}
}

@MainActor
private final class SwipeVisibleSubBarPanel: SubBarPanel {
    override var isVisible: Bool { true }
    override func orderOut(_ sender: Any?) {}
    override func orderFront(_ sender: Any?) {}
}
