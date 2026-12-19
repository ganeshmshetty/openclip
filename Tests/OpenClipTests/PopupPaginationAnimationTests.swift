import AppKit
import SwiftUI
import XCTest
@testable import Core
@testable import OpenClip

@MainActor
final class PopupPaginationAnimationTests: XCTestCase {
    override func setUp() {
        super.setUp()
        TestIsolation.reset()
    }

    func testDirectionalPageTransitionValuesForForwardAndBackwardDirections() {
        let forward = DirectionalPageTransition(direction: 1, travel: 14, reduceMotion: false)
        XCTAssertEqual(forward.xOffset(for: .willAppear), 14)
        XCTAssertEqual(forward.xOffset(for: .identity), 0)
        XCTAssertEqual(forward.xOffset(for: .didDisappear), -14)
        XCTAssertEqual(forward.scale(for: .willAppear), 0.95)
        XCTAssertEqual(forward.scale(for: .identity), 1.0)
        XCTAssertEqual(forward.scale(for: .didDisappear), 0.95)
        XCTAssertEqual(forward.blurRadius(for: .willAppear), 3.5)
        XCTAssertEqual(forward.blurRadius(for: .identity), 0.0)
        XCTAssertEqual(forward.blurRadius(for: .didDisappear), 3.5)
        XCTAssertEqual(forward.opacity(for: .willAppear), 0.0)
        XCTAssertEqual(forward.opacity(for: .identity), 1.0)
        XCTAssertEqual(forward.opacity(for: .didDisappear), 0.0)

        let backward = DirectionalPageTransition(direction: -1, travel: 14, reduceMotion: false)
        XCTAssertEqual(backward.xOffset(for: .willAppear), -14)
        XCTAssertEqual(backward.xOffset(for: .identity), 0)
        XCTAssertEqual(backward.xOffset(for: .didDisappear), 14)
    }

    func testDirectionalPageTransitionRespectsReduceMotion() {
        let reduced = DirectionalPageTransition(direction: 1, travel: 14, reduceMotion: true)
        XCTAssertEqual(reduced.xOffset(for: .willAppear), 0)
        XCTAssertEqual(reduced.xOffset(for: .didDisappear), 0)
        XCTAssertEqual(reduced.scale(for: .willAppear), 1.0)
        XCTAssertEqual(reduced.scale(for: .didDisappear), 1.0)
        XCTAssertEqual(reduced.blurRadius(for: .willAppear), 0.0)
        XCTAssertEqual(reduced.blurRadius(for: .didDisappear), 0.0)
        XCTAssertEqual(reduced.opacity(for: .willAppear), 0.0)
        XCTAssertEqual(reduced.opacity(for: .identity), 1.0)
        XCTAssertEqual(reduced.opacity(for: .didDisappear), 0.0)
    }

    func testClickableRectExcludesTransparentMarginDuringPreExpandedMorph() {
        let inset = PopupMetrics.popupShadowInset
        let bounds = NSRect(x: 0, y: 0, width: 420, height: 100)

        // Right-anchored shrink: visible content (260 pt) sits at x = 160...420.
        let rightClickable = PopupPanel.ContentView.clickableRect(
            in: bounds,
            contentWidth: 260,
            horizontalAnchor: .right
        )
        XCTAssertEqual(rightClickable.minX, 160 + inset, accuracy: 0.01)
        XCTAssertEqual(rightClickable.maxX, 420 - inset, accuracy: 0.01)
        XCTAssertFalse(PopupPanel.ContentView.isInsideClickableRegion(
            point: NSPoint(x: 100, y: 50),
            bounds: bounds,
            contentWidth: 260,
            horizontalAnchor: .right
        ))
        XCTAssertTrue(PopupPanel.ContentView.isInsideClickableRegion(
            point: NSPoint(x: 300, y: 50),
            bounds: bounds,
            contentWidth: 260,
            horizontalAnchor: .right
        ))

        // Center-anchored shrink: visible content (260 pt) sits at x = 80...340.
        let centerClickable = PopupPanel.ContentView.clickableRect(
            in: bounds,
            contentWidth: 260,
            horizontalAnchor: .center
        )
        XCTAssertEqual(centerClickable.minX, 80 + inset, accuracy: 0.01)
        XCTAssertEqual(centerClickable.maxX, 340 - inset, accuracy: 0.01)
        XCTAssertFalse(PopupPanel.ContentView.isInsideClickableRegion(
            point: NSPoint(x: 50, y: 50),
            bounds: bounds,
            contentWidth: 260,
            horizontalAnchor: .center
        ))
        XCTAssertTrue(PopupPanel.ContentView.isInsideClickableRegion(
            point: NSPoint(x: 210, y: 50),
            bounds: bounds,
            contentWidth: 260,
            horizontalAnchor: .center
        ))
        XCTAssertFalse(PopupPanel.ContentView.isInsideClickableRegion(
            point: NSPoint(x: 370, y: 50),
            bounds: bounds,
            contentWidth: 260,
            horizontalAnchor: .center
        ))

        // SubBarPanel mirrors the exact same hit-test geometry.
        XCTAssertEqual(
            SubBarPanel.ContentView.clickableRect(in: bounds, contentWidth: 260, horizontalAnchor: .right),
            rightClickable
        )
    }

    func testHorizontalAnchorSwiftUIAlignmentMapping() {
        XCTAssertEqual(PopupPanel.HorizontalAnchor.left.swiftUIAlignment, .leading)
        XCTAssertEqual(PopupPanel.HorizontalAnchor.right.swiftUIAlignment, .trailing)
        XCTAssertEqual(PopupPanel.HorizontalAnchor.center.swiftUIAlignment, .center)
        XCTAssertEqual(PopupPanel.HorizontalAnchor.none.swiftUIAlignment, .center)
    }

    func testSubBarPanelMorphHoldsExpandedWidthThenSettlesPreservingRightAnchor() async {
        final class VisibleSubBarPanel: SubBarPanel {
            override var isVisible: Bool { true }
        }

        let panel = VisibleSubBarPanel()
        let contentView = SubBarPanel.ContentView(rootView: AnyView(EmptyView()))
        panel.contentView = contentView
        panel.setFrame(NSRect(x: 100, y: 200, width: 420, height: 90), display: false)

        let controller = SubBarPanelController(panel: panel)
        controller.pageMorphSettleDelayNanoseconds = 40_000_000
        controller.reduceMotionProvider = { false }

        // Shrink from 420 -> 260 anchored right: panel stays 420 while activeContentWidth tracks 260.
        controller.prepareForPagination(anchor: .right)
        controller.resizePanel(to: CGSize(width: 260, height: 90))

        XCTAssertEqual(panel.frame.width, 420, accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxX, 520, accuracy: 0.5)
        XCTAssertEqual(contentView.activeContentWidth, 260)
        XCTAssertEqual(contentView.activeHorizontalAnchor, .right)

        // Wait for settle: panel shrinks to 260 with maxX pinned at 520 and activeContentWidth cleared.
        try? await Task.sleep(nanoseconds: 90_000_000)

        XCTAssertEqual(panel.frame.width, 260, accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxX, 520, accuracy: 0.5)
        XCTAssertNil(contentView.activeContentWidth)
    }

    func testSubBarPanelMorphSettleIsCancelledOnInterruption() async {
        final class VisibleSubBarPanel: SubBarPanel {
            override var isVisible: Bool { true }
        }

        let panel = VisibleSubBarPanel()
        let contentView = SubBarPanel.ContentView(rootView: AnyView(EmptyView()))
        panel.contentView = contentView
        panel.setFrame(NSRect(x: 100, y: 200, width: 420, height: 90), display: false)

        let controller = SubBarPanelController(panel: panel)
        controller.pageMorphSettleDelayNanoseconds = 80_000_000
        controller.reduceMotionProvider = { false }

        // First step shrinks to 260.
        controller.prepareForPagination(anchor: .center)
        controller.resizePanel(to: CGSize(width: 260, height: 90))
        XCTAssertEqual(panel.frame.width, 420, accuracy: 0.5)

        // Interrupt mid-flight with a wider page (500): pre-expands immediately to 500.
        try? await Task.sleep(nanoseconds: 25_000_000)
        controller.prepareForPagination(anchor: .center)
        controller.resizePanel(to: CGSize(width: 500, height: 90))
        XCTAssertEqual(panel.frame.width, 500, accuracy: 0.5)
        XCTAssertEqual(contentView.activeContentWidth, 500)

        // After the original 80 ms window passes, the cancelled shrink must NOT have shrunk to 260.
        try? await Task.sleep(nanoseconds: 70_000_000)
        XCTAssertEqual(panel.frame.width, 500, accuracy: 0.5)

        // After the second settle finishes, activeContentWidth clears at 500.
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(panel.frame.width, 500, accuracy: 0.5)
        XCTAssertNil(contentView.activeContentWidth)
    }

    func testSubBarPanelMorphSkipsHoldUnderReduceMotion() {
        final class VisibleSubBarPanel: SubBarPanel {
            override var isVisible: Bool { true }
        }

        let panel = VisibleSubBarPanel()
        let contentView = SubBarPanel.ContentView(rootView: AnyView(EmptyView()))
        panel.contentView = contentView
        panel.setFrame(NSRect(x: 100, y: 200, width: 420, height: 90), display: false)

        let controller = SubBarPanelController(panel: panel)
        controller.reduceMotionProvider = { true }

        controller.prepareForPagination(anchor: .right)
        controller.resizePanel(to: CGSize(width: 260, height: 90))

        XCTAssertEqual(panel.frame.width, 260, accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxX, 520, accuracy: 0.5)
        XCTAssertNil(contentView.activeContentWidth)
    }

    func testSubBarPanelPreExpandsBeforeResizeWhenExpectedWidthProvided() async {
        final class VisibleSubBarPanel: SubBarPanel {
            override var isVisible: Bool { true }
        }

        let panel = VisibleSubBarPanel()
        let contentView = SubBarPanel.ContentView(rootView: AnyView(EmptyView()))
        panel.contentView = contentView
        panel.setFrame(NSRect(x: 220, y: 200, width: 300, height: 90), display: false)

        let controller = SubBarPanelController(panel: panel)
        controller.pageMorphSettleDelayNanoseconds = 40_000_000
        controller.reduceMotionProvider = { false }

        // Pre-expand from 300 -> 500 anchored right BEFORE resizePanel is called: maxX stays pinned at 520.
        controller.prepareForPagination(anchor: .right, expectedWidth: 500)
        XCTAssertEqual(panel.frame.width, 500, accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxX, 520, accuracy: 0.5)
        XCTAssertEqual(contentView.activeContentWidth, 300)
        XCTAssertEqual(contentView.activeHorizontalAnchor, .right)

        // When SwiftUI reports the actual target width (460), panel stays at 500 without shifting mid-spring.
        controller.resizePanel(to: CGSize(width: 460, height: 90))
        XCTAssertEqual(panel.frame.width, 500, accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxX, 520, accuracy: 0.5)
        XCTAssertEqual(contentView.activeContentWidth, 460)

        // After settle delay, panel trims invisibly to 460 with maxX still pinned at 520.
        try? await Task.sleep(nanoseconds: 90_000_000)
        XCTAssertEqual(panel.frame.width, 460, accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxX, 520, accuracy: 0.5)
        XCTAssertNil(contentView.activeContentWidth)
    }

    func testPagedStripLayoutPreservesIntrinsicTextButtonWidths() {
        @MainActor
        final class WidthRecorder {
            var widths: [String: CGFloat] = [:]
        }

        let labels = ["Copy", "Cut", "Paste"]
        let recorder = WidthRecorder()

        let view = PagedStripLayout(activePage: 0) {
            HStack(spacing: 0) {
                ForEach(labels, id: \.self) { label in
                    Text(label)
                        .font(.system(size: 15, weight: .regular))
                        .lineLimit(1)
                        .frame(maxWidth: 136)
                        .padding(.horizontal, 7)
                        .frame(minWidth: 39, minHeight: 33.5)
                        .background(
                            GeometryReader { proxy in
                                Color.clear.onAppear {
                                    MainActor.assumeIsolated {
                                        recorder.widths[label] = proxy.size.width
                                    }
                                }
                            }
                        )
                }
            }
            .id(0)
            .layoutValue(key: PagedStripLayout.PageIndexKey.self, value: 0)
        }

        let hosting = NSHostingView(rootView: view)
        let fit = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: fit)
        hosting.layoutSubtreeIfNeeded()

        guard let copyW = recorder.widths["Copy"],
              let cutW = recorder.widths["Cut"],
              let pasteW = recorder.widths["Paste"] else {
            XCTFail("Expected all three text button widths to be measured")
            return
        }
        // Each label must keep its own intrinsic width (Paste > Copy > Cut) rather than being equally divided.
        XCTAssertGreaterThan(pasteW, copyW)
        XCTAssertGreaterThan(copyW, cutW)
        XCTAssertEqual(fit.width, copyW + cutW + pasteW, accuracy: 1.0)
    }

    func testChevronStripLayoutIgnoresExitingChevronWidthDuringSwap() {
        let chevronWidth: CGFloat = 33.5
        // Simulate mid-transition on a 2-page bar where both left (entering) and right (exiting)
        // subviews coexist in the layout while only `hasLeft` is active.
        let view = ChevronStripLayout(hasLeft: true, hasRight: false, chevronWidth: chevronWidth) {
            Color.clear
                .frame(width: chevronWidth, height: 33.5)
                .layoutValue(key: ChevronStripLayout.SlotKey.self, value: .left)
            Color.clear
                .frame(width: chevronWidth, height: 33.5)
                .layoutValue(key: ChevronStripLayout.SlotKey.self, value: .right)
        }
        let hosting = NSHostingView(rootView: view)
        let fit = hosting.fittingSize
        // Width must stay strictly 1 * chevronWidth (no temporary 2x chevron blip).
        XCTAssertEqual(fit.width, chevronWidth, accuracy: 0.5)
    }

    func testSubBarPanelPrepareForPaginationReturnsPreExpandFlagAndPinsMaxX() {
        final class VisibleSubBarPanel: SubBarPanel {
            override var isVisible: Bool { true }
        }

        let panel = VisibleSubBarPanel()
        let contentView = SubBarPanel.ContentView(rootView: AnyView(EmptyView()))
        panel.contentView = contentView
        // Start with panel spanning x = 220...520 (width 300, maxX 520).
        panel.setFrame(NSRect(x: 220, y: 200, width: 300, height: 90), display: false)

        let controller = SubBarPanelController(panel: panel)
        controller.pageMorphSettleDelayNanoseconds = 40_000_000
        controller.reduceMotionProvider = { false }

        // Expanding 300 -> 420 anchored right pre-expands the panel and returns true with maxX pinned at 520.
        let didExpand = controller.prepareForPagination(anchor: .right, expectedWidth: 420)
        XCTAssertTrue(didExpand)
        XCTAssertEqual(panel.frame.width, 420, accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxX, 520, accuracy: 0.5)

        // Shrinking 420 -> 260 anchored right needs no resize and returns false with maxX still pinned at 520.
        let didShrinkExpand = controller.prepareForPagination(anchor: .right, expectedWidth: 260)
        XCTAssertFalse(didShrinkExpand)
        XCTAssertEqual(panel.frame.width, 420, accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxX, 520, accuracy: 0.5)
    }

    func testMainBarIslandLayoutIgnoresExitingContextualWidth() {
        let exiting = MainBarIslandLayout(showsContextual: false, contextualTrailing: false, spacing: 8) {
            Color.clear
                .frame(width: 78, height: 33.5)
                .layoutValue(key: MainBarIslandLayout.RoleKey.self, value: .contextual)
            Color.clear
                .frame(width: 190, height: 33.5)
                .layoutValue(key: MainBarIslandLayout.RoleKey.self, value: .standard)
        }
        let exitingHosting = NSHostingView(rootView: exiting)
        XCTAssertEqual(exitingHosting.fittingSize.width, 190, accuracy: 0.5)

        let active = MainBarIslandLayout(showsContextual: true, contextualTrailing: false, spacing: 8) {
            Color.clear
                .frame(width: 78, height: 33.5)
                .layoutValue(key: MainBarIslandLayout.RoleKey.self, value: .contextual)
            Color.clear
                .frame(width: 190, height: 33.5)
                .layoutValue(key: MainBarIslandLayout.RoleKey.self, value: .standard)
        }
        let activeHosting = NSHostingView(rootView: active)
        XCTAssertEqual(activeHosting.fittingSize.width, 276, accuracy: 0.5)
    }

    func testMaxAnchoredWidthCapsPreExpansionNearScreenEdges() {
        let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let padding = PopupMetrics.popupPadding

        // Near the left edge, right-anchored expansion cannot grow past frame.maxX - (minX + padding).
        let nearLeft = NSRect(x: 20, y: 200, width: 260, height: 90)
        XCTAssertEqual(
            PopupPanel.HorizontalAnchor.right.maxAnchoredWidth(for: nearLeft, in: screen),
            nearLeft.maxX - (screen.minX + padding),
            accuracy: 0.5
        )

        // Near the right edge, center-anchored expansion is bounded by 2x the tighter side headroom.
        let nearRight = NSRect(x: 720, y: 200, width: 240, height: 90)
        XCTAssertEqual(
            PopupPanel.HorizontalAnchor.center.maxAnchoredWidth(for: nearRight, in: screen),
            2 * ((screen.maxX - padding) - nearRight.midX),
            accuracy: 0.5
        )
    }

    func testSubBarPanelEqualWidthPreExpansionTrimsWithoutResizeCallback() async {
        final class VisibleSubBarPanel: SubBarPanel {
            override var isVisible: Bool { true }
        }

        let panel = VisibleSubBarPanel()
        let contentView = SubBarPanel.ContentView(rootView: AnyView(Color.clear.frame(width: 300, height: 90)))
        panel.contentView = contentView
        panel.setFrame(NSRect(x: 220, y: 200, width: 300, height: 90), display: false)

        let controller = SubBarPanelController(panel: panel)
        controller.pageMorphSettleDelayNanoseconds = 40_000_000
        controller.reduceMotionProvider = { false }

        // Pre-expand by the 64pt cushion without calling resizePanel (simulating an equal-width page turn).
        let didExpand = controller.prepareForPagination(anchor: .right, expectedWidth: 364)
        XCTAssertTrue(didExpand)
        XCTAssertEqual(panel.frame.width, 364, accuracy: 0.5)
        XCTAssertEqual(contentView.activeContentWidth, 300)

        // Settle timer must re-measure and trim the cushion so no invisible gutter catches clicks.
        try? await Task.sleep(nanoseconds: 90_000_000)
        XCTAssertEqual(panel.frame.width, 300, accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxX, 520, accuracy: 0.5)
        XCTAssertNil(contentView.activeContentWidth)
    }
}
