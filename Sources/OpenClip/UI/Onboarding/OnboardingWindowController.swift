// OnboardingWindowController.swift
// OpenClip
//
// Manages the NSWindow controller lifecycle for presenting the first-launch onboarding window.
// Uses native macOS window styling (.titled, .fullSizeContentView, traffic lights).
import AppKit
import SwiftUI

@MainActor
public final class OnboardingWindowController: NSWindowController, NSWindowDelegate {

    /// Borderless / full-size content windows need to be key so text views and controls work.
    private final class KeyableWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    private var onCompleteHandler: (@MainActor () -> Void)?
    private var hasCompleted = false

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
        window.isRestorable = false
        window.center()

        self.init(window: window)
        window.delegate = self
        self.onCompleteHandler = onComplete

        let view = OnboardingView(
            onComplete: { [weak self] in
                self?.completeOnboarding()
            }
        )

        let hosting = NSHostingView(rootView: view)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentView = hosting
    }

    private func completeOnboarding() {
        guard !hasCompleted else { return }
        hasCompleted = true
        window?.close()
        let handler = onCompleteHandler
        onCompleteHandler = nil
        handler?()
    }

    // MARK: - NSWindowDelegate

    public func windowWillClose(_ notification: Notification) {
        guard !hasCompleted else { return }
        hasCompleted = true
        let handler = onCompleteHandler
        onCompleteHandler = nil
        handler?()
    }

    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        NSApp.activate()
        window?.makeKeyAndOrderFront(sender)
    }
}
