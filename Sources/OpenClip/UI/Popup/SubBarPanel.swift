// SubBarPanel.swift
// OpenClip
//
// Defines a floating NSPanel subclass configured for the horizontal group sub-bar.
// Non-activating, borderless, popUpMenu level, never key, with mouse events enabled.
import AppKit
import SwiftUI
import Core

@MainActor
public class SubBarPanel: NSPanel {
    /// Controls how horizontal width changes anchor the sub-bar window (e.g. .right for pagination).
    public var horizontalAnchor: PopupPanel.HorizontalAnchor = .none {
        didSet {
            if horizontalAnchor != .center {
                anchoredCenterX = nil
            } else if oldValue != .center, frame.width > 0 {
                anchoredCenterX = frame.midX
            }
        }
    }
    private var anchoredCenterX: CGFloat?

    public init() {
        super.init(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.level = .popUpMenu
        // Match the popup and toast: eligible for another application's fullscreen Space.
        self.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        self.backgroundColor = .clear
        self.isOpaque = false
        self.hasShadow = false
        self.ignoresMouseEvents = false
        self.acceptsMouseMovedEvents = true
        self.isMovable = false
        self.hidesOnDeactivate = false
    }

    override public func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var clamped = frameRect
        let activeScreenFrame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        if let screenFrame = activeScreenFrame {
            let maxWidth = max(0, screenFrame.width - PopupMetrics.popupPadding * 2)
            clamped.size.width = min(clamped.size.width, maxWidth)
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

        super.setFrame(clamped, display: flag)
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    /// Root content view of the sub-bar panel. Excludes the shadow inset ring from mouse clicks.
    public final class ContentView: NSHostingView<AnyView> {
        private var trackingAreaRef: NSTrackingArea?

        /// Visible content width (including shadow insets) while the panel is pre-expanded for pagination.
        /// Nil when the panel frame already matches the visible content width.
        public var activeContentWidth: CGFloat?
        public var activeHorizontalAnchor: PopupPanel.HorizontalAnchor = .none

        /// See `PopupPanel.ContentView.onMouseMoved`: an `.activeAlways` tracking area is the only
        /// source of hover events while the app is inactive over another app's fullscreen Space.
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

        public nonisolated static func clickableRect(
            in bounds: NSRect,
            contentWidth: CGFloat? = nil,
            horizontalAnchor: PopupPanel.HorizontalAnchor = .none
        ) -> NSRect {
            PopupPanel.ContentView.clickableRect(
                in: bounds,
                contentWidth: contentWidth,
                horizontalAnchor: horizontalAnchor
            )
        }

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

        public override func isMousePoint(_ point: NSPoint, in rect: NSRect) -> Bool {
            isInsideClickableRegion(point: point)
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
}
