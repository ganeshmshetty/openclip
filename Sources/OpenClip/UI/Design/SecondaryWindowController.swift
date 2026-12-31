// SecondaryWindowController.swift
// OpenClip
//
// Shared window controller for standalone secondary SwiftUI windows (Onboarding, Permission Recovery, Support).
import AppKit
import SwiftUI

@MainActor
public class SecondaryWindowController<Content: View>: NSWindowController, NSWindowDelegate {

    /// `NSWindow.canBecomeMain` is false until shown; full-size content windows should always accept key/main status.
    private final class KeyableWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    private let contentSize: NSSize
    private let usesActivationPolicy: Bool
    private var hasEnteredActivationPolicy = false
    private var hasResolved = false
    private var isHandlingWindowClose = false
    private var onCloseHandler: (@MainActor () -> Void)?

    public init(
        contentSize: NSSize,
        styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView],
        title: String,
        usesActivationPolicy: Bool = false,
        onClose: (@MainActor () -> Void)? = nil
    ) {
        self.contentSize = contentSize
        self.usesActivationPolicy = usesActivationPolicy
        self.onCloseHandler = onClose

        let window = KeyableWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        super.init(window: window)
        window.delegate = self
        window.center()
    }

    public convenience init(
        contentSize: NSSize,
        styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView],
        title: String,
        usesActivationPolicy: Bool = false,
        rootView: Content,
        onClose: (@MainActor () -> Void)? = nil
    ) {
        self.init(
            contentSize: contentSize,
            styleMask: styleMask,
            title: title,
            usesActivationPolicy: usesActivationPolicy,
            onClose: onClose
        )
        setContent(rootView)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func setContent(_ rootView: Content) {
        guard let window else { return }
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = []
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentViewController = hosting
        window.setContentSize(contentSize)
        window.center()
    }

    /// Closes the window once and runs `handler`, falling back to `onClose`.
    @discardableResult
    public func resolve(with handler: (@MainActor () -> Void)? = nil) -> Bool {
        guard !hasResolved else { return false }
        hasResolved = true
        let fallback = onCloseHandler
        onCloseHandler = nil
        closeWindowAndReleasePolicy()
        (handler ?? fallback)?()
        return true
    }

    /// Closes the window without invoking `onClose`.
    public func closeProgrammatically() {
        hasResolved = true
        onCloseHandler = nil
        closeWindowAndReleasePolicy()
    }

    // MARK: - NSWindowDelegate

    public func windowWillClose(_ notification: Notification) {
        isHandlingWindowClose = true
        defer { isHandlingWindowClose = false }
        leaveActivationPolicyIfNeeded()
        guard !hasResolved else { return }
        hasResolved = true
        let handler = onCloseHandler
        onCloseHandler = nil
        handler?()
    }

    public override func showWindow(_ sender: Any?) {
        if usesActivationPolicy && !hasEnteredActivationPolicy {
            hasEnteredActivationPolicy = true
            AppActivationPolicy.enter()
        }
        super.showWindow(sender)
        if !usesActivationPolicy {
            NSApp.activate()
        }
        window?.makeKeyAndOrderFront(sender)
    }

    private func closeWindowAndReleasePolicy() {
        if !isHandlingWindowClose {
            window?.close()
            close()
        }
        leaveActivationPolicyIfNeeded()
    }

    private func leaveActivationPolicyIfNeeded() {
        guard hasEnteredActivationPolicy else { return }
        hasEnteredActivationPolicy = false
        AppActivationPolicy.leave()
    }
}
