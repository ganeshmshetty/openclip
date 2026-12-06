// OnboardingWindowController.swift
// OpenClip
//
// Manages the NSWindow controller lifecycle for presenting the first-launch onboarding window.
// Uses native macOS window styling (.titled, .fullSizeContentView, traffic lights).
import AppKit
import SwiftUI

@MainActor
public final class OnboardingWindowController: NSWindowController {

    /// Borderless / full-size content windows need to be key so text views and controls work.
    private final class KeyableWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    public convenience init(onComplete: @escaping @MainActor () -> Void) {
        let window = KeyableWindow(
            contentRect: NSRect(x: 0, y: 0, width: 470, height: 435),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "Welcome to OpenClip")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        // Translucent like the Settings window: the SwiftUI root supplies the frosted surface.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.center()

        self.init(window: window)

        let view = OnboardingView(
            onComplete: {
                window.close()
                onComplete()
            },
            onResize: { size in
                let current = window.frame
                let newOrigin = NSPoint(
                    x: current.midX - size.width / 2,
                    y: current.midY - size.height / 2
                )
                let targetFrame = NSRect(origin: newOrigin, size: size)
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.28
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    window.animator().setFrame(targetFrame, display: true)
                }
            }
        )

        let hosting = NSHostingView(rootView: view)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentView = hosting
    }

    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        NSApp.activate()
        window?.makeKeyAndOrderFront(sender)
    }
}
