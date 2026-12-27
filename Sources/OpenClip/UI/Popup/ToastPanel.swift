// ToastPanel.swift
// OpenClip
//
// The non-key floating panel behind the description toast. Mirrors PopupPanel conventions:
// borderless, non-activating, popUpMenu level, never key, SwiftUI-drawn shadow.
import AppKit

@MainActor
public class ToastPanel: NSPanel {
    public init() {
        super.init(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.level = .popUpMenu
        // Match the main popup's eligibility for another application's fullscreen Space.
        self.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        self.backgroundColor = .clear
        self.isOpaque = false
        self.hasShadow = false
        // Defaults to passive pass-through. ToastPanelController enables pointer events
        // for interactive loading toasts (click to cancel), dismissible toasts (hover to hold),
        // and copyable toasts (click to copy).
        self.ignoresMouseEvents = true
        self.isMovable = false
        self.hidesOnDeactivate = false
        self.acceptsMouseMovedEvents = true
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    /// Glass theme windows use active glass appearance; other themes leave it to AppKit.
    @objc nonisolated public var hasKeyAppearance: Bool { PopupThemeModel.glassThemeForcesKeyAppearance }
}