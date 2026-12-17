// OpenSelectionMonitor.swift
// OpenSelection
//
// Push-based selection monitor owning the macOS mouse/keyboard gesture pipeline:
// mouse down/drag/up/cancel, optional hold-to-trigger with two-stage stationarity,
// multi-click window-settle guard, window move/resize guard, drag-beam cue,
// foreign-overlay gating, keyboard selection debounce, and app-switch cancellation.
import AppKit
import ApplicationServices
import Foundation

/// An abstract source of selection-change intent signals (e.g. event taps, AX notifications, custom shortcuts).
@MainActor
public protocol SelectionTrigger: AnyObject {
    func start(onTrigger: @escaping @MainActor (SelectionTriggerSignal) -> Void)
    func stop()
}

/// A signal emitted by a `SelectionTrigger` indicating that a selection event occurred.
public struct SelectionTriggerSignal: Sendable {
    public let app: NSRunningApplication?
    public let isSelectAll: Bool
    public let cursor: CGPoint?
    public let trigger: TriggerSource?

    public init(
        app: NSRunningApplication? = nil,
        isSelectAll: Bool = false,
        cursor: CGPoint? = nil,
        trigger: TriggerSource? = nil
    ) {
        self.app = app
        self.isSelectAll = isSelectAll
        self.cursor = cursor
        self.trigger = trigger
    }
}

/// The user gesture that initiated a monitored selection read.
public enum SelectionGesture: Sendable, Equatable {
    case drag(from: CGPoint, to: CGPoint)
    case multiClick(at: CGPoint, clickCount: Int)
    case mouseHold(at: CGPoint)
    case keyboard(isSelectAll: Bool)
    case customTrigger(isSelectAll: Bool)
}

/// Rich selection outcome emitted by `OpenSelectionMonitor`.
public struct SelectionEvent: Sendable {
    public let response: SelectionReadResponse
    public let sourceApp: NSRunningApplication
    public let gesture: SelectionGesture
    public let anchor: CGPoint
    public let mouseDownPoint: CGPoint?
    public let cursor: CursorClass
    public let shouldPresent: Bool
    public let pressGeneration: UInt64

    public init(
        response: SelectionReadResponse,
        sourceApp: NSRunningApplication,
        gesture: SelectionGesture,
        anchor: CGPoint,
        mouseDownPoint: CGPoint? = nil,
        cursor: CursorClass = .unknown,
        shouldPresent: Bool = true,
        pressGeneration: UInt64 = 0
    ) {
        self.response = response
        self.sourceApp = sourceApp
        self.gesture = gesture
        self.anchor = anchor
        self.mouseDownPoint = mouseDownPoint
        self.cursor = cursor
        self.shouldPresent = shouldPresent
        self.pressGeneration = pressGeneration
    }
}

/// Host-injected policy, suppression, and probe hooks for `OpenSelectionMonitor`.
@MainActor
public struct SelectionMonitorHooks {
    /// Early gesture gate (e.g. global pause or modal suppression). `bundleID` is nil before
    /// the frontmost app is resolved so global gates can short-circuit without app queries.
    public var shouldProcessGesture: @MainActor (_ bundleID: String?) -> Bool

    /// Synchronous per-app policy resolution. Returning `nil` (or `.disabled == true`) suppresses
    /// the gesture completely before expensive probes run.
    public var resolvePolicy: @MainActor (_ app: AppIdentity) -> SelectionPolicy?

    /// Asynchronous policy refinement (e.g. browser website rules) run after debounce/settle.
    /// Returning `nil` (or `.disabled == true`) suppresses the read.
    public var resolveAsyncPolicy: @MainActor (_ app: NSRunningApplication, _ basePolicy: SelectionPolicy, _ gesture: SelectionGesture) async -> SelectionPolicy?

    /// Whether copy fallback may be attempted for `policy` and `gesture` (before overlay and
    /// pasteboard safety checks).
    public var allowCopyFallback: @MainActor (_ policy: SelectionPolicy, _ gesture: SelectionGesture) -> Bool

    /// Screen frames (Cocoa coordinates) owned by the host app (e.g. floating popups) that must
    /// never be AX hit-tested as window chrome or editable fields.
    public var ignoredWindowFrames: @MainActor () -> [CGRect]

    /// Duration in seconds before a stationary press fires `.mouseHold`, or `nil` / `<= 0` when disabled.
    public var holdDuration: @MainActor () -> TimeInterval?

    /// Whether `cocoaPoint` in `pid` lies on window chrome (titlebar/toolbar).
    public var isWindowChrome: @MainActor (_ cocoaPoint: CGPoint, _ pid: pid_t) async -> Bool

    /// Enables accessibility on apps requiring manual AX activation (e.g. Electron).
    public var enableAccessibility: @MainActor (_ app: NSRunningApplication?) -> Void

    /// Whether retrieved `axBounds` are local to `gesture`.
    public var admitsLocality: @MainActor (_ axBounds: CGRect?, _ gesture: SelectionGesture) -> Bool

    /// Whether `cocoaPoint` in `pid` is over an editable text surface.
    public var isEditableAtPoint: @MainActor (_ cocoaPoint: CGPoint, _ pid: pid_t) async -> Bool

    /// Whether the pasteboard is safe and readable for automatic copy fallback.
    public var canSnapshotPasteboard: @MainActor () -> Bool

    /// Whether a foreign overlay window sits above the target at `cocoaPoint`.
    public var isOverlayPresent: @MainActor (_ cocoaPoint: CGPoint) -> Bool

    /// Called right before `coordinator.retrieveResponse` starts for a gesture.
    public var onWillRetrieve: @MainActor (_ app: NSRunningApplication, _ policy: SelectionPolicy, _ gesture: SelectionGesture) -> Void

    /// Called when an in-flight gesture or press cycle is invalidated (new press, app switch, cancel).
    public var onGestureInvalidated: @MainActor () -> Void

    /// Called when a user interaction clears any cached selection (plain click, clearing key, blocked site).
    public var onSelectionCleared: @MainActor () -> Void

    /// Called for key-down events that are not selection triggers (allows hosts to invalidate caches on shortcuts).
    public var onNonTriggerKeyDown: @MainActor (_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) -> Void

    public init(
        shouldProcessGesture: @escaping @MainActor (_ bundleID: String?) -> Bool = { _ in true },
        resolvePolicy: @escaping @MainActor (_ app: AppIdentity) -> SelectionPolicy? = { _ in .default },
        resolveAsyncPolicy: @escaping @MainActor (_ app: NSRunningApplication, _ basePolicy: SelectionPolicy, _ gesture: SelectionGesture) async -> SelectionPolicy? = { _, policy, _ in policy },
        allowCopyFallback: @escaping @MainActor (_ policy: SelectionPolicy, _ gesture: SelectionGesture) -> Bool = { policy, _ in !policy.hotkeyOnly },
        ignoredWindowFrames: @escaping @MainActor () -> [CGRect] = { [] },
        holdDuration: @escaping @MainActor () -> TimeInterval? = { nil },
        isWindowChrome: @escaping @MainActor (_ cocoaPoint: CGPoint, _ pid: pid_t) async -> Bool = { point, pid in
            guard NSClassFromString("XCTestCase") == nil else { return false }
            let screenTop = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.maxY
                ?? NSScreen.screens.first?.frame.maxY ?? 0
            return await SelectionGestureTargetProbe.default.isWindowChrome(
                at: CGPoint(x: point.x, y: screenTop - point.y), pid: pid)
        },
        enableAccessibility: @escaping @MainActor (_ app: NSRunningApplication?) -> Void = { app in
            guard NSClassFromString("XCTestCase") == nil else { return }
            ElectronAccessibilityEnabler.shared.enableIfNeeded(for: app)
        },
        admitsLocality: @escaping @MainActor (_ axBounds: CGRect?, _ gesture: SelectionGesture) -> Bool = { axBounds, gesture in
            guard NSClassFromString("XCTestCase") == nil else { return true }
            let screens = SelectionGestureLocality.ScreenLayout.current
            switch gesture {
            case .drag(let from, let to):
                return SelectionGestureLocality.admits(axBounds: axBounds, gesture: .drag(from: from, to: to), screens: screens)
            case .multiClick(let at, let clickCount) where clickCount == 2:
                return SelectionGestureLocality.admits(axBounds: axBounds, gesture: .multiClick(at: at), screens: screens)
            default:
                return true
            }
        },
        isEditableAtPoint: @escaping @MainActor (_ cocoaPoint: CGPoint, _ pid: pid_t) async -> Bool = { point, pid in
            guard NSClassFromString("XCTestCase") == nil else { return false }
            let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
                ?? NSScreen.screens.first?.frame.height ?? 0
            let axPoint = CGPoint(x: point.x, y: primaryHeight - point.y)
            return await EditabilityProbe.default.isEditable(at: axPoint, pid: pid)
        },
        canSnapshotPasteboard: @escaping @MainActor () -> Bool = {
            PasteboardCopySafety.evaluateCaptureSafety(mode: .automatic).allowsCapture
        },
        isOverlayPresent: @escaping @MainActor (_ cocoaPoint: CGPoint) -> Bool = { CopyTriggerGate.isForeignOverlayPresent(at: $0) },
        onWillRetrieve: @escaping @MainActor (_ app: NSRunningApplication, _ policy: SelectionPolicy, _ gesture: SelectionGesture) -> Void = { _, _, _ in },
        onGestureInvalidated: @escaping @MainActor () -> Void = {},
        onSelectionCleared: @escaping @MainActor () -> Void = {},
        onNonTriggerKeyDown: @escaping @MainActor (_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) -> Void = { _, _ in }
    ) {
        self.shouldProcessGesture = shouldProcessGesture
        self.resolvePolicy = resolvePolicy
        self.resolveAsyncPolicy = resolveAsyncPolicy
        self.allowCopyFallback = allowCopyFallback
        self.ignoredWindowFrames = ignoredWindowFrames
        self.holdDuration = holdDuration
        self.isWindowChrome = isWindowChrome
        self.enableAccessibility = enableAccessibility
        self.admitsLocality = admitsLocality
        self.isEditableAtPoint = isEditableAtPoint
        self.canSnapshotPasteboard = canSnapshotPasteboard
        self.isOverlayPresent = isOverlayPresent
        self.onWillRetrieve = onWillRetrieve
        self.onGestureInvalidated = onGestureInvalidated
        self.onSelectionCleared = onSelectionCleared
        self.onNonTriggerKeyDown = onNonTriggerKeyDown
    }
}

@MainActor
public final class OpenSelectionMonitor {
    public let configuration: SelectionConfiguration
    public var excludedBundleIDs: Set<String>
    public var hooks: SelectionMonitorHooks
    public var onSelection: (@Sendable (SelectionResult) -> Void)?
    /// Rich async event handler. Returns `true` when the host delivered the event (relevant for
    /// keeping `triggeredByHold` latched until release).
    public var onEvent: (@MainActor (SelectionEvent) async -> Bool)?

    private var customTriggers: [any SelectionTrigger] = []

    private var streamContinuation: AsyncStream<SelectionResult>.Continuation?
    public private(set) lazy var selections: AsyncStream<SelectionResult> = {
        AsyncStream<SelectionResult> { continuation in
            self.streamContinuation = continuation
        }
    }()

    private var monitor: Any?
    private var mouseDownMonitor: Any?
    private var mouseDragMonitor: Any?
    private var keyDownMonitor: Any?
    private var appActivationObserver: NSObjectProtocol?

    public var debounceTask: Task<Void, Never>?
    public var mouseHoldTask: Task<Void, Never>?
    public private(set) var mouseDownLocation: CGPoint?
    private var mouseDownCursor: CursorClass?
    private var mouseDragSawBeam: Bool = false
    private var mouseDownWindow: SelectionGestureWindow?
    /// Whether the press that started the current gesture landed on system chrome. Gate on this
    /// (the press), not on where the pointer is released: a drag that begins in a window and
    /// overshoots onto the menu bar or Dock is still a selection, while one that begins on chrome is not.
    public var mouseDownWasSystemChrome: Bool = false
    public var triggeredByHold: Bool = false
    public private(set) var pressGeneration: UInt64 = 0
    public private(set) var selectionSourceApp: NSRunningApplication?

    // Timing configuration (mutable for tests)
    public var holdStationaryConfirmDelayNanoseconds: UInt64 = 90_000_000
    public var multiClickWindowSettleNanoseconds: UInt64 = defaultMultiClickWindowSettleNanoseconds
    public var keyboardDebounceNanoseconds: UInt64 = defaultKeyboardDebounceNanoseconds

    // Injectable seams for tests and headless verification
    public var frontmostAppProvider: @MainActor () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
    public var currentMouseLocation: @MainActor () -> CGPoint = { NSEvent.mouseLocation }
    public var currentCursorProvider: @MainActor () -> CursorClass = { CursorClassifier.current }
    public var primaryButtonPressed: @MainActor () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    public var now: @MainActor () -> Date = { Date() }
    public var isExcludedBundle: (@MainActor (String?) -> Bool)?
    public var isSuppressed: @MainActor () -> Bool = { false }
    public var isSuppressedForApp: @MainActor (String?) -> Bool = { _ in false }
    /// Whether `point` sits on on-screen system chrome (the menu bar or Dock). Injectable so the
    /// gesture logic can be exercised headlessly against a fixed geometry.
    public var isSystemChrome: @MainActor (CGPoint) -> Bool = { OpenSelectionMonitor.isSystemChromeLocation($0) }
    public var windowAtPoint: @MainActor (CGPoint) -> SelectionGestureWindow? = { SelectionGestureWindow.at($0) }
    public var windowFrame: @MainActor (CGWindowID) -> CGRect? = { SelectionGestureWindow.currentFrame(for: $0) }

    public var coordinator: SelectionRetrievalCoordinator

    // MARK: - Constants & Key Codes

    public static let selectAllKeyCode: UInt16 = 0x00       // kVK_ANSI_A
    public static let selectLocationKeyCode: UInt16 = 0x25  // kVK_ANSI_L
    public static let extendKeyCodes: Set<UInt16> = [
        0x7B, 0x7C, 0x7D, 0x7E,   // left / right / down / up
        0x73, 0x77,               // home / end
        0x74, 0x79                // page up / page down
    ]

    /// Squared drag threshold (>3pt movement)
    public static let dragThresholdSquared: CGFloat = 9.0
    public static let holdDragDisarmSquared: CGFloat = 25.0
    public static let holdFireDriftSquared: CGFloat = 4.0
    public static let defaultMultiClickWindowSettleNanoseconds: UInt64 = 50_000_000
    public static let defaultKeyboardDebounceNanoseconds: UInt64 = 150_000_000

    public init(
        configuration: SelectionConfiguration = .default,
        excludedBundleIDs: Set<String> = [],
        hooks: SelectionMonitorHooks = SelectionMonitorHooks(),
        onSelection: (@Sendable (SelectionResult) -> Void)? = nil
    ) {
        self.configuration = configuration
        self.excludedBundleIDs = excludedBundleIDs
        self.hooks = hooks
        self.onSelection = onSelection
        self.coordinator = SelectionRetrievalCoordinator(configuration: configuration, copyCapture: { request in
            await AutomaticCopyCapture.capture(configuration: configuration, request: request)
        })
    }

    deinit {
        MainActor.assumeIsolated {
            stop()
            streamContinuation?.finish()
        }
    }

    /// Registers a custom `SelectionTrigger` to provide selection signals to this monitor.
    public func addTrigger(_ trigger: any SelectionTrigger) {
        customTriggers.append(trigger)
    }

    public func start() {
        guard monitor == nil else { return }
        hooks.enableAccessibility(frontmostAppProvider())

        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                self?.handleApplicationActivation(app)
            }
        }

        mouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            let point = NSEvent.mouseLocation
            // Global monitors run on the main thread. MainActor.assumeIsolated avoids creating a
            // detached Task whose executor check can crash after long uptime under Swift 6.
            MainActor.assumeIsolated {
                self?.handleMouseDown(at: point)
            }
        }

        mouseDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged]) { [weak self] _ in
            let point = NSEvent.mouseLocation
            MainActor.assumeIsolated {
                self?.handleMouseDragged(at: point)
            }
        }

        var mouseUpMask: NSEvent.EventTypeMask = [.leftMouseUp]
        if #available(macOS 26.0, *) {
            mouseUpMask.insert(.mouseCancelled)
        }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: mouseUpMask) { [weak self] event in
            if #available(macOS 26.0, *), event.type == .mouseCancelled {
                MainActor.assumeIsolated {
                    self?.handleMouseCancelled()
                }
                return
            }
            guard let app = NSWorkspace.shared.frontmostApplication else { return }
            let cursor = NSEvent.mouseLocation
            let clickCount = event.clickCount
            MainActor.assumeIsolated {
                self?.handleMouseUp(app: app, cursor: cursor, clickCount: clickCount)
            }
        }

        keyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleKeyDown(keyCode: event.keyCode, flags: event.modifierFlags)
            }
        }

        for trigger in customTriggers {
            trigger.start { [weak self] signal in
                self?.handleTriggerSignal(signal)
            }
        }
    }

    public func stop() {
        cancelPendingSelection()
        mouseDownLocation = nil
        mouseDownWindow = nil
        mouseDownWasSystemChrome = false
        if let appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver)
            self.appActivationObserver = nil
        }
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if let mouseDownMonitor {
            NSEvent.removeMonitor(mouseDownMonitor)
            self.mouseDownMonitor = nil
        }
        if let mouseDragMonitor {
            NSEvent.removeMonitor(mouseDragMonitor)
            self.mouseDragMonitor = nil
        }
        if let keyDownMonitor {
            NSEvent.removeMonitor(keyDownMonitor)
            self.keyDownMonitor = nil
        }
        for trigger in customTriggers {
            trigger.stop()
        }
    }

    // MARK: - Suppression & Exclusion Helpers

    private func isBundleExcluded(_ bundleID: String?) -> Bool {
        if let isExcludedBundle {
            return isExcludedBundle(bundleID)
        }
        guard let bundleID else { return false }
        return excludedBundleIDs.contains(bundleID)
    }

    private func shouldAllowGesture(bundleID: String?) -> Bool {
        guard !isSuppressed(), !isSuppressedForApp(bundleID) else { return false }
        return hooks.shouldProcessGesture(bundleID)
    }

    private func isSelectionSourceActive(_ app: NSRunningApplication) -> Bool {
        guard !Task.isCancelled,
              shouldAllowGesture(bundleID: app.bundleIdentifier),
              let frontmost = frontmostAppProvider() else {
            return false
        }
        return frontmost.processIdentifier == app.processIdentifier
    }

    private func isPointInIgnoredWindows(_ point: CGPoint) -> Bool {
        CocoaWindowFrameIndex(cocoaFrames: hooks.ignoredWindowFrames()).contains(cocoaPoint: point)
    }

    // MARK: - System Chrome Gate

    /// Whether `point` is on macOS system chrome (the menu bar or Dock) that is actually shown.
    public static func isSystemChromeLocation(_ point: CGPoint) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return false }
        return isSystemChrome(
            point,
            visibleFrame: screen.visibleFrame,
            menuBarVisible: NSMenu.menuBarVisible(),
            dockFrames: dockBarFrames()
        )
    }

    public static func isSystemChrome(
        _ point: CGPoint,
        visibleFrame: CGRect,
        menuBarVisible: Bool,
        dockFrames: [CGRect]
    ) -> Bool {
        guard !visibleFrame.contains(point) else { return false }
        if point.y >= visibleFrame.maxY {
            return menuBarVisible
        }
        return isDockAt(point, dockFrames: dockFrames)
    }

    static func isDockAt(_ point: CGPoint) -> Bool {
        isDockAt(point, dockFrames: dockBarFrames())
    }

    static func isDockAt(_ point: CGPoint, dockFrames: [CGRect]) -> Bool {
        dockFrames.contains { $0.contains(point) }
    }

    static func dockBarFrames() -> [CGRect] {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height
            ?? 0
        return raw.compactMap { info in
            guard let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, layer >= 0,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.dock",
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgBounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { return nil }
            return CGRect(
                x: cgBounds.minX,
                y: primaryHeight - cgBounds.maxY,
                width: cgBounds.width,
                height: cgBounds.height
            )
        }
    }

    // MARK: - Event Handlers

    public func cancelPendingSelection() {
        pressGeneration &+= 1
        debounceTask?.cancel()
        debounceTask = nil
        mouseHoldTask?.cancel()
        mouseHoldTask = nil
        triggeredByHold = false
        selectionSourceApp = nil
        mouseDownCursor = nil
        mouseDragSawBeam = false
        hooks.onGestureInvalidated()
    }

    public func handleApplicationActivation(_ app: NSRunningApplication?) {
        guard let frontmost = frontmostAppProvider() else {
            cancelPendingSelection()
            return
        }
        let activated = app ?? frontmost
        hooks.enableAccessibility(activated)
        guard activated.processIdentifier == frontmost.processIdentifier else { return }
        guard activated.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        guard activated.processIdentifier != selectionSourceApp?.processIdentifier else { return }
        cancelPendingSelection()
    }

    public func handleMouseDown(at point: CGPoint) {
        cancelPendingSelection()
        mouseDownLocation = nil
        mouseDownWindow = nil
        mouseDownWasSystemChrome = false

        guard shouldAllowGesture(bundleID: nil) else { return }

        let frontmostApp = frontmostAppProvider()
        let bundleID = frontmostApp?.bundleIdentifier
        guard shouldAllowGesture(bundleID: bundleID), !isBundleExcluded(bundleID) else { return }
        if let frontmostApp {
            guard let syncPolicy = hooks.resolvePolicy(AppIdentity(frontmostApp)), !syncPolicy.disabled else { return }
        }

        guard !isSystemChrome(point) else {
            mouseDownWasSystemChrome = true
            return
        }

        selectionSourceApp = frontmostApp
        hooks.enableAccessibility(frontmostApp)
        mouseDownLocation = point
        mouseDownCursor = currentCursorProvider()
        mouseDragSawBeam = false
        mouseDownWindow = windowAtPoint(point)
        triggeredByHold = false
        mouseHoldTask?.cancel()

        guard let holdDuration = hooks.holdDuration(), holdDuration > 0 else { return }

        let holdGeneration = pressGeneration
        let confirmDelay = holdStationaryConfirmDelayNanoseconds
        mouseHoldTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: UInt64(holdDuration * 1_000_000_000))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }

            // Stationarity gate #1: reject slow drag starts before they fire over unfinished selections.
            var currentPoint = self.currentMouseLocation()
            guard Self.holdStationary(
                downPoint: self.mouseDownLocation,
                pointer: currentPoint,
                buttonPressed: self.primaryButtonPressed()
            ) else { return }

            // Stationarity gate #2: confirm the pointer stayed parked after a brief settle.
            do {
                try await Task.sleep(nanoseconds: confirmDelay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            currentPoint = self.currentMouseLocation()
            guard Self.holdStationary(
                downPoint: self.mouseDownLocation,
                pointer: currentPoint,
                buttonPressed: self.primaryButtonPressed()
            ) else { return }
            if let window = self.mouseDownWindow, self.windowFrame(window.id) != window.frame { return }

            guard let app = self.frontmostAppProvider() else { return }
            guard self.shouldAllowGesture(bundleID: app.bundleIdentifier),
                  !self.isBundleExcluded(app.bundleIdentifier) else { return }

            let appIdentity = AppIdentity(app)
            guard let basePolicy = self.hooks.resolvePolicy(appIdentity), !basePolicy.disabled else { return }

            self.triggeredByHold = true
            var delivered = false
            defer { if !delivered { self.triggeredByHold = false } }

            if basePolicy.hotkeyOnly {
                await self.emitStatus(
                    .policyBlocked,
                    app: app,
                    gesture: .mouseHold(at: currentPoint),
                    anchor: currentPoint,
                    mouseDownPoint: self.mouseDownLocation,
                    pressGeneration: holdGeneration
                )
                return
            }

            let gesture: SelectionGesture = .mouseHold(at: currentPoint)
            let resolvedHoldPolicy = await self.hooks.resolveAsyncPolicy(app, basePolicy, gesture)
            guard !Task.isCancelled, self.pressGeneration == holdGeneration else { return }
            guard let policy = resolvedHoldPolicy, !policy.disabled, !policy.hotkeyOnly else {
                await self.emitStatus(
                    .policyBlocked,
                    app: app,
                    gesture: gesture,
                    anchor: currentPoint,
                    mouseDownPoint: self.mouseDownLocation,
                    pressGeneration: holdGeneration
                )
                return
            }

            guard self.isSelectionSourceActive(app) else {
                await self.emitStatus(
                    Task.isCancelled ? .cancelled : .targetChanged,
                    app: app,
                    gesture: gesture,
                    anchor: currentPoint,
                    mouseDownPoint: self.mouseDownLocation,
                    pressGeneration: holdGeneration
                )
                return
            }

            let cursor = self.currentCursorProvider()
            self.hooks.onWillRetrieve(app, policy, gesture)
            let options = SelectionReadOptions(
                trigger: .mouseHold,
                isSelectAll: false,
                copyFallback: .disabled,
                requireCopyEvidence: true
            )
            let response = await self.coordinator.retrieveResponse(
                for: appIdentity,
                policy: policy,
                cursor: cursor,
                options: options
            )
            guard !Task.isCancelled, self.pressGeneration == holdGeneration else {
                await self.emitStatus(
                    .cancelled,
                    app: app,
                    gesture: gesture,
                    anchor: currentPoint,
                    mouseDownPoint: self.mouseDownLocation,
                    traceID: response.traceID,
                    pressGeneration: holdGeneration
                )
                return
            }
            guard self.isSelectionSourceActive(app) else {
                await self.emitStatus(
                    .targetChanged,
                    app: app,
                    gesture: gesture,
                    anchor: currentPoint,
                    mouseDownPoint: self.mouseDownLocation,
                    traceID: response.traceID,
                    pressGeneration: holdGeneration
                )
                return
            }

            let event = SelectionEvent(
                response: response,
                sourceApp: app,
                gesture: gesture,
                anchor: currentPoint,
                mouseDownPoint: self.mouseDownLocation,
                cursor: cursor,
                shouldPresent: true,
                pressGeneration: holdGeneration
            )
            delivered = await self.dispatchEvent(event)
        }
    }

    public func handleMouseDragged(at point: CGPoint) {
        guard let downPoint = mouseDownLocation, !mouseDownWasSystemChrome else { return }
        guard shouldAllowGesture(bundleID: selectionSourceApp?.bundleIdentifier) else { return }

        let dx = point.x - downPoint.x
        let dy = point.y - downPoint.y
        let distanceSquared = dx * dx + dy * dy

        if !mouseDragSawBeam, mouseDownCursor != .beam, distanceSquared > Self.dragThresholdSquared,
           currentCursorProvider() == .beam {
            mouseDragSawBeam = true
        }

        if distanceSquared > Self.holdDragDisarmSquared {
            if !triggeredByHold {
                mouseHoldTask?.cancel()
            }
            mouseHoldTask = nil
            triggeredByHold = false
        }
    }

    /// A system-cancelled press (e.g. a Mission Control gesture) never gets a mouse-up.
    public func handleMouseCancelled() {
        mouseDownLocation = nil
        mouseDownWindow = nil
        mouseDownWasSystemChrome = false
        cancelPendingSelection()
    }

    public func handleMouseUp(app: NSRunningApplication, cursor: CGPoint, clickCount: Int) {
        let pressCursor = mouseDownCursor
        mouseDownCursor = nil
        let dragSawBeam = mouseDragSawBeam
        mouseDragSawBeam = false
        let gestureWindow = mouseDownWindow
        mouseDownWindow = nil
        // Once the hold timer has fired, its delivery task outlasts a normal-speed release.
        let wasHold = triggeredByHold
        triggeredByHold = false

        let wasSystemChrome = mouseDownWasSystemChrome
        mouseDownWasSystemChrome = false

        let downPoint = mouseDownLocation
        mouseDownLocation = nil

        guard !wasHold else { return }

        mouseHoldTask?.cancel()
        mouseHoldTask = nil

        debounceTask?.cancel()
        debounceTask = nil

        // Gate on where the press landed, not where the pointer came up: a drag that begins in a
        // window and overshoots onto the menu bar or Dock is still a legitimate selection.
        guard !wasSystemChrome else {
            hooks.onSelectionCleared()
            return
        }

        guard shouldAllowGesture(bundleID: app.bundleIdentifier) else { return }

        let isDrag = downPoint.map { point in
            let dx = cursor.x - point.x
            let dy = cursor.y - point.y
            return (dx * dx + dy * dy) > Self.dragThresholdSquared
        } ?? false
        guard isDrag || clickCount >= 2 else {
            hooks.onSelectionCleared()
            return
        }

        guard !isBundleExcluded(app.bundleIdentifier) else { return }
        let appIdentity = AppIdentity(app)
        guard let basePolicy = hooks.resolvePolicy(appIdentity), !basePolicy.disabled else { return }

        if let gestureWindow, windowFrame(gestureWindow.id) != gestureWindow.frame {
            cancelPendingSelection()
            DiagnosticsHub.shared.log(.debug, .monitor, "monitor skipped window move or resize")
            return
        }

        selectionSourceApp = app
        let gesture: SelectionGesture = if isDrag, let downPoint {
            .drag(from: downPoint, to: cursor)
        } else {
            .multiClick(at: cursor, clickCount: clickCount)
        }
        let releaseCursor = currentCursorProvider()
        let sawDragBeam = isDrag && (pressCursor == .beam || dragSawBeam)
        let retrievalCursor: CursorClass = sawDragBeam ? .beam : releaseCursor
        let hasTextCue = pressCursor == .beam || dragSawBeam || releaseCursor == .beam
        let generation = pressGeneration

        debounceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.isSelectionSourceActive(app) else {
                await self.emitStatus(
                    Task.isCancelled ? .cancelled : .targetChanged,
                    app: app,
                    gesture: gesture,
                    anchor: cursor,
                    mouseDownPoint: downPoint,
                    pressGeneration: generation
                )
                return
            }

            if let downPoint, !self.isPointInIgnoredWindows(downPoint),
               await self.hooks.isWindowChrome(downPoint, app.processIdentifier) {
                guard self.isSelectionSourceActive(app) else { return }
                await self.emitStatus(
                    .copyBlocked,
                    app: app,
                    gesture: gesture,
                    anchor: cursor,
                    mouseDownPoint: downPoint,
                    pressGeneration: generation
                )
                return
            }
            guard self.isSelectionSourceActive(app) else { return }

            if clickCount >= 2 {
                do {
                    try await Task.sleep(nanoseconds: self.multiClickWindowSettleNanoseconds)
                } catch {
                    return
                }
                guard !Task.isCancelled, self.isSelectionSourceActive(app) else {
                    await self.emitStatus(
                        Task.isCancelled ? .cancelled : .targetChanged,
                        app: app,
                        gesture: gesture,
                        anchor: cursor,
                        mouseDownPoint: downPoint,
                        pressGeneration: generation
                    )
                    return
                }
                if let gestureWindow, self.windowFrame(gestureWindow.id) != gestureWindow.frame {
                    await self.emitStatus(
                        .copyBlocked,
                        app: app,
                        gesture: gesture,
                        anchor: cursor,
                        mouseDownPoint: downPoint,
                        pressGeneration: generation
                    )
                    return
                }
            }

            let resolvedMouseUpPolicy = await self.hooks.resolveAsyncPolicy(app, basePolicy, gesture)
            guard !Task.isCancelled, self.pressGeneration == generation else { return }
            guard let policy = resolvedMouseUpPolicy, !policy.disabled else {
                self.hooks.onSelectionCleared()
                await self.emitStatus(
                    .policyBlocked,
                    app: app,
                    gesture: gesture,
                    anchor: cursor,
                    mouseDownPoint: downPoint,
                    pressGeneration: generation
                )
                return
            }
            guard self.isSelectionSourceActive(app) else {
                await self.emitStatus(
                    Task.isCancelled ? .cancelled : .targetChanged,
                    app: app,
                    gesture: gesture,
                    anchor: cursor,
                    mouseDownPoint: downPoint,
                    pressGeneration: generation
                )
                return
            }

            let presents = !policy.hotkeyOnly
            let isCopyOnlyPolicy = policy.retrievalMode == .keyboardCopy
            let isWebPolicy = policy.retrievalMode == .axWebArea
            let copyFallbackEligible = presents
                && self.hooks.allowCopyFallback(policy, gesture)
                && !self.hooks.isOverlayPresent(cursor)
                && (hasTextCue || isCopyOnlyPolicy || isWebPolicy)
            let copyFallback: CopyFallbackMode = (copyFallbackEligible && self.hooks.canSnapshotPasteboard())
                ? .automatic
                : .disabled

            self.hooks.onWillRetrieve(app, policy, gesture)
            let options = SelectionReadOptions(
                trigger: clickCount >= 2 ? .doubleClick : .dragEnd,
                isSelectAll: false,
                copyFallback: copyFallback,
                requireCopyEvidence: true
            )
            let response = await self.coordinator.retrieveResponse(
                for: appIdentity,
                policy: policy,
                cursor: retrievalCursor,
                options: options
            )
            if Task.isCancelled {
                await self.emitStatus(
                    .cancelled,
                    app: app,
                    gesture: gesture,
                    anchor: cursor,
                    mouseDownPoint: downPoint,
                    traceID: response.traceID,
                    pressGeneration: generation
                )
                return
            }
            guard self.isSelectionSourceActive(app) else {
                await self.emitStatus(
                    .targetChanged,
                    app: app,
                    gesture: gesture,
                    anchor: cursor,
                    mouseDownPoint: downPoint,
                    traceID: response.traceID,
                    pressGeneration: generation
                )
                return
            }

            if let result = response.result,
               Self.shouldCheckLocality(for: gesture),
               !self.hooks.admitsLocality(result.bounds, gesture) {
                await self.emitStatus(
                    .noSelection,
                    app: app,
                    gesture: gesture,
                    anchor: cursor,
                    mouseDownPoint: downPoint,
                    traceID: response.traceID,
                    pressGeneration: generation
                )
                return
            }

            let event = SelectionEvent(
                response: response,
                sourceApp: app,
                gesture: gesture,
                anchor: cursor,
                mouseDownPoint: downPoint,
                cursor: retrievalCursor,
                shouldPresent: presents,
                pressGeneration: generation
            )
            _ = await self.dispatchEvent(event)
        }
    }

    public func handleKeyDown(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        if Self.isSelectionTrigger(keyCode: keyCode, flags: flags) {
            let isSelectAll = Self.isSelectAllKey(keyCode: keyCode, flags: flags)
            handleSelectionTrigger(isSelectAll: isSelectAll)
        } else {
            hooks.onNonTriggerKeyDown(keyCode, flags)
            if Self.isSelectionClearingKey(keyCode: keyCode, flags: flags) {
                debounceTask?.cancel()
                debounceTask = nil
                hooks.onSelectionCleared()
            }
        }
    }

    public func handleSelectionTrigger(isSelectAll: Bool) {
        hooks.onSelectionCleared()
        selectionSourceApp = frontmostAppProvider()
        debounceTask?.cancel()
        debounceTask = nil
        guard shouldAllowGesture(bundleID: nil) else { return }

        let generation = pressGeneration
        debounceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: self.keyboardDebounceNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }

            guard let app = self.frontmostAppProvider() else { return }
            self.selectionSourceApp = app
            let gesture: SelectionGesture = .keyboard(isSelectAll: isSelectAll)
            let mousePoint = self.currentMouseLocation()
            guard self.isSelectionSourceActive(app) else {
                await self.emitStatus(
                    Task.isCancelled ? .cancelled : .targetChanged,
                    app: app,
                    gesture: gesture,
                    anchor: mousePoint,
                    pressGeneration: generation
                )
                return
            }
            guard !self.isBundleExcluded(app.bundleIdentifier) else { return }

            let appIdentity = AppIdentity(app)
            guard let basePolicy = self.hooks.resolvePolicy(appIdentity), !basePolicy.disabled else { return }
            let resolvedTriggerPolicy = await self.hooks.resolveAsyncPolicy(app, basePolicy, gesture)
            guard !Task.isCancelled, self.pressGeneration == generation else { return }
            guard let policy = resolvedTriggerPolicy, !policy.disabled else {
                self.hooks.onSelectionCleared()
                await self.emitStatus(
                    .policyBlocked,
                    app: app,
                    gesture: gesture,
                    anchor: mousePoint,
                    pressGeneration: generation
                )
                return
            }
            guard self.isSelectionSourceActive(app) else {
                await self.emitStatus(
                    Task.isCancelled ? .cancelled : .targetChanged,
                    app: app,
                    gesture: gesture,
                    anchor: mousePoint,
                    pressGeneration: generation
                )
                return
            }

            let presents = !policy.hotkeyOnly
            let copyFallbackEligible = presents
                && self.hooks.allowCopyFallback(policy, gesture)
                && !self.hooks.isOverlayPresent(mousePoint)
            let copyFallback: CopyFallbackMode = (copyFallbackEligible && self.hooks.canSnapshotPasteboard())
                ? .automatic
                : .disabled

            let cursorClass = self.currentCursorProvider()
            self.hooks.onWillRetrieve(app, policy, gesture)
            let options = SelectionReadOptions(
                trigger: .keyboardShortcut,
                isSelectAll: isSelectAll,
                copyFallback: copyFallback,
                requireCopyEvidence: false
            )
            let response = await self.coordinator.retrieveResponse(
                for: appIdentity,
                policy: policy,
                cursor: cursorClass,
                options: options
            )
            if Task.isCancelled {
                await self.emitStatus(
                    .cancelled,
                    app: app,
                    gesture: gesture,
                    anchor: mousePoint,
                    traceID: response.traceID,
                    pressGeneration: generation
                )
                return
            }
            guard self.isSelectionSourceActive(app) else {
                await self.emitStatus(
                    .targetChanged,
                    app: app,
                    gesture: gesture,
                    anchor: mousePoint,
                    traceID: response.traceID,
                    pressGeneration: generation
                )
                return
            }

            let anchor = Self.keyboardAnchor(
                bounds: response.result?.bounds,
                isSelectAll: isSelectAll,
                mouseLocation: self.currentMouseLocation()
            )
            let event = SelectionEvent(
                response: response,
                sourceApp: app,
                gesture: gesture,
                anchor: anchor,
                mouseDownPoint: nil,
                cursor: cursorClass,
                shouldPresent: presents,
                pressGeneration: generation
            )
            _ = await self.dispatchEvent(event)
        }
    }

    public func handleTriggerSignal(_ signal: SelectionTriggerSignal) {
        debounceTask?.cancel()
        debounceTask = nil
        guard shouldAllowGesture(bundleID: nil) else { return }

        let generation = pressGeneration
        debounceTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            let targetApp = signal.app ?? self.frontmostAppProvider()
            guard let targetApp else { return }
            guard self.shouldAllowGesture(bundleID: targetApp.bundleIdentifier),
                  !self.isBundleExcluded(targetApp.bundleIdentifier) else { return }

            let appIdentity = AppIdentity(targetApp)
            let gesture: SelectionGesture = .customTrigger(isSelectAll: signal.isSelectAll)
            guard let basePolicy = self.hooks.resolvePolicy(appIdentity), !basePolicy.disabled else { return }
            let resolvedCustomPolicy = await self.hooks.resolveAsyncPolicy(targetApp, basePolicy, gesture)
            guard !Task.isCancelled, self.pressGeneration == generation else { return }
            guard let policy = resolvedCustomPolicy, !policy.disabled else {
                return
            }

            let cursorClass = self.currentCursorProvider()
            let anchor = signal.cursor ?? self.currentMouseLocation()
            let presents = !policy.hotkeyOnly
            let copyFallbackEligible = presents
                && self.hooks.allowCopyFallback(policy, gesture)
                && !self.hooks.isOverlayPresent(anchor)
            let copyFallback: CopyFallbackMode = (copyFallbackEligible && self.hooks.canSnapshotPasteboard())
                ? .automatic
                : .disabled
            let trigger = signal.trigger ?? (signal.isSelectAll ? .keyboardShortcut : .programmatic)

            self.hooks.onWillRetrieve(targetApp, policy, gesture)
            let options = SelectionReadOptions(
                trigger: trigger,
                isSelectAll: signal.isSelectAll,
                copyFallback: copyFallback,
                requireCopyEvidence: true
            )
            let response = await self.coordinator.retrieveResponse(
                for: appIdentity,
                policy: policy,
                cursor: cursorClass,
                options: options
            )
            guard !Task.isCancelled else { return }

            let event = SelectionEvent(
                response: response,
                sourceApp: targetApp,
                gesture: gesture,
                anchor: anchor,
                mouseDownPoint: nil,
                cursor: cursorClass,
                shouldPresent: presents,
                pressGeneration: generation
            )
            _ = await self.dispatchEvent(event)
        }
    }

    private func emitStatus(
        _ status: SelectionReadStatus,
        app: NSRunningApplication,
        gesture: SelectionGesture,
        anchor: CGPoint,
        mouseDownPoint: CGPoint? = nil,
        traceID: UInt64? = nil,
        pressGeneration: UInt64
    ) async {
        guard let onEvent else { return }
        let event = SelectionEvent(
            response: SelectionReadResponse(status: status, traceID: traceID),
            sourceApp: app,
            gesture: gesture,
            anchor: anchor,
            mouseDownPoint: mouseDownPoint,
            shouldPresent: false,
            pressGeneration: pressGeneration
        )
        _ = await onEvent(event)
    }

    @discardableResult
    private func dispatchEvent(_ event: SelectionEvent) async -> Bool {
        if let onEvent {
            return await onEvent(event)
        }
        guard event.shouldPresent,
              let result = event.response.result,
              TextSanitizer.isSubstantial(result.text) else {
            return false
        }
        streamContinuation?.yield(result)
        onSelection?(result)
        return true
    }

    // MARK: - Static Gesture Classification & Anchoring

    private static func shouldCheckLocality(for gesture: SelectionGesture) -> Bool {
        switch gesture {
        case .drag:
            return true
        case .multiClick(_, let clickCount):
            return clickCount == 2
        case .mouseHold, .keyboard, .customTrigger:
            return false
        }
    }

    public static func isSelectionTrigger(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        let gestureFlags = normalizedGestureFlags(flags)
        if gestureFlags == .command {
            return keyCode == selectAllKeyCode || keyCode == selectLocationKeyCode
        }
        if gestureFlags.contains(.shift) && gestureFlags.isSubset(of: [.shift, .option, .command]) {
            return extendKeyCodes.contains(keyCode)
        }
        return false
    }

    public static func isSelectAllKey(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        let gestureFlags = normalizedGestureFlags(flags)
        guard gestureFlags == .command else { return false }
        return keyCode == selectAllKeyCode || keyCode == selectLocationKeyCode
    }

    public static func isSelectionClearingKey(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        if isSelectionTrigger(keyCode: keyCode, flags: flags) {
            return false
        }
        let gestureFlags = normalizedGestureFlags(flags)
        if gestureFlags.contains(.command) || gestureFlags.contains(.control) {
            return false
        }
        if extendKeyCodes.contains(keyCode) {
            return true
        }
        let editingKeyCodes: Set<UInt16> = [
            0x35, // Escape
            0x33, // Delete / Backspace
            0x75, // Forward Delete
            0x24, // Return
            0x4C, // Enter
            0x31, // Space
            0x30  // Tab
        ]
        if editingKeyCodes.contains(keyCode) {
            return true
        }
        return gestureFlags.isSubset(of: [.shift, .option])
    }

    public static func holdStationary(downPoint: CGPoint?, pointer: CGPoint, buttonPressed: Bool) -> Bool {
        guard buttonPressed else { return false }
        guard let downPoint else { return true }
        let dx = pointer.x - downPoint.x
        let dy = pointer.y - downPoint.y
        return dx * dx + dy * dy <= holdFireDriftSquared
    }

    public static func keyboardAnchor(bounds: CGRect?, isSelectAll: Bool, mouseLocation: CGPoint) -> CGPoint {
        if !isSelectAll, let bounds {
            let anchor = cocoaPoint(fromAXPoint: CGPoint(x: bounds.minX, y: bounds.minY))
            if NSScreen.screens.contains(where: { $0.frame.contains(anchor) }) {
                return anchor
            }
        }
        return mouseLocation
    }

    private static func cocoaPoint(fromAXPoint point: CGPoint) -> CGPoint {
        guard let primary = NSScreen.screens.first else { return point }
        return CGPoint(x: point.x, y: primary.frame.maxY - point.y)
    }

    private static func normalizedGestureFlags(_ flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
        flags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .function, .numericPad, .help])
    }
}
