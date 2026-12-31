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
    public var horizontalAnchor: PopupPanel.HorizontalAnchor = .none

    public init() {
        super.init(
            contentRect: .zero,
            styleMask: FloatingPanelConfig.defaultStyleMask,
            backing: .buffered,
            defer: false
        )
        FloatingPanelChrome.configure(self, config: FloatingPanelConfig())
    }

    override public func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var clamped = frameRect
        let activeScreenFrame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        clamped.size.width = HorizontalAnchorClamper.clampedWidth(clamped.size.width, screenFrame: activeScreenFrame)
        clamped.origin.x = HorizontalAnchorClamper.horizontalOrigin(
            width: clamped.width,
            currentFrame: self.frame,
            proposedMinX: clamped.origin.x,
            anchor: horizontalAnchor,
            screenFrame: activeScreenFrame
        )
        super.setFrame(clamped, display: flag)
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    /// Root content view of the sub-bar panel. Excludes the shadow inset ring from mouse clicks.
    public typealias ContentView = ShadowInsetHostingView<AnyView>
}
