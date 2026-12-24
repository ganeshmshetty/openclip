// OpenSelectionMonitor.swift
// OpenSelection
//
// Internal push-based selection monitor owning the macOS mouse/keyboard gesture pipeline:
// mouse down/drag/up/cancel, optional hold-to-trigger with two-stage stationarity,
// multi-click window-settle guard, window move/resize guard, drag-beam cue,
// foreign-overlay gating, keyboard selection debounce, and app-switch cancellation.
internal import AppKit
internal import ApplicationServices
internal import Foundation
internal import OpenSelectionCore

@MainActor
internal final class OpenSelectionMonitor {
    internal enum InternalGesture: Sendable, Equatable {
        case drag(from: CGPoint, to: CGPoint)
        case multiClick(at: CGPoint, clickCount: Int)
        case mouseHold(at: CGPoint, downPoint: CGPoint?)
        case keyboard(isSelectAll: Bool)

        var publicGesture: Gesture {
            switch self {
            case .drag: .drag
            case .multiClick(_, let count): .multiClick(count: count)
            case .mouseHold: .hold
            case .keyboard: .keyboard
            }
        }

        var origin: CGPoint? {
            switch self {
            case .drag(let from, _): from
            case .mouseHold(_, let downPoint): downPoint
            case .multiClick, .keyboard: nil
            }
        }
    }

    let configuration: InternalConfiguration
    let baseRules: AppRules
    let diagnostics: (any DiagnosticSink)?
    let electronEnabler: ElectronAccessibilityEnabler
    let pasteboardAccess: PasteboardAccessPolicy
    private let pasteboardCoordinator: PasteboardCoordinator
    private let menuProbe: CopyMenuProbe

    var allowsDrag: Bool
    var allowsMultiClick: Bool
    var allowsKeyboard: Bool
    var holdDurationSeconds: TimeInterval?
    var ignoreOwnProcess: Bool

    var ignoredWindowFrames: @MainActor () -> [CGRect]
    var ownProcessWindowFrames: @MainActor () -> [CGRect] = { [] }
    var ownProcessFloatingContains: @MainActor (CGPoint) -> Bool = { point in
        guard NSClassFromString("XCTestCase") == nil else { return false }
        return OpenSelectionMonitor.floatingOwnWindowContains(point: point, in: NSApp?.windows ?? [])
    }
    var normalOwnProcessWindowFrames: @MainActor () -> [CGRect]? = {
        guard NSClassFromString("XCTestCase") == nil else { return nil }
        return OpenSelectionMonitor.normalOwnWindowFrames(in: NSApp?.windows ?? [])
    }

    static func floatingOwnWindowFrames(in windows: [NSWindow]) -> [CGRect] {
        windows
            .filter { $0.isVisible && $0.isOnActiveSpace && !$0.frame.isEmpty && $0.level > .normal }
            .map(\.frame)
    }

    /// Uses each floating window's mouse pass-through flag and content view hit region so clicks
    /// falling through transparent shadow rings are not swallowed as clicks on OpenClip itself.
    static func floatingOwnWindowContains(point: CGPoint, in windows: [NSWindow]) -> Bool {
        windows.contains { window in
            guard window.isVisible,
                  window.isOnActiveSpace,
                  !window.frame.isEmpty,
                  window.level > .normal,
                  !window.ignoresMouseEvents,
                  window.frame.contains(point) else {
                return false
            }
            guard let contentView = window.contentView else { return true }
            let windowPoint = window.convertPoint(fromScreen: point)
            let localPoint = contentView.convert(windowPoint, from: nil)
            guard contentView.isMousePoint(localPoint, in: contentView.bounds) else {
                return false
            }
            let hitPoint = contentView.superview.map { contentView.convert(localPoint, to: $0) } ?? windowPoint
            return contentView.hitTest(hitPoint) != nil
        }
    }

    static func normalOwnWindowFrames(in windows: [NSWindow]) -> [CGRect] {
        windows
            .filter { $0.isVisible && $0.isOnActiveSpace && !$0.frame.isEmpty && $0.level == .normal }
            .map(\.frame)
    }
    var shouldMonitor: @MainActor () -> Bool
    var shouldCapture: @MainActor (TargetApp) -> Bool
    var resolveAsyncRule: (@MainActor (NSRunningApplication, TargetApp) async -> AppRule?)?
    var onEvent: (@MainActor (SelectionEvent) -> Void)?
    var onInvalidated: (@MainActor () -> Void)?

    // Injectable seams for internal and unit tests
    var coordinator: SelectionRetrievalCoordinator
    var frontmostAppProvider: @MainActor () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication } {
        didSet { activeCopyTarget.frontmostAppProvider = frontmostAppProvider }
    }
    private var hasCustomFocusedAppProvider = false
    var focusedAppProvider: @MainActor () async -> NSRunningApplication? = {
        await FocusedAppIdentity.resolveFocusedApplication()
    } {
        didSet {
            hasCustomFocusedAppProvider = true
            activeCopyTarget.focusedAppProvider = focusedAppProvider
        }
    }
    var currentMouseLocation: @MainActor () -> CGPoint = { NSEvent.mouseLocation }
    var currentCursorProvider: @MainActor () -> SelectionCursor = { CursorClassifier.current }
    var primaryButtonPressed: @MainActor () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    var isSystemChrome: @MainActor (CGPoint) -> Bool = { OpenSelectionMonitor.isSystemChromeLocation($0) }
    var windowAtPoint: @MainActor (CGPoint) -> SelectionGestureWindow? = { SelectionGestureWindow.at($0) }
    var windowFrame: @MainActor (CGWindowID) -> CGRect? = { SelectionGestureWindow.currentFrame(for: $0) }
    var isWindowChrome: @MainActor (_ cocoaPoint: CGPoint, _ pid: pid_t) async -> Bool
    var admitsLocality: @MainActor (_ axBounds: CGRect?, _ gesture: InternalGesture) -> Bool
    var captureSafetyDecision: @MainActor () -> PasteboardCopySafety.CaptureDecision
    var canSnapshotPasteboard: @MainActor () -> Bool
    var isOverlayPresent: @MainActor (_ cocoaPoint: CGPoint) -> Bool
    var enableAccessibility: @MainActor (_ app: NSRunningApplication?) -> Void

    private var monitor: Any?
    private var mouseDownMonitor: Any?
    private var mouseDragMonitor: Any?
    private var keyDownMonitor: Any?
    private var appActivationObserver: NSObjectProtocol?

    var debounceTask: Task<Void, Never>?
    var mouseHoldTask: Task<Void, Never>?
    private(set) var mouseDownLocation: CGPoint?
    private var mouseDownCursor: SelectionCursor?
    private(set) var mouseDragSawBeam: Bool = false
    private var mouseDownWindow: SelectionGestureWindow?
    var mouseDownWasSystemChrome: Bool = false
    var triggeredByHold: Bool = false
    private var mayHaveSelection: Bool = false
    private(set) var pressGeneration: UInt64 = 0
    private(set) var selectionSourceApp: NSRunningApplication?

    @MainActor
    private final class ActiveCopyTarget {
        struct Token: Equatable { let id: UInt64 }

        private var nextID: UInt64 = 0
        private var activeToken: Token?
        private var sourcePID: pid_t?
        private var frontmostPID: pid_t?
        private var isNonActivating = false
        private var focusedValid = true
        var focusedAppProvider: @MainActor () async -> NSRunningApplication? = {
            await FocusedAppIdentity.resolveFocusedApplication()
        }
        var frontmostAppProvider: @MainActor () -> NSRunningApplication? = {
            NSWorkspace.shared.frontmostApplication
        }

        var isCurrentlyNonActivating: Bool { activeToken != nil && isNonActivating }
        var currentToken: Token? { activeToken }

        @discardableResult
        func begin(source: pid_t, frontmost: pid_t?) -> Token {
            nextID &+= 1
            let token = Token(id: nextID)
            activeToken = token
            sourcePID = source
            frontmostPID = frontmost
            isNonActivating = (frontmost != nil && source != frontmost)
            focusedValid = true
            return token
        }

        func setFocusedValid(_ valid: Bool, for token: Token) {
            guard activeToken == token else { return }
            focusedValid = valid
        }

        func invalidateIfNonActivating() {
            if isNonActivating { focusedValid = false }
        }

        func end(_ token: Token) {
            guard activeToken == token else { return }
            activeToken = nil
            sourcePID = nil
            frontmostPID = nil
            isNonActivating = false
            focusedValid = true
        }

        func currentPID(frontmostNow: pid_t?) -> pid_t? {
            guard activeToken != nil, let sourcePID else { return frontmostNow }
            guard frontmostPID == frontmostNow else { return nil }
            guard !isNonActivating || focusedValid else { return nil }
            return sourcePID
        }
    }

    private let activeCopyTarget = ActiveCopyTarget()
    private var mouseDownFrontmostDeferred = false
    private var lastDragCursorSampleTime: TimeInterval?
    var uptimeProvider: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    var holdStationaryConfirmDelayNanoseconds: UInt64 = 90_000_000
    var multiClickWindowSettleNanoseconds: UInt64 = defaultMultiClickWindowSettleNanoseconds
    var keyboardDebounceNanoseconds: UInt64 = defaultKeyboardDebounceNanoseconds
    var dragCursorSampleInterval: TimeInterval = defaultDragCursorSampleInterval

    static let selectAllKeyCode: UInt16 = 0x00       // kVK_ANSI_A
    static let selectLocationKeyCode: UInt16 = 0x25  // kVK_ANSI_L
    static let extendKeyCodes: Set<UInt16> = [
        0x7B, 0x7C, 0x7D, 0x7E,
        0x73, 0x77,
        0x74, 0x79
    ]

    static let dragThresholdSquared: CGFloat = 9.0
    static let holdDragDisarmSquared: CGFloat = 25.0
    static let holdFireDriftSquared: CGFloat = 4.0
    static let defaultDragCursorSampleInterval: TimeInterval = 0.06
    static let defaultMultiClickWindowSettleNanoseconds: UInt64 = 50_000_000
    static let defaultKeyboardDebounceNanoseconds: UInt64 = 150_000_000

    init(
        configuration: InternalConfiguration = .default,
        rules: AppRules = .builtIn,
        pasteboardCoordinator: PasteboardCoordinator = PasteboardCoordinator(),
        menuProbe: CopyMenuProbe = CopyMenuProbe(),
        electronEnabler: ElectronAccessibilityEnabler? = nil,
        pasteboardAccess: PasteboardAccessPolicy = PasteboardAccessPolicy(),
        gestures: Set<GestureOption> = [.drag, .multiClick, .keyboard],
        ignoreOwnProcess: Bool = true,
        ignoredWindowFrames: @escaping @MainActor () -> [CGRect] = { [] },
        shouldMonitor: @escaping @MainActor () -> Bool = { true },
        shouldCapture: @escaping @MainActor (TargetApp) -> Bool = { _ in true },
        rule: (@MainActor (NSRunningApplication, TargetApp) async -> AppRule?)? = nil,
        diagnostics: (any DiagnosticSink)? = nil,
        onEvent: (@MainActor (SelectionEvent) -> Void)? = nil
    ) {
        self.configuration = configuration
        self.baseRules = rules
        self.diagnostics = diagnostics
        let enabler = electronEnabler ?? ElectronAccessibilityEnabler(axTimeout: configuration.axReadTimeout, diagnostics: diagnostics)
        self.electronEnabler = enabler
        self.pasteboardAccess = pasteboardAccess
        self.allowsDrag = gestures.contains(.drag)
        self.allowsMultiClick = gestures.contains(.multiClick)
        self.allowsKeyboard = gestures.contains(.keyboard)
        self.holdDurationSeconds = gestures.compactMap { option -> TimeInterval? in
            if case .hold(let duration) = option, duration > 0 { return duration }
            return nil
        }.first
        self.ignoreOwnProcess = ignoreOwnProcess
        let defaultFocused: @MainActor () async -> NSRunningApplication? = {
            await FocusedAppIdentity.resolveFocusedApplication(ignoreOwnProcess: ignoreOwnProcess)
        }
        self.focusedAppProvider = defaultFocused
        self.hasCustomFocusedAppProvider = false
        self.activeCopyTarget.focusedAppProvider = defaultFocused
        self.activeCopyTarget.frontmostAppProvider = { NSWorkspace.shared.frontmostApplication }
        self.ignoredWindowFrames = ignoredWindowFrames
        self.shouldMonitor = shouldMonitor
        self.shouldCapture = shouldCapture
        self.resolveAsyncRule = rule
        self.onEvent = onEvent

        self.pasteboardCoordinator = pasteboardCoordinator
        self.menuProbe = menuProbe

        let config = configuration
        self.coordinator = SelectionRetrievalCoordinator(configuration: config, diagnostics: diagnostics)

        self.enableAccessibility = { app in
            guard NSClassFromString("XCTestCase") == nil else { return }
            enabler.enableIfNeeded(for: app)
        }
        let targetProbe = SelectionGestureTargetProbe(
            timeout: config.axReadTimeout,
            maxConcurrent: config.axMaxConcurrentInspects
        )
        self.isWindowChrome = { point, pid in
            guard NSClassFromString("XCTestCase") == nil else { return false }
            let screenTop = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.maxY
                ?? NSScreen.screens.first?.frame.maxY ?? 0
            return await targetProbe.isWindowChrome(
                at: CGPoint(x: point.x, y: screenTop - point.y),
                pid: pid
            )
        }
        self.admitsLocality = { axBounds, gesture in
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
        }
        let safetyCheck: @MainActor () -> PasteboardCopySafety.CaptureDecision = {
            PasteboardCopySafety.evaluateCaptureSafety(
                mode: .automatic,
                access: pasteboardAccess,
                pasteboard: config.pasteboard
            )
        }
        self.captureSafetyDecision = safetyCheck
        // captureSafetyDecision already validates snapshot safety; this seam allows tests to override it.
        self.canSnapshotPasteboard = { true }
        self.isOverlayPresent = { point in
            CopyTriggerGate.isForeignOverlayPresent(at: point, diagnostics: diagnostics)
        }

        self.coordinator = SelectionRetrievalCoordinator(
            configuration: config,
            pasteboardCoordinator: pasteboardCoordinator,
            menuProbe: menuProbe,
            detailedCopyCapture: { [weak self] request in
                guard let self else { return InternalReadResponse(status: .cancelled) }
                return await self.captureAutomaticCopy(request)
            },
            diagnostics: diagnostics
        )
    }

    func captureAutomaticCopy(_ request: CopyRequest) async -> InternalReadResponse {
        let copyTarget = activeCopyTarget
        let config = configuration
        return await AutomaticCopyCapture.captureResponse(
            configuration: config,
            coordinator: pasteboardCoordinator,
            request: request,
            pasteboard: config.pasteboard,
            frontmostPID: { copyTarget.currentPID(frontmostNow: copyTarget.frontmostAppProvider()?.processIdentifier) },
            menuState: { [menuProbe, config] pid in
                await menuProbe.settledState(for: pid, timeout: min(0.15, config.axReadTimeout))
            },
            overlayPresent: { [weak self] in
                guard let self else { return true }
                return self.isOverlayPresent(NSEvent.mouseLocation)
            },
            targetStillActive: {
                guard copyTarget.isCurrentlyNonActivating,
                      let token = copyTarget.currentToken else { return true }
                guard let expectedPID = copyTarget.currentPID(frontmostNow: copyTarget.frontmostAppProvider()?.processIdentifier) else {
                    return false
                }
                guard let focused = await copyTarget.focusedAppProvider() else {
                    copyTarget.setFocusedValid(false, for: token)
                    return false
                }
                let ok = focused.processIdentifier == expectedPID
                if !ok { copyTarget.setFocusedValid(false, for: token) }
                return ok
            },
            safetyDecisionProvider: { [weak self] in
                guard let self else { return .deniedByAccessPolicy }
                return self.captureSafetyDecision()
            },
            diagnostics: diagnostics
        )
    }

    deinit {
        MainActor.assumeIsolated {
            stop()
        }
    }

    func start() {
        guard monitor == nil else { return }
        enableAccessibility(frontmostAppProvider())

        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                self?.handleApplicationActivation(app)
            }
        }

        mouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            let point = NSEvent.mouseLocation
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
    }

    func stop() {
        cancelPendingSelection()
        mouseDownLocation = nil
        mouseDownWindow = nil
        mouseDownWasSystemChrome = false
        mouseDownFrontmostDeferred = false
        lastDragCursorSampleTime = nil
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
    }

    // MARK: - Exclusion & Gate Helpers

    private func isBundleExcluded(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return configuration.excludedBundleIDs.contains(bundleID)
    }

    private func evaluateCopyFallbackGate(at point: CGPoint) -> CopyFallbackGateResult {
        guard !isOverlayPresent(point) else {
            return .blocked(.overlayActive, overlayPresent: true)
        }
        let safety = captureSafetyDecision()
        switch safety {
        case .deniedByAccessPolicy:
            SelectionTrace.emit(
                to: diagnostics,
                .info,
                .gate,
                "copy fallback gate blocked",
                fields: ["reason": .blockReason(.pasteboardDenied)]
            )
            return .blocked(.pasteboardDenied)
        case .blockedBySlowTypes(let matched):
            let slowTypes = Array(Set(matched.map(\.rawValue))).sorted().joined(separator: ",")
            SelectionTrace.emit(
                to: diagnostics,
                .info,
                .gate,
                "copy fallback gate blocked",
                fields: [
                    "reason": .blockReason(.slowPasteboard),
                    "slowTypes": .privateToken(slowTypes)
                ]
            )
            return .blocked(.slowPasteboard)
        case .allowed, .allowedWithSlowTypes:
            guard canSnapshotPasteboard() else {
                SelectionTrace.emit(
                    to: diagnostics,
                    .info,
                    .gate,
                    "copy fallback gate blocked",
                    fields: ["reason": .staticToken("snapshotBlocked")]
                )
                return .blocked(.copyBlocked)
            }
            return .allowed
        }
    }

    private func makeCopyFallbackGate(at point: CGPoint) -> CopyFallbackGate {
        { [weak self] in
            guard let self else { return .blocked(.cancelled) }
            return self.evaluateCopyFallbackGate(at: point)
        }
    }

    private func resolveActiveApp(fallback: NSRunningApplication?) async -> (app: NSRunningApplication, verifiedFocused: Bool)? {
        let focused = await focusedAppProvider()
        guard let preferred = FocusedAppIdentity.preferredActiveApp(
            frontmost: fallback,
            focused: focused,
            ignoreOwnProcess: ignoreOwnProcess
        ) else {
            return nil
        }
        let verifiedFocused = preferred.processIdentifier != fallback?.processIdentifier
        return (preferred, verifiedFocused)
    }

    private func isSelectionSourceActive(
        _ app: NSRunningApplication,
        point: CGPoint,
        copyToken: ActiveCopyTarget.Token? = nil,
        skipFocusedLookup: Bool = false
    ) async -> Bool {
        let targetApp = TargetApp(app)
        guard !Task.isCancelled,
              shouldCapture(targetApp),
              !isOwnProcessPoint(point),
              let frontmost = frontmostAppProvider() else {
            return false
        }
        if frontmost.processIdentifier == app.processIdentifier {
            return true
        }
        if skipFocusedLookup {
            return true
        }
        guard let focused = await focusedAppProvider() else {
            if let copyToken { activeCopyTarget.setFocusedValid(false, for: copyToken) }
            return false
        }
        let ok = focused.processIdentifier == app.processIdentifier
        if let copyToken { activeCopyTarget.setFocusedValid(ok, for: copyToken) }
        return ok
    }

    private func probeOwnProcessPoint(_ point: CGPoint) -> (isOwnProcess: Bool, window: SelectionGestureWindow?) {
        guard ignoreOwnProcess else { return (false, nil) }
        if ownProcessFloatingContains(point)
            || CocoaWindowFrameIndex(cocoaFrames: ownProcessWindowFrames()).contains(cocoaPoint: point) {
            return (true, nil)
        }
        if let normalFrames = normalOwnProcessWindowFrames(),
           !CocoaWindowFrameIndex(cocoaFrames: normalFrames).contains(cocoaPoint: point) {
            return (false, nil)
        }
        let window = windowAtPoint(point)
        return (window?.pid == ProcessInfo.processInfo.processIdentifier, window)
    }

    private func isOwnProcessPoint(_ point: CGPoint) -> Bool {
        probeOwnProcessPoint(point).isOwnProcess
    }

    private func isPointInIgnoredWindows(_ point: CGPoint) -> Bool {
        isOwnProcessPoint(point)
            || CocoaWindowFrameIndex(cocoaFrames: ignoredWindowFrames()).contains(cocoaPoint: point)
    }

    // MARK: - System Chrome Gate

    static func isSystemChromeLocation(_ point: CGPoint) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return false }
        return isSystemChrome(
            point,
            visibleFrame: screen.visibleFrame,
            menuBarVisible: NSMenu.menuBarVisible(),
            dockFrames: dockBarFrames()
        )
    }

    static func isSystemChrome(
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

    func cancelPendingSelection() {
        pressGeneration &+= 1
        debounceTask?.cancel()
        debounceTask = nil
        mouseHoldTask?.cancel()
        mouseHoldTask = nil
        triggeredByHold = false
        selectionSourceApp = nil
        mouseDownCursor = nil
        mouseDragSawBeam = false
        onInvalidated?()
    }

    func invalidateDeliveredSelection(anchor: CGPoint? = nil, app: TargetApp? = nil) {
        onInvalidated?()
        guard mayHaveSelection else { return }
        mayHaveSelection = false
        onEvent?(SelectionEvent(
            outcome: .empty,
            gesture: .programmatic,
            anchor: anchor ?? currentMouseLocation(),
            origin: nil,
            app: app ?? TargetApp(frontmostAppProvider())
        ))
    }

    func handleApplicationActivation(_ app: NSRunningApplication?) {
        guard let frontmost = frontmostAppProvider() else {
            cancelPendingSelection()
            invalidateDeliveredSelection()
            return
        }
        let activated = app ?? frontmost
        enableAccessibility(activated)
        guard activated.processIdentifier == frontmost.processIdentifier else { return }
        guard activated.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        guard activated.processIdentifier != selectionSourceApp?.processIdentifier else { return }
        cancelPendingSelection()
        invalidateDeliveredSelection(app: TargetApp(activated))
    }

    func handleMouseDown(at point: CGPoint) {
        cancelPendingSelection()
        invalidateDeliveredSelection(anchor: point)
        mouseDownLocation = nil
        mouseDownWindow = nil
        mouseDownWasSystemChrome = false
        mouseDownFrontmostDeferred = false
        lastDragCursorSampleTime = nil

        guard shouldMonitor() else { return }

        let frontmostApp = frontmostAppProvider()
        let targetApp = TargetApp(frontmostApp)
        let frontmostAllowed = shouldCapture(targetApp)
            && !isBundleExcluded(targetApp.bundleID)
            && !baseRules.rule(for: targetApp).isDisabled
        let canCheckNonActivatingOverride = hasCustomFocusedAppProvider || NSClassFromString("XCTestCase") == nil
        if !frontmostAllowed && !canCheckNonActivatingOverride {
            return
        }

        let ownPoint = probeOwnProcessPoint(point)
        guard !ownPoint.isOwnProcess else { return }

        mouseDownFrontmostDeferred = !frontmostAllowed
        if !frontmostAllowed {
            // Defer chrome/cursor resolution until hold or mouse-up resolves whether a
            // non-activating focused panel sits over the excluded/disabled frontmost app.
            // Keep a press-time window snapshot for the move/resize guard.
            mouseDownLocation = point
            mouseDownCursor = nil
            mouseDragSawBeam = false
            mouseDownWindow = ownPoint.window ?? windowAtPoint(point)
            triggeredByHold = false
            mouseHoldTask?.cancel()
            if let holdDuration = holdDurationSeconds, holdDuration > 0 {
                scheduleMouseHoldTask(duration: holdDuration, checkDeferredSystemChrome: true)
            }
            return
        }

        guard !isSystemChrome(point) else {
            mouseDownWasSystemChrome = true
            return
        }

        selectionSourceApp = frontmostApp
        enableAccessibility(frontmostApp)
        mouseDownLocation = point
        mouseDownCursor = currentCursorProvider()
        mouseDragSawBeam = false
        mouseDownWindow = ownPoint.window ?? windowAtPoint(point)
        triggeredByHold = false
        mouseHoldTask?.cancel()

        guard let holdDuration = holdDurationSeconds, holdDuration > 0 else { return }
        scheduleMouseHoldTask(duration: holdDuration, checkDeferredSystemChrome: false)
    }

    private func scheduleMouseHoldTask(duration holdDuration: TimeInterval, checkDeferredSystemChrome: Bool) {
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

            var currentPoint = self.currentMouseLocation()
            guard Self.holdStationary(
                downPoint: self.mouseDownLocation,
                pointer: currentPoint,
                buttonPressed: self.primaryButtonPressed()
            ) else { return }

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

            guard let resolved = await self.resolveActiveApp(fallback: self.frontmostAppProvider()) else { return }
            let app = resolved.app
            guard !Task.isCancelled, self.pressGeneration == holdGeneration else { return }
            let holdTarget = TargetApp(app)
            guard self.shouldCapture(holdTarget),
                  !self.isOwnProcessPoint(currentPoint),
                  !self.isBundleExcluded(holdTarget.bundleID) else { return }

            let baseRule = self.baseRules.rule(for: holdTarget)
            guard !baseRule.isDisabled else { return }
            if checkDeferredSystemChrome, let downPoint = self.mouseDownLocation, self.isSystemChrome(downPoint) {
                return
            }

            self.triggeredByHold = true
            self.selectionSourceApp = app
            let copyToken = self.activeCopyTarget.begin(source: app.processIdentifier, frontmost: self.frontmostAppProvider()?.processIdentifier)
            defer { self.activeCopyTarget.end(copyToken) }
            var deliveredSelection = false
            defer {
                if !deliveredSelection {
                    self.triggeredByHold = false
                }
            }
            let gesture = InternalGesture.mouseHold(at: currentPoint, downPoint: self.mouseDownLocation)

            let resolvedRule = await self.resolveRule(for: app, targetApp: holdTarget, fallback: baseRule)
            guard !Task.isCancelled, self.pressGeneration == holdGeneration else { return }
            guard !resolvedRule.isDisabled else {
                self.emitNonSelection(.blocked(.ruleDisabled), app: holdTarget, gesture: gesture, anchor: currentPoint)
                return
            }
            guard await self.isSelectionSourceActive(app, point: currentPoint, copyToken: copyToken, skipFocusedLookup: resolved.verifiedFocused) else {
                self.emitNonSelection(
                    Task.isCancelled ? .failed(.cancelled) : .failed(.targetChanged),
                    app: holdTarget,
                    gesture: gesture,
                    anchor: currentPoint
                )
                return
            }

            let cursor = self.currentCursorProvider()
            let options = InternalReadOptions(
                trigger: .mouseHold,
                isSelectAll: false,
                copyFallback: .disabled,
                requireCopyEvidence: true
            )
            let response = await self.coordinator.retrieveResponse(
                for: holdTarget,
                rule: resolvedRule,
                gate: resolvedRule.gate,
                cursor: cursor,
                options: options,
                diagnostics: self.diagnostics
            )
            guard !Task.isCancelled, self.pressGeneration == holdGeneration else {
                self.emitNonSelection(.failed(.cancelled), app: holdTarget, gesture: gesture, anchor: currentPoint)
                return
            }
            guard await self.isSelectionSourceActive(app, point: currentPoint, copyToken: copyToken) else {
                self.emitNonSelection(.failed(.targetChanged), app: holdTarget, gesture: gesture, anchor: currentPoint)
                return
            }

            deliveredSelection = self.deliverResponse(response, app: holdTarget, gesture: gesture, anchor: currentPoint)
        }
    }

    private func shouldSampleDragCursor() -> Bool {
        let now = uptimeProvider()
        if let lastTime = lastDragCursorSampleTime,
           now - lastTime < dragCursorSampleInterval {
            return false
        }
        lastDragCursorSampleTime = now
        return true
    }

    func handleMouseDragged(at point: CGPoint) {
        guard shouldMonitor() else { return }
        guard let downPoint = mouseDownLocation, !mouseDownWasSystemChrome else { return }

        let dx = point.x - downPoint.x
        let dy = point.y - downPoint.y
        let distanceSquared = dx * dx + dy * dy

        if distanceSquared > Self.holdDragDisarmSquared {
            if !triggeredByHold {
                mouseHoldTask?.cancel()
            }
            mouseHoldTask = nil
            triggeredByHold = false
        }

        // Deferred gestures still sample the cursor so non-activating panels retain
        // drag-time beam evidence; target capture is resolved on mouse-up or hold.
        guard allowsDrag, !mouseDragSawBeam, mouseDownCursor != .beam,
              distanceSquared > Self.dragThresholdSquared else { return }
        if !mouseDownFrontmostDeferred {
            let targetApp = TargetApp(selectionSourceApp)
            guard shouldCapture(targetApp) else { return }
        }
        guard !isOwnProcessPoint(point) else { return }

        if shouldSampleDragCursor(), currentCursorProvider() == .beam {
            mouseDragSawBeam = true
        }
    }

    func handleMouseCancelled() {
        mouseDownLocation = nil
        mouseDownWindow = nil
        mouseDownWasSystemChrome = false
        mouseDownFrontmostDeferred = false
        lastDragCursorSampleTime = nil
        cancelPendingSelection()
    }

    func handleMouseUp(app: NSRunningApplication, cursor: CGPoint, clickCount: Int) {
        let pressCursor = mouseDownCursor
        mouseDownCursor = nil
        let dragSawBeam = mouseDragSawBeam
        mouseDragSawBeam = false
        let gestureWindow = mouseDownWindow
        mouseDownWindow = nil
        let wasHold = triggeredByHold
        triggeredByHold = false

        let wasSystemChrome = mouseDownWasSystemChrome
        mouseDownWasSystemChrome = false

        let downPoint = mouseDownLocation
        mouseDownLocation = nil
        let frontmostDeferred = mouseDownFrontmostDeferred
        mouseDownFrontmostDeferred = false
        lastDragCursorSampleTime = nil

        guard !wasHold else { return }

        mouseHoldTask?.cancel()
        mouseHoldTask = nil

        debounceTask?.cancel()
        debounceTask = nil

        guard shouldMonitor() else { return }

        guard !wasSystemChrome else {
            invalidateDeliveredSelection(anchor: cursor, app: TargetApp(app))
            return
        }

        let targetApp = TargetApp(app)
        let isDrag = downPoint.map { point in
            let dx = cursor.x - point.x
            let dy = cursor.y - point.y
            return (dx * dx + dy * dy) > Self.dragThresholdSquared
        } ?? false

        let isEnabledDrag = isDrag && allowsDrag
        let isEnabledMultiClick = clickCount >= 2 && allowsMultiClick
        guard isEnabledDrag || isEnabledMultiClick else {
            if !isDrag && clickCount < 2, mayHaveSelection, !isOwnProcessPoint(cursor) {
                invalidateDeliveredSelection(anchor: cursor, app: targetApp)
            }
            return
        }

        let frontmostAllowed = shouldCapture(targetApp)
            && !isBundleExcluded(app.bundleIdentifier)
            && !baseRules.rule(for: targetApp).isDisabled
        let canCheckNonActivatingOverride = hasCustomFocusedAppProvider || NSClassFromString("XCTestCase") == nil
        if !frontmostAllowed && !canCheckNonActivatingOverride {
            return
        }

        guard !isOwnProcessPoint(cursor) else { return }

        let baseRule = baseRules.rule(for: targetApp)

        if let gestureWindow, windowFrame(gestureWindow.id) != gestureWindow.frame {
            cancelPendingSelection()
            SelectionTrace.emit(to: diagnostics, .debug, .monitor, "monitor skipped window move or resize")
            return
        }

        if frontmostAllowed {
            selectionSourceApp = app
        }
        let gesture: InternalGesture = if isEnabledDrag, let downPoint {
            .drag(from: downPoint, to: cursor)
        } else {
            .multiClick(at: cursor, clickCount: clickCount)
        }
        let releaseCursor = frontmostAllowed ? currentCursorProvider() : .unknown
        let sawDragBeam = isEnabledDrag && (pressCursor == .beam || dragSawBeam)
        let generation = pressGeneration

        debounceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let resolved = await self.resolveActiveApp(fallback: app) else { return }
            let activeApp = resolved.app
            guard !Task.isCancelled, self.pressGeneration == generation else { return }
            let activeTargetApp = TargetApp(activeApp)
            let activeBaseRule: AppRule
            if !frontmostAllowed || activeApp.processIdentifier != app.processIdentifier {
                guard self.shouldCapture(activeTargetApp),
                      !self.isBundleExcluded(activeApp.bundleIdentifier) else {
                    return
                }
                activeBaseRule = self.baseRules.rule(for: activeTargetApp)
                guard !activeBaseRule.isDisabled else { return }
                if frontmostDeferred, let downPoint, self.isSystemChrome(downPoint) {
                    return
                }
                self.selectionSourceApp = activeApp
                self.enableAccessibility(activeApp)
            } else {
                activeBaseRule = baseRule
            }

            let effectiveReleaseCursor = frontmostAllowed ? releaseCursor : self.currentCursorProvider()
            let retrievalCursor: SelectionCursor = sawDragBeam ? .beam : effectiveReleaseCursor
            let hasTextCue = pressCursor == .beam || dragSawBeam || effectiveReleaseCursor == .beam

            let copyToken = self.activeCopyTarget.begin(source: activeApp.processIdentifier, frontmost: self.frontmostAppProvider()?.processIdentifier)
            defer { self.activeCopyTarget.end(copyToken) }

            guard await self.isSelectionSourceActive(activeApp, point: cursor, copyToken: copyToken, skipFocusedLookup: resolved.verifiedFocused) else {
                self.emitNonSelection(
                    Task.isCancelled ? .failed(.cancelled) : .failed(.targetChanged),
                    app: activeTargetApp,
                    gesture: gesture,
                    anchor: cursor
                )
                return
            }

            if let downPoint, !self.isPointInIgnoredWindows(downPoint),
               await self.isWindowChrome(downPoint, activeApp.processIdentifier) {
                guard await self.isSelectionSourceActive(activeApp, point: cursor, copyToken: copyToken, skipFocusedLookup: true) else { return }
                SelectionTrace.emit(
                    to: self.diagnostics,
                    .debug,
                    .monitor,
                    "monitor blocked gesture on window chrome",
                    fields: [
                        "reason": .staticToken("windowChrome"),
                        "pid": .int(Int64(activeApp.processIdentifier)),
                        "bundleID": activeTargetApp.bundleID.map(FieldValue.privateToken) ?? .sentinel(.unknown)
                    ]
                )
                self.emitNonSelection(.blocked(.copyBlocked), app: activeTargetApp, gesture: gesture, anchor: cursor)
                return
            }

            if clickCount >= 2 {
                do {
                    try await Task.sleep(nanoseconds: self.multiClickWindowSettleNanoseconds)
                } catch {
                    return
                }
                guard !Task.isCancelled, await self.isSelectionSourceActive(activeApp, point: cursor, copyToken: copyToken) else {
                    self.emitNonSelection(
                        Task.isCancelled ? .failed(.cancelled) : .failed(.targetChanged),
                        app: activeTargetApp,
                        gesture: gesture,
                        anchor: cursor
                    )
                    return
                }
                if let gestureWindow, self.windowFrame(gestureWindow.id) != gestureWindow.frame {
                    SelectionTrace.emit(
                        to: self.diagnostics,
                        .debug,
                        .monitor,
                        "monitor blocked multi-click after window move or resize",
                        fields: [
                            "reason": .staticToken("windowMovedOrResized"),
                            "pid": .int(Int64(activeApp.processIdentifier)),
                            "bundleID": activeTargetApp.bundleID.map(FieldValue.privateToken) ?? .sentinel(.unknown)
                        ]
                    )
                    self.emitNonSelection(.blocked(.copyBlocked), app: activeTargetApp, gesture: gesture, anchor: cursor)
                    return
                }
            }

            let rule = await self.resolveRule(for: activeApp, targetApp: activeTargetApp, fallback: activeBaseRule)
            guard !Task.isCancelled, self.pressGeneration == generation else { return }
            guard !rule.isDisabled else {
                self.emitNonSelection(.blocked(.ruleDisabled), app: activeTargetApp, gesture: gesture, anchor: cursor)
                return
            }
            guard await self.isSelectionSourceActive(activeApp, point: cursor, copyToken: copyToken, skipFocusedLookup: true) else {
                self.emitNonSelection(
                    Task.isCancelled ? .failed(.cancelled) : .failed(.targetChanged),
                    app: activeTargetApp,
                    gesture: gesture,
                    anchor: cursor
                )
                return
            }

            let isCopyOnly = rule.capture.preferCopy && !rule.capture.allowed.contains(.accessibility)
            let isBrowser = AppCatalog.isBrowser(bundleID: activeApp.bundleIdentifier)
            let copyFallbackAllowed = !rule.capture.allowed.isDisjoint(with: [.keyboardCopy, .menuCopy])
            let copyGestureEligible = hasTextCue || isCopyOnly || isBrowser
            let copyFallbackEligible = copyFallbackAllowed && copyGestureEligible
            let copyFallback: CopyFallbackMode = copyFallbackEligible ? .automatic : .disabled
            let copyFallbackGate: CopyFallbackGate? = copyFallbackEligible
                ? self.makeCopyFallbackGate(at: cursor)
                : nil

            let options = InternalReadOptions(
                trigger: clickCount >= 2 ? .doubleClick : .dragEnd,
                isSelectAll: false,
                copyFallback: copyFallback,
                requireCopyEvidence: true
            )
            let response = await self.coordinator.retrieveResponse(
                for: activeTargetApp,
                rule: rule,
                gate: rule.gate,
                cursor: retrievalCursor,
                options: options,
                copyFallbackGate: copyFallbackGate,
                diagnostics: self.diagnostics
            )
            if Task.isCancelled || self.pressGeneration != generation {
                self.emitNonSelection(.failed(.cancelled), app: activeTargetApp, gesture: gesture, anchor: cursor)
                return
            }
            guard await self.isSelectionSourceActive(activeApp, point: cursor, copyToken: copyToken) else {
                self.emitNonSelection(.failed(.targetChanged), app: activeTargetApp, gesture: gesture, anchor: cursor)
                return
            }

            if let result = response.result,
               Self.shouldCheckLocality(for: gesture),
               !self.admitsLocality(result.bounds, gesture) {
                self.emitNonSelection(.empty, app: activeTargetApp, gesture: gesture, anchor: cursor)
                return
            }

            _ = self.deliverResponse(response, app: activeTargetApp, gesture: gesture, anchor: cursor)
        }
    }

    func handleKeyDown(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        if Self.isSelectionTrigger(keyCode: keyCode, flags: flags) {
            guard allowsKeyboard else { return }
            let isSelectAll = Self.isSelectAllKey(keyCode: keyCode, flags: flags)
            handleSelectionTrigger(isSelectAll: isSelectAll)
        } else if Self.isSelectionClearingKey(keyCode: keyCode, flags: flags) {
            debounceTask?.cancel()
            debounceTask = nil
            invalidateDeliveredSelection()
        } else if !flags.intersection([.command, .control]).isEmpty {
            onInvalidated?()
        }
    }

    func handleSelectionTrigger(isSelectAll: Bool) {
        guard allowsKeyboard, shouldMonitor() else { return }
        selectionSourceApp = frontmostAppProvider()
        debounceTask?.cancel()
        debounceTask = nil

        let generation = pressGeneration
        debounceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: self.keyboardDebounceNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }

            guard let resolved = await self.resolveActiveApp(fallback: self.frontmostAppProvider()) else { return }
            let app = resolved.app
            guard !Task.isCancelled, self.pressGeneration == generation else { return }
            self.selectionSourceApp = app
            let copyToken = self.activeCopyTarget.begin(source: app.processIdentifier, frontmost: self.frontmostAppProvider()?.processIdentifier)
            defer { self.activeCopyTarget.end(copyToken) }
            let targetApp = TargetApp(app)
            let gesture = InternalGesture.keyboard(isSelectAll: isSelectAll)
            let mousePoint = self.currentMouseLocation()
            guard !self.isOwnProcessPoint(mousePoint) else { return }
            guard await self.isSelectionSourceActive(app, point: mousePoint, copyToken: copyToken, skipFocusedLookup: resolved.verifiedFocused) else {
                self.emitNonSelection(
                    Task.isCancelled ? .failed(.cancelled) : .failed(.targetChanged),
                    app: targetApp,
                    gesture: gesture,
                    anchor: mousePoint
                )
                return
            }
            guard !self.isBundleExcluded(app.bundleIdentifier) else { return }

            let baseRule = self.baseRules.rule(for: targetApp)
            guard !baseRule.isDisabled else { return }
            let rule = await self.resolveRule(for: app, targetApp: targetApp, fallback: baseRule)
            guard !Task.isCancelled, self.pressGeneration == generation else { return }
            guard !rule.isDisabled else {
                self.emitNonSelection(.blocked(.ruleDisabled), app: targetApp, gesture: gesture, anchor: mousePoint)
                return
            }
            guard await self.isSelectionSourceActive(app, point: mousePoint, copyToken: copyToken, skipFocusedLookup: true) else {
                self.emitNonSelection(
                    Task.isCancelled ? .failed(.cancelled) : .failed(.targetChanged),
                    app: targetApp,
                    gesture: gesture,
                    anchor: mousePoint
                )
                return
            }

            let copyFallbackAllowed = !rule.capture.allowed.isDisjoint(with: [.keyboardCopy, .menuCopy])
            let copyFallback: CopyFallbackMode = copyFallbackAllowed ? .automatic : .disabled
            let copyFallbackGate: CopyFallbackGate? = copyFallbackAllowed
                ? self.makeCopyFallbackGate(at: mousePoint)
                : nil

            let cursorClass = self.currentCursorProvider()
            let options = InternalReadOptions(
                trigger: .keyboardShortcut,
                isSelectAll: isSelectAll,
                copyFallback: copyFallback,
                requireCopyEvidence: false
            )
            let response = await self.coordinator.retrieveResponse(
                for: targetApp,
                rule: rule,
                gate: rule.gate,
                cursor: cursorClass,
                options: options,
                copyFallbackGate: copyFallbackGate,
                diagnostics: self.diagnostics
            )
            if Task.isCancelled || self.pressGeneration != generation {
                self.emitNonSelection(.failed(.cancelled), app: targetApp, gesture: gesture, anchor: mousePoint)
                return
            }
            guard await self.isSelectionSourceActive(app, point: mousePoint, copyToken: copyToken) else {
                self.emitNonSelection(.failed(.targetChanged), app: targetApp, gesture: gesture, anchor: mousePoint)
                return
            }

            let anchor = Self.keyboardAnchor(
                bounds: response.result?.bounds,
                isSelectAll: isSelectAll,
                mouseLocation: self.currentMouseLocation()
            )
            _ = self.deliverResponse(response, app: targetApp, gesture: gesture, anchor: anchor)
        }
    }

    // MARK: - Event Emission & Rule Resolution

    static func preservingCopyBlockReason(
        _ response: InternalReadResponse,
        overlayPresent: Bool,
        copySafety: PasteboardCopySafety.CaptureDecision?
    ) -> InternalReadResponse {
        guard response.result == nil,
              response.status == .copyBlocked || response.status == .noSelection else {
            return response
        }
        let preservedStatus: InternalReadStatus?
        if overlayPresent {
            preservedStatus = .overlayActive
        } else if case .deniedByAccessPolicy = copySafety {
            preservedStatus = .pasteboardDenied
        } else if case .blockedBySlowTypes = copySafety {
            preservedStatus = .slowPasteboard
        } else {
            preservedStatus = nil
        }
        guard let preservedStatus else { return response }
        return InternalReadResponse(
            result: nil,
            isEditable: response.isEditable,
            status: preservedStatus,
            traceID: response.traceID
        )
    }

    private func resolveRule(
        for app: NSRunningApplication,
        targetApp: TargetApp,
        fallback: AppRule
    ) async -> AppRule {
        if let resolveAsyncRule {
            return await resolveAsyncRule(app, targetApp) ?? fallback
        }
        return fallback
    }

    @discardableResult
    func deliverResponse(
        _ response: InternalReadResponse,
        app: TargetApp,
        gesture: InternalGesture,
        anchor: CGPoint
    ) -> Bool {
        guard let result = response.result else {
            emitNonSelection(response.status.toNonSelectionOutcome(), app: app, gesture: gesture, anchor: anchor)
            return false
        }
        let selection = result.toSelection(
            app: app,
            formats: .text,
            isEditable: response.isEditable
        )
        guard TextSanitizer.isSubstantial(selection.text) else {
            emitNonSelection(.empty, app: app, gesture: gesture, anchor: anchor)
            return false
        }
        guard selection.text.utf8.count <= configuration.maxTextLength else {
            emitNonSelection(.failed(.tooLarge), app: app, gesture: gesture, anchor: anchor)
            return false
        }
        mayHaveSelection = true
        onEvent?(SelectionEvent(
            outcome: .selected(selection),
            gesture: gesture.publicGesture,
            anchor: anchor,
            origin: gesture.origin,
            app: app
        ))
        return true
    }

    private func emitNonSelection(
        _ outcome: CaptureOutcome,
        app: TargetApp,
        gesture: InternalGesture,
        anchor: CGPoint
    ) {
        mayHaveSelection = false
        onEvent?(SelectionEvent(
            outcome: outcome,
            gesture: gesture.publicGesture,
            anchor: anchor,
            origin: gesture.origin,
            app: app
        ))
    }

    // MARK: - Static Gesture Classification & Anchoring

    private static func shouldCheckLocality(for gesture: InternalGesture) -> Bool {
        switch gesture {
        case .drag:
            return true
        case .multiClick(_, let clickCount):
            return clickCount == 2
        case .mouseHold, .keyboard:
            return false
        }
    }

    static func isSelectionTrigger(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        let gestureFlags = normalizedGestureFlags(flags)
        if gestureFlags == .command {
            return keyCode == selectAllKeyCode || keyCode == selectLocationKeyCode
        }
        if gestureFlags.contains(.shift) && gestureFlags.isSubset(of: [.shift, .option, .command]) {
            return extendKeyCodes.contains(keyCode)
        }
        return false
    }

    static func isSelectAllKey(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        let gestureFlags = normalizedGestureFlags(flags)
        guard gestureFlags == .command else { return false }
        return keyCode == selectAllKeyCode || keyCode == selectLocationKeyCode
    }

    static func isSelectionClearingKey(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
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

    static func holdStationary(downPoint: CGPoint?, pointer: CGPoint, buttonPressed: Bool) -> Bool {
        guard buttonPressed else { return false }
        guard let downPoint else { return true }
        let dx = pointer.x - downPoint.x
        let dy = pointer.y - downPoint.y
        return dx * dx + dy * dy <= holdFireDriftSquared
    }

    static func keyboardAnchor(bounds: CGRect?, isSelectAll: Bool, mouseLocation: CGPoint) -> CGPoint {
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
