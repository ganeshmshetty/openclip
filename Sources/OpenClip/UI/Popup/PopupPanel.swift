// PopupPanel.swift
// OpenClip
//
// Non-activating floating NSPanel for the popup bar. It stays non-key unless `allowsKey` is set
// (search palette or AI card), and re-anchors content-driven resizes so the popup stays under the cursor.
import AppKit
import SwiftUI
import Core

@MainActor
public class PopupPanel: NSPanel {
    /// Lets the panel become key/main (search palette and AI card modes).
    public var allowsKey: Bool = false
    /// Search mode with results above the field: keep the bottom edge fixed and grow upward.
    public var pinBottomEdgeOnResize: Bool = false
    /// One-shot: releases the bottom pin after the palette's first growth, so later shrinking keeps the search field's top edge fixed.
    public var releasesBottomPinAfterGrowth: Bool = false
    /// Height cap applied in `setFrame`; the controller raises it for the result card and palette.
    public var heightCap: CGFloat = PopupMetrics.popupMaxHeight
    public enum HorizontalAnchor: Sendable {
        case none
        case center
        case left
        case right

        public var swiftUIAlignment: Alignment {
            switch self {
            case .left: return .leading
            case .right: return .trailing
            case .center, .none: return .center
            }
        }

        /// Maximum panel width reachable from `frame` without pushing the anchored edge into the screen boundary.
        public func maxAnchoredWidth(for frame: NSRect, in screenFrame: NSRect?) -> CGFloat {
            guard let screenFrame else { return .greatestFiniteMagnitude }
            let padding = PopupMetrics.popupPadding
            switch self {
            case .right:
                return max(frame.width, frame.maxX - (screenFrame.minX + padding))
            case .left:
                return max(frame.width, (screenFrame.maxX - padding) - frame.minX)
            case .center:
                let leftRoom = frame.midX - (screenFrame.minX + padding)
                let rightRoom = (screenFrame.maxX - padding) - frame.midX
                return max(frame.width, 2 * max(0, min(leftRoom, rightRoom)))
            case .none:
                return frame.width
            }
        }
    }

    /// Controls how horizontal width changes anchor the window:
    /// - `.none`: preserve requested origin.x
    /// - `.center`: preserve frame.midX (re-center)
    /// - `.left`: preserve frame.minX (grow/shrink from right)
    /// - `.right`: preserve frame.maxX (grow/shrink from left, chevrons stay under cursor)
    public var horizontalAnchor: HorizontalAnchor = .none {
        didSet {
            if horizontalAnchor != .center {
                anchoredCenterX = nil
            } else if oldValue != .center, frame.width > 0 {
                anchoredCenterX = frame.midX
            }
        }
    }
    private var anchoredCenterX: CGFloat?

    /// Backwards-compatible property for `.center` anchoring.
    public var recenterXOnResize: Bool {
        get { horizontalAnchor == .center }
        set { horizontalAnchor = newValue ? .center : .none }
    }

    /// True during a user drag. Hover tracking must not toggle `ignoresMouseEvents` now, or the panel could be stranded under the pointer.
    public private(set) var isUserDragging = false

    public init() {
        super.init(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.level = .popUpMenu
        // Explicitly eligible to join another app's fullscreen Space (macOS 13+).
        self.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        self.backgroundColor = .clear
        self.isOpaque = false
        self.hasShadow = false   // SwiftUI draws its own shadow; panel shadow causes double artifacts
        self.acceptsMouseMovedEvents = true
        self.isMovable = true    // borderless; SwiftUI header gestures move the panel
    }

    /// The move is driven by `PopupWindowController.handleCardDrag`, since `NSHostingView` swallows
    /// `mouseDown` and AppKit's `performDrag` is unreachable. A user-placed panel turns off re-centering until `hide()`.
    public func prepareForUserDrag() {
        horizontalAnchor = .none
        anchoredCenterX = nil
        isUserDragging = true
    }

    public func endUserDrag() {
        isUserDragging = false
    }

    override public var canBecomeKey: Bool { allowsKey }
    override public var canBecomeMain: Bool { allowsKey }

    /// Root view. The transparent shadow ring is excluded from hit-testing so clicks there reach the window beneath.
    public final class ContentView: NSHostingView<PopupView> {
        private var trackingAreaRef: NSTrackingArea?

        /// Visible content width (including shadow insets) while the panel is pre-expanded for pagination.
        /// Nil when the panel frame already matches the visible content width.
        public var activeContentWidth: CGFloat?
        public var activeHorizontalAnchor: PopupPanel.HorizontalAnchor = .none

        /// Hover tracking for when OpenClip is inactive (e.g. over another app's fullscreen Space): event
        /// monitors and `.onHover` do not fire there. The controller recomputes from the live pointer,
        /// since relayouts emit spurious exits.
        var onMouseMoved: (() -> Void)?

        /// Measures the SwiftUI view's intrinsic size without leaving `NSHostingView` auto-sizing
        /// constraints active on the panel (which otherwise hijack `panel.setFrame` mid-animation).
        public func measuredFittingSize() -> CGSize {
            let previous = sizingOptions
            sizingOptions = [.intrinsicContentSize]
            invalidateIntrinsicContentSize()
            let size = fittingSize
            sizingOptions = previous
            return size
        }

        /// Interactive rect inside `bounds`, excluding the shadow ring and any transparent pre-expansion margin.
        public nonisolated static func clickableRect(
            in bounds: NSRect,
            contentWidth: CGFloat? = nil,
            horizontalAnchor: PopupPanel.HorizontalAnchor = .none
        ) -> NSRect {
            let inset = PopupMetrics.popupShadowInset
            guard let contentWidth, contentWidth > 0, contentWidth < bounds.width - 0.5 else {
                return bounds.insetBy(dx: inset, dy: inset)
            }
            let clampedWidth = min(contentWidth, bounds.width)
            let originX: CGFloat
            switch horizontalAnchor {
            case .right:
                originX = bounds.maxX - clampedWidth
            case .left:
                originX = bounds.minX
            case .center, .none:
                originX = bounds.minX + (bounds.width - clampedWidth) / 2
            }
            let contentRect = NSRect(x: originX, y: bounds.minY, width: clampedWidth, height: bounds.height)
            return contentRect.insetBy(dx: inset, dy: inset)
        }

        /// Only the area inside the shadow ring belongs to the popup. Pure, so it is unit-testable.
        public nonisolated static func isInsideClickableRegion(
            point: NSPoint,
            bounds: NSRect,
            contentWidth: CGFloat? = nil,
            horizontalAnchor: PopupPanel.HorizontalAnchor = .none
        ) -> Bool {
            clickableRect(in: bounds, contentWidth: contentWidth, horizontalAnchor: horizontalAnchor).contains(point)
        }

        public func isInsideClickableRegion(point: NSPoint) -> Bool {
            Self.isInsideClickableRegion(
                point: point,
                bounds: bounds,
                contentWidth: activeContentWidth,
                horizontalAnchor: activeHorizontalAnchor
            )
        }

        public nonisolated override func isMousePoint(_ point: NSPoint, in rect: NSRect) -> Bool {
            guard Thread.isMainThread else { return false }
            return MainActor.assumeIsolated {
                self.isInsideClickableRegion(point: point)
            }
        }

        /// Accessibility hit-testing resolves elements on a helper thread, so this override must not
        /// assert the main actor: a background caller gets no view, which keeps the overlay out of the
        /// AX tree instead of trapping.
        public nonisolated override func hitTest(_ point: NSPoint) -> NSView? {
            guard Thread.isMainThread else { return nil }
            return MainActor.assumeIsolated { self.hitTestOnMainThread(point) }
        }

        private func hitTestOnMainThread(_ point: NSPoint) -> NSView? {
            guard isInsideClickableRegion(point: point) else {
                return nil
            }
            return super.hitTest(point)
        }

        public override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = trackingAreaRef {
                removeTrackingArea(existing)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.cursorUpdate, .activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            self.trackingAreaRef = area
        }

        public override func cursorUpdate(with event: NSEvent) {
            // The tracking area spans the shadow ring; only the card owns the arrow. Leaving the
            // cursor alone over the ring keeps the app's I-beam while selecting.
            guard isOverCard(event) else { return }
            NSCursor.arrow.set()
        }

        public override func mouseEntered(with event: NSEvent) {
            super.mouseEntered(with: event)
            if isOverCard(event) {
                NSCursor.arrow.set()
            }
            onMouseMoved?()
        }

        private func isOverCard(_ event: NSEvent) -> Bool {
            isInsideClickableRegion(point: convert(event.locationInWindow, from: nil))
        }

        public override func mouseMoved(with event: NSEvent) {
            super.mouseMoved(with: event)
            onMouseMoved?()
        }

        public override func mouseExited(with event: NSEvent) {
            super.mouseExited(with: event)
            onMouseMoved?()
        }

        public override func resetCursorRects() {
            super.resetCursorRects()
            let clickable = Self.clickableRect(
                in: bounds,
                contentWidth: activeContentWidth,
                horizontalAnchor: activeHorizontalAnchor
            )
            if !clickable.isEmpty {
                addCursorRect(clickable, cursor: .arrow)
            }
        }
    }

    /// SwiftUI resizes the panel top-anchored with no callback, so every resize is clamped and its
    /// anchored edge re-pinned here. Origin-only moves and the first placement pass through.
    override public func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var clamped = frameRect
        let heightWasClamped = clamped.size.height > heightCap
        let activeScreenFrame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        if let screenFrame = activeScreenFrame {
            let maxWidth = max(0, screenFrame.width - PopupMetrics.popupPadding * 2)
            clamped.size.width = min(clamped.size.width, maxWidth)
        }
        clamped.size.height = min(clamped.size.height, heightCap)

        // Keep the requested top edge (maxY) when height clamping changed the height.
        if clamped.height != frameRect.height, !pinBottomEdgeOnResize {
            clamped.origin.y = frameRect.maxY - clamped.height
        }

        if self.frame.width > 0, horizontalAnchor != .none, clamped.width != self.frame.width {
            let unconstrainedX: CGFloat
            switch horizontalAnchor {
            case .none:
                unconstrainedX = clamped.origin.x
            case .center:
                let centerX = anchoredCenterX ?? self.frame.midX
                anchoredCenterX = centerX
                unconstrainedX = centerX - clamped.width / 2
            case .left:
                unconstrainedX = self.frame.minX
            case .right:
                unconstrainedX = self.frame.maxX - clamped.width
            }

            if let screenFrame = activeScreenFrame {
                let padding = PopupMetrics.popupPadding
                let minX = screenFrame.minX + padding
                let maxX = screenFrame.maxX - clamped.width - padding
                if maxX >= minX {
                    clamped.origin.x = max(minX, min(unconstrainedX, maxX))
                } else {
                    clamped.origin.x = minX
                }
            } else {
                clamped.origin.x = unconstrainedX
            }
        }

        // Re-anchor after a size change or height clamp; otherwise the clamped delta leaks into the origin and the pinned edge drifts.
        let sizeChangedOrClamped = frame.height > 0 && horizontalAnchor != .none
            && (clamped.height != frame.height || heightWasClamped)
        if sizeChangedOrClamped {
            if pinBottomEdgeOnResize {
                clamped.origin.y = frame.origin.y
                if releasesBottomPinAfterGrowth, clamped.height > frame.height {
                    pinBottomEdgeOnResize = false
                    releasesBottomPinAfterGrowth = false
                }
            } else {
                clamped.origin.y = frame.maxY - clamped.height
            }
        }

        super.setFrame(clamped, display: flag)
    }
}
