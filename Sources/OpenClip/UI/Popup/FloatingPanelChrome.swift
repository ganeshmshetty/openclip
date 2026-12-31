// FloatingPanelChrome.swift
// OpenClip
//
// Shared configuration, hit-test-isolated shadow-inset hosting view, horizontal anchor clamping,
// screen lookup/clamping, and Space-membership recovery for floating non-activating NSPanels.
import AppKit
import SwiftUI
import Core

@MainActor
public struct FloatingPanelConfig {
    public static let defaultStyleMask: NSWindow.StyleMask = [.nonactivatingPanel, .borderless, .fullSizeContentView]
    /// Explicitly eligible to join another app's fullscreen Space (macOS 13+).
    public static let allSpacesBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle
    ]

    public var styleMask: NSWindow.StyleMask
    public var level: NSWindow.Level
    public var collectionBehavior: NSWindow.CollectionBehavior
    public var ignoresMouseEvents: Bool
    public var acceptsMouseMovedEvents: Bool
    public var isMovable: Bool
    public var hidesOnDeactivate: Bool?
    public var hasShadow: Bool?
    public var isReleasedWhenClosed: Bool?

    public init(
        styleMask: NSWindow.StyleMask = Self.defaultStyleMask,
        level: NSWindow.Level = .popUpMenu,
        collectionBehavior: NSWindow.CollectionBehavior = Self.allSpacesBehavior,
        ignoresMouseEvents: Bool = false,
        acceptsMouseMovedEvents: Bool = true,
        isMovable: Bool = false,
        hidesOnDeactivate: Bool? = false,
        hasShadow: Bool? = false,
        isReleasedWhenClosed: Bool? = nil
    ) {
        self.styleMask = styleMask
        self.level = level
        self.collectionBehavior = collectionBehavior
        self.ignoresMouseEvents = ignoresMouseEvents
        self.acceptsMouseMovedEvents = acceptsMouseMovedEvents
        self.isMovable = isMovable
        self.hidesOnDeactivate = hidesOnDeactivate
        self.hasShadow = hasShadow
        self.isReleasedWhenClosed = isReleasedWhenClosed
    }
}

@MainActor
public enum FloatingPanelChrome {
    public static func configure(_ panel: NSPanel, config: FloatingPanelConfig) {
        if panel.styleMask != config.styleMask {
            panel.styleMask = config.styleMask
        }
        panel.level = config.level
        panel.collectionBehavior = config.collectionBehavior
        panel.backgroundColor = .clear
        panel.isOpaque = false
        if let hasShadow = config.hasShadow {
            panel.hasShadow = hasShadow
        }
        panel.ignoresMouseEvents = config.ignoresMouseEvents
        panel.acceptsMouseMovedEvents = config.acceptsMouseMovedEvents
        panel.isMovable = config.isMovable
        if let hidesOnDeactivate = config.hidesOnDeactivate {
            panel.hidesOnDeactivate = hidesOnDeactivate
        }
        if let isReleasedWhenClosed = config.isReleasedWhenClosed {
            panel.isReleasedWhenClosed = isReleasedWhenClosed
        }
    }
}

public enum FloatingPanelHorizontalAnchor: Sendable {
    case none
    case center
    case left
    case right
}

public enum HorizontalAnchorClamper {
    public static func clampedWidth(
        _ proposedWidth: CGFloat,
        screenFrame: NSRect?,
        padding: CGFloat = PopupMetrics.popupPadding
    ) -> CGFloat {
        guard let screenFrame else { return proposedWidth }
        let maxWidth = max(0, screenFrame.width - padding * 2)
        return min(proposedWidth, maxWidth)
    }

    public static func horizontalOrigin(
        width: CGFloat,
        currentFrame: NSRect,
        proposedMinX: CGFloat,
        anchor: FloatingPanelHorizontalAnchor,
        screenFrame: NSRect?,
        padding: CGFloat = PopupMetrics.popupPadding
    ) -> CGFloat {
        guard currentFrame.width > 0, anchor != .none, width != currentFrame.width else {
            return proposedMinX
        }
        let unconstrainedX: CGFloat
        switch anchor {
        case .none:
            unconstrainedX = proposedMinX
        case .center:
            unconstrainedX = currentFrame.midX - width / 2
        case .left:
            unconstrainedX = currentFrame.minX
        case .right:
            unconstrainedX = currentFrame.maxX - width
        }
        guard let screenFrame else { return unconstrainedX }
        let minX = screenFrame.minX + padding
        let maxX = screenFrame.maxX - width - padding
        if maxX >= minX {
            return max(minX, min(unconstrainedX, maxX))
        }
        return minX
    }
}

/// Root hosting view that excludes the transparent shadow ring from hit-testing and keeps hover
/// tracking active while OpenClip is inactive over another app's fullscreen Space.
public final class ShadowInsetHostingView<Content: View>: NSHostingView<Content> {
    private var trackingAreaRef: NSTrackingArea?
    weak var widthMorph: FloatingBarMorph?

    /// Event monitors and `.onHover` do not fire over another app's fullscreen Space; the controller
    /// recomputes from the live pointer because relayouts emit spurious exit events.
    var onMouseMoved: (() -> Void)?

    public nonisolated static func isInsideClickableRegion(point: NSPoint, bounds: NSRect) -> Bool {
        bounds.insetBy(dx: PopupMetrics.popupShadowInset, dy: PopupMetrics.popupShadowInset).contains(point)
    }

    func clickableRect() -> NSRect {
        widthMorph?.clickableRect(in: bounds)
            ?? bounds.insetBy(dx: PopupMetrics.popupShadowInset, dy: PopupMetrics.popupShadowInset)
    }

    public nonisolated override func isMousePoint(_ point: NSPoint, in rect: NSRect) -> Bool {
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated {
            self.clickableRect().contains(point)
        }
    }

    /// Accessibility hit-testing runs on a helper thread, so returning nil off-main keeps the
    /// overlay out of the AX tree instead of trapping on the main actor.
    public nonisolated override func hitTest(_ point: NSPoint) -> NSView? {
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated { self.hitTestOnMainThread(point) }
    }

    private func hitTestOnMainThread(_ point: NSPoint) -> NSView? {
        guard clickableRect().contains(point) else {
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
        // Leave the underlying app's cursor (e.g. I-beam) alone over the transparent shadow ring.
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
        clickableRect().contains(convert(event.locationInWindow, from: nil))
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
        let clickable = clickableRect()
        if !clickable.isEmpty {
            addCursorRect(clickable, cursor: .arrow)
        }
    }
}

@MainActor
public enum ScreenGeometry {
    public static let fallbackVisibleFrame = NSRect(x: 0, y: 0, width: 800, height: 600)

    public static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
    }

    public static func screen(containingOrIntersecting rect: CGRect) -> NSScreen? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.first { $0.frame.contains(center) }
            ?? NSScreen.screens.first { $0.frame.contains(rect.origin) || $0.frame.intersects(rect) }
            ?? NSScreen.main
    }

    public static func visibleFrame(for screen: NSScreen?) -> NSRect {
        screen?.visibleFrame ?? fallbackVisibleFrame
    }

    public nonisolated static func clampedOrigin(
        for origin: CGPoint,
        size: CGSize,
        on bounds: CGRect,
        padding: CGFloat = 0
    ) -> CGPoint {
        let insetBounds = padding > 0 ? bounds.insetBy(dx: padding, dy: padding) : bounds
        return CGPoint(
            x: min(max(origin.x, insetBounds.minX), max(insetBounds.minX, insetBounds.maxX - size.width)),
            y: min(max(origin.y, insetBounds.minY), max(insetBounds.minY, insetBounds.maxY - size.height))
        )
    }
}

/// Replaces a reused floating panel when stale Space membership leaves it hidden or off-Space,
/// bounded to `maxAttempts` per presentation and guarded against late checks from earlier shows.
@MainActor
public final class PanelSpaceRecovery<Panel: NSPanel> {
    public private(set) var presentationID: UUID?
    private let label: String
    private let maxAttempts: Int
    private let delay: Duration
    private var attemptCount = 0
    private var visibilityCheckTask: Task<Void, Never>?

    public init(label: String, maxAttempts: Int = 1, delay: Duration = .milliseconds(150)) {
        self.label = label
        self.maxAttempts = maxAttempts
        self.delay = delay
    }

    public func beginPresentation() -> UUID {
        visibilityCheckTask?.cancel()
        visibilityCheckTask = nil
        attemptCount = 0
        let id = UUID()
        presentationID = id
        return id
    }

    @discardableResult
    public func ensurePresentation() -> UUID {
        presentationID ?? beginPresentation()
    }

    public func reset() {
        visibilityCheckTask?.cancel()
        visibilityCheckTask = nil
        presentationID = nil
        attemptCount = 0
    }

    public func scheduleCheck(for id: UUID, perform: @escaping @MainActor (UUID) -> Void) {
        guard presentationID == id, NSClassFromString("XCTestCase") == nil else { return }
        visibilityCheckTask?.cancel()
        let delay = self.delay
        visibilityCheckTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) }
            catch { return }
            guard let self, self.presentationID == id else { return }
            perform(id)
        }
    }

    @discardableResult
    public func recoverIfNeeded(
        for id: UUID,
        currentPanel: Panel,
        isShowing: Bool,
        makePanel: () -> Panel,
        prepareReplacement: (Panel, Panel) -> Void = { _, _ in },
        assignPanel: (Panel) -> Void,
        orderFront: (Panel) -> Void = { $0.orderFrontRegardless() }
    ) -> Bool {
        guard presentationID == id,
              isShowing,
              attemptCount < maxAttempts,
              !currentPanel.isKeyWindow,
              !currentPanel.isVisible || !currentPanel.isOnActiveSpace else {
            return false
        }
        attemptCount += 1
        Log.presentation.notice("Recovering \(self.label, privacy: .public) window visible=\(currentPanel.isVisible, privacy: .public) activeSpace=\(currentPanel.isOnActiveSpace, privacy: .public)")
        let frame = currentPanel.frame
        let content = currentPanel.contentView
        let replacement = makePanel()
        replacement.appearance = currentPanel.appearance
        prepareReplacement(currentPanel, replacement)
        currentPanel.orderOut(nil)
        currentPanel.contentView = nil
        assignPanel(replacement)
        replacement.contentView = content
        replacement.setFrame(frame, display: false)
        orderFront(replacement)
        return true
    }
}
