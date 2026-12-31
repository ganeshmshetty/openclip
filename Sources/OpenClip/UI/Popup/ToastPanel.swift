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
            styleMask: FloatingPanelConfig.defaultStyleMask,
            backing: .buffered,
            defer: false
        )
        // Defaults to passive pass-through. ToastPanelController enables pointer events
        // for interactive loading, dismissible, and copyable toasts.
        FloatingPanelChrome.configure(
            self,
            config: FloatingPanelConfig(ignoresMouseEvents: true)
        )
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
}