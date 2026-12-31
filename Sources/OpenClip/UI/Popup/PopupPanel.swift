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
    public typealias HorizontalAnchor = FloatingPanelHorizontalAnchor

    weak var widthMorph: FloatingBarMorph?
    private var fallbackHorizontalAnchor: HorizontalAnchor = .none

    /// Controls how horizontal width changes anchor the window:
    /// - `.none`: preserve requested origin.x
    /// - `.center`: preserve frame.midX (re-center)
    /// - `.left`: preserve frame.minX (grow/shrink from right)
    /// - `.right`: preserve frame.maxX (grow/shrink from left, chevrons stay under cursor)
    public var horizontalAnchor: HorizontalAnchor {
        get { widthMorph?.anchor ?? fallbackHorizontalAnchor }
        set {
            if let widthMorph {
                widthMorph.setAnchor(newValue)
            } else {
                fallbackHorizontalAnchor = newValue
            }
        }
    }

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
            styleMask: FloatingPanelConfig.defaultStyleMask,
            backing: .buffered,
            defer: false
        )
        FloatingPanelChrome.configure(
            self,
            config: FloatingPanelConfig(
                isMovable: true,
                hidesOnDeactivate: nil
            )
        )
    }

    /// The move is driven by `PopupWindowController.handleCardDrag`, since `NSHostingView` swallows
    /// `mouseDown` and AppKit's `performDrag` is unreachable. A user-placed panel turns off re-centering until `hide()`.
    public func prepareForUserDrag() {
        if let widthMorph {
            widthMorph.reset(anchor: .none)
        } else {
            fallbackHorizontalAnchor = .none
        }
        isUserDragging = true
    }

    public func endUserDrag() {
        isUserDragging = false
    }

    override public var canBecomeKey: Bool { allowsKey }
    override public var canBecomeMain: Bool { allowsKey }

    /// Root view. The transparent shadow ring is excluded from hit-testing so clicks there reach the window beneath.
    public typealias ContentView = ShadowInsetHostingView<PopupView>

    /// SwiftUI resizes the panel top-anchored with no callback, so every resize is clamped and its
    /// anchored edge re-pinned here. Origin-only moves and the first placement pass through.
    override public func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var clamped = frameRect
        let heightWasClamped = clamped.size.height > heightCap
        let activeScreenFrame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        clamped.size.height = min(clamped.size.height, heightCap)

        // Keep the requested top edge (maxY) when height clamping changed the height.
        if clamped.height != frameRect.height, !pinBottomEdgeOnResize {
            clamped.origin.y = frameRect.maxY - clamped.height
        }

        if let widthMorph {
            let horizontallyConstrained = widthMorph.constrainFrame(
                clamped,
                currentFrame: self.frame,
                screenFrame: activeScreenFrame
            )
            clamped.size.width = horizontallyConstrained.size.width
            clamped.origin.x = horizontallyConstrained.origin.x
        } else {
            clamped.size.width = HorizontalAnchorClamper.clampedWidth(clamped.size.width, screenFrame: activeScreenFrame)
            clamped.origin.x = HorizontalAnchorClamper.horizontalOrigin(
                width: clamped.width,
                currentFrame: self.frame,
                proposedMinX: clamped.origin.x,
                anchor: horizontalAnchor,
                screenFrame: activeScreenFrame
            )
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
