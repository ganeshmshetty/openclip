// MacSelectionMonitor.swift
// OpenClip
//
// Thin OpenClip adapter over OpenSelectionMonitor, wiring SettingsStore, RuleEngine,
// BrowserDocumentURL, PasteAvailabilityProbe, InlineResultEvaluator prewarming, and
// OpenClip's selection caching and hold clipboard fallback.
import AppKit
import CoreGraphics
import Core
import OpenSelection

@MainActor
internal final class MacSelectionMonitor: SelectionMonitoring {
    internal private(set) var selectionGeneration: UInt64? = 0
    internal private(set) var lastReadResponse: SelectionTriggerResponse?
    internal var onReadOutcome: ((SelectionTriggerResponse) -> Void)?

    internal var onSelection: ((SelectionContext, Bool?) -> Void)?
    internal var preparePasteProbe: ((NSRunningApplication, AppPolicyContext) -> Task<Bool?, Never>?)?
    public internal(set) var latestSelection: (context: SelectionContext, canPaste: Bool?)?

    internal var pasteboardAccess = PasteboardAccessPolicy()
    internal var onPasteboardAccessDenied: (@MainActor () -> Void)?
    private var didReportPasteboardAccessDenied = false
    private var didReportSlowPasteboard = false
    private let settingsStore: SettingsStore
    internal var fallbackPasteboard: NSPasteboard = .general

    internal let monitor: OpenSelectionMonitor
    private var activeGestureContext: (generation: UInt64, policy: AppPolicyContext, siteMode: WebsiteRuleMode?)?
    private var activeHoldProbe: (generation: UInt64, task: Task<Bool?, Never>?)?

    // MARK: - Injectable Seams (forwarded to OpenSelectionMonitor / hooks)

    internal var frontmostAppProvider: @MainActor () -> NSRunningApplication? {
        get { monitor.frontmostAppProvider }
        set { monitor.frontmostAppProvider = newValue }
    }
    internal var currentMouseLocation: @MainActor () -> CGPoint {
        get { monitor.currentMouseLocation }
        set { monitor.currentMouseLocation = newValue }
    }
    internal var currentCursorProvider: @MainActor () -> CursorClass {
        get { monitor.currentCursorProvider }
        set { monitor.currentCursorProvider = newValue }
    }
    internal var primaryButtonPressed: @MainActor () -> Bool {
        get { monitor.primaryButtonPressed }
        set { monitor.primaryButtonPressed = newValue }
    }
    internal var now: @MainActor () -> Date {
        get { monitor.now }
        set { monitor.now = newValue }
    }
    internal var retriever: SelectionRetrievalCoordinator {
        get { monitor.coordinator }
        set { monitor.coordinator = newValue }
    }
    internal var debounceTask: Task<Void, Never>? {
        get { monitor.debounceTask }
        set { monitor.debounceTask = newValue }
    }
    internal var mouseHoldTask: Task<Void, Never>? {
        get { monitor.mouseHoldTask }
        set { monitor.mouseHoldTask = newValue }
    }
    internal var mouseDownWasSystemChrome: Bool {
        get { monitor.mouseDownWasSystemChrome }
        set { monitor.mouseDownWasSystemChrome = newValue }
    }
    internal var triggeredByHold: Bool {
        get { monitor.triggeredByHold }
        set { monitor.triggeredByHold = newValue }
    }
    internal var isSystemChromeAt: @MainActor (CGPoint) -> Bool {
        get { monitor.isSystemChrome }
        set { monitor.isSystemChrome = newValue }
    }
    internal var windowAtPoint: @MainActor (CGPoint) -> SelectionGestureWindow? {
        get { monitor.windowAtPoint }
        set { monitor.windowAtPoint = newValue }
    }
    internal var windowFrame: @MainActor (CGWindowID) -> CGRect? {
        get { monitor.windowFrame }
        set { monitor.windowFrame = newValue }
    }
    internal var multiClickWindowSettleNanoseconds: UInt64 {
        get { monitor.multiClickWindowSettleNanoseconds }
        set { monitor.multiClickWindowSettleNanoseconds = newValue }
    }
    internal var isSuppressed: @MainActor () -> Bool {
        get { monitor.isSuppressed }
        set { monitor.isSuppressed = newValue }
    }
    internal var isSuppressedForApp: @MainActor (String?) -> Bool {
        get { monitor.isSuppressedForApp }
        set { monitor.isSuppressedForApp = newValue }
    }
    internal var isExcludedBundle: @MainActor (String?) -> Bool = { bundleID in
        guard let bundleID else { return false }
        return AppFilter.isExcluded(bundleID: bundleID)
    } {
        didSet {
            monitor.isExcludedBundle = isExcludedBundle
        }
    }

    internal var ownWindowFrames: @MainActor () -> [CGRect] = { MacSelectionMonitor.visibleOwnWindowFrames() }
    internal var requestAppAccessibility: @MainActor (NSRunningApplication?) -> Void = { app in
        guard NSClassFromString("XCTestCase") == nil else { return }
        ElectronAccessibilityEnabler.shared.enableIfNeeded(for: app)
    }
    internal var gestureScreens: @MainActor () -> SelectionGestureLocality.ScreenLayout = { .current }
    internal var isPressOnWindowChrome: @MainActor (CGPoint, pid_t) async -> Bool = { point, pid in
        guard NSClassFromString("XCTestCase") == nil else { return false }
        let screenTop = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.maxY
            ?? NSScreen.screens.first?.frame.maxY ?? 0
        return await SelectionGestureTargetProbe.default.isWindowChrome(
            at: CGPoint(x: point.x, y: screenTop - point.y), pid: pid)
    }
    internal var isPressOverEditableText: @MainActor (CGPoint, pid_t) async -> Bool = { point, pid in
        await MacSelectionMonitor.pressIsOverEditableText(at: point, pid: pid)
    }
    internal var isOverlayPresent: @MainActor (CGPoint) -> Bool = { point in
        guard NSClassFromString("XCTestCase") == nil else { return false }
        return CopyTriggerGate.isForeignOverlayPresent(at: point)
    }
    internal var policyResolver: @MainActor (AppIdentity) -> AppPolicyContext = { identity in
        RuleEngine.shared.resolvePolicies(for: identity)
    }
    internal var documentURLProvider: @MainActor (NSRunningApplication) async -> URL? = { app in
        guard BrowserDetector.isBrowser(bundleIdentifier: app.bundleIdentifier) else { return nil }
        return await BrowserDocumentURL.focusedDocumentURL(for: app)
    }
    internal var invalidatePageURLCache: @MainActor () -> Void = {
        BrowserDocumentURL.clearCache()
    }

    // MARK: - Delegated Constants & Pure Helpers

    internal static let selectAllKeyCode: UInt16 = OpenSelectionMonitor.selectAllKeyCode
    internal static let selectLocationKeyCode: UInt16 = OpenSelectionMonitor.selectLocationKeyCode
    internal static let extendKeyCodes: Set<UInt16> = OpenSelectionMonitor.extendKeyCodes
    internal static let holdDragDisarmSquared: CGFloat = OpenSelectionMonitor.holdDragDisarmSquared
    internal static let holdFireDriftSquared: CGFloat = OpenSelectionMonitor.holdFireDriftSquared
    internal static let dragThresholdSquared: CGFloat = OpenSelectionMonitor.dragThresholdSquared
    internal static let defaultMultiClickWindowSettleNanoseconds: UInt64 = OpenSelectionMonitor.defaultMultiClickWindowSettleNanoseconds

    internal static func holdStationary(downPoint: CGPoint?, pointer: CGPoint, buttonPressed: Bool) -> Bool {
        OpenSelectionMonitor.holdStationary(downPoint: downPoint, pointer: pointer, buttonPressed: buttonPressed)
    }

    internal static func isSystemChromeLocation(_ point: CGPoint) -> Bool {
        OpenSelectionMonitor.isSystemChromeLocation(point)
    }

    internal static func isSelectionTrigger(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        OpenSelectionMonitor.isSelectionTrigger(keyCode: keyCode, flags: flags)
    }

    internal static func isSelectAllKey(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        OpenSelectionMonitor.isSelectAllKey(keyCode: keyCode, flags: flags)
    }

    internal static func isSelectionClearingKey(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        OpenSelectionMonitor.isSelectionClearingKey(keyCode: keyCode, flags: flags)
    }

    internal static func keyboardAnchor(bounds: CGRect?, isSelectAll: Bool, mouseLocation: CGPoint) -> CGPoint {
        OpenSelectionMonitor.keyboardAnchor(bounds: bounds, isSelectAll: isSelectAll, mouseLocation: mouseLocation)
    }

    internal static func pressIsOverEditableText(at point: CGPoint, pid: pid_t) async -> Bool {
        guard NSClassFromString("XCTestCase") == nil else { return false }
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height
            ?? 0
        let axPoint = CGPoint(x: point.x, y: primaryHeight - point.y)
        return await EditabilityProbe.default.isEditable(at: axPoint, pid: pid)
    }

    internal static func pressIsOverEditableText(
        hitIsEditableControl: Bool,
        focusedIsEditableControl: Bool,
        focusedFrame: CGRect?,
        pressAXPoint: CGPoint,
        tolerance: CGFloat = 12
    ) -> Bool {
        EditabilityProbe.isEditable(
            hitIsEditableControl: hitIsEditableControl,
            focusedIsEditableControl: focusedIsEditableControl,
            focusedFrame: focusedFrame,
            pressAXPoint: pressAXPoint,
            tolerance: tolerance
        )
    }

    internal static func visibleOwnWindowFrames() -> [CGRect] {
        NSApp.windows
            .filter { $0.isVisible && $0.isOnActiveSpace && !$0.frame.isEmpty && $0.level > .normal }
            .map(\.frame)
    }

    // MARK: - Initialization

    internal init(settingsStore: SettingsStore = DefaultSettingsStore.shared) {
        self.settingsStore = settingsStore
        self.monitor = OpenSelectionMonitor(configuration: .default)
        self.monitor.keyboardDebounceNanoseconds = UInt64(Constants.keyboardSelectionDebounceInterval * 1_000_000_000)
        self.monitor.isExcludedBundle = { [weak self] bundleID in
            self?.isExcludedBundle(bundleID) ?? false
        }
        self.monitor.coordinator = SelectionRetrievalCoordinator(
            configuration: .default,
            detailedCopyCapture: { [weak self] request in
                guard let self else { return SelectionReadResponse(status: .cancelled) }
                return await self.captureAutomaticCopyResponse(request)
            }
        )
        wireHooks()
    }

    private func wireHooks() {
        monitor.hooks = SelectionMonitorHooks(
            shouldProcessGesture: { [weak self] bundleID in
                guard let self else { return false }
                return !self.isPaused && !self.shouldSuppress(for: bundleID)
            },
            resolvePolicy: { [weak self] identity in
                guard let self else { return nil }
                let policy = self.policyResolver(identity)
                return policy.disabled ? nil : policy.selectionPolicy
            },
            resolveAsyncPolicy: { [weak self] app, _, gesture in
                guard let self else { return nil }
                let gestureGeneration = self.monitor.pressGeneration
                let appPolicy = self.policyResolver(AppIdentity(app))
                guard !appPolicy.disabled else { return nil }
                let siteMode = await self.websiteMode(for: appPolicy, app: app)
                guard !Task.isCancelled, self.monitor.pressGeneration == gestureGeneration else { return nil }
                self.activeGestureContext = (gestureGeneration, appPolicy, siteMode)
                if siteMode == .disabled {
                    Log.selection.debug("monitor: website rule (disabled) blocked passive selection bundleID=\(app.bundleIdentifier ?? "unknown", privacy: .public)")
                    return nil
                }
                if siteMode == .hotkeyOnly {
                    if case .mouseHold = gesture {
                        Log.selection.debug("monitor: website rule (hotkeyOnly) silenced hold popup bundleID=\(app.bundleIdentifier ?? "unknown", privacy: .public)")
                    } else {
                        Log.selection.debug("monitor: website rule (hotkeyOnly) silenced the automatic popup bundleID=\(app.bundleIdentifier ?? "unknown", privacy: .public) cached=true")
                    }
                    var updated = appPolicy.selectionPolicy
                    updated.hotkeyOnly = true
                    return updated
                }
                return appPolicy.selectionPolicy
            },
            allowCopyFallback: { [weak self] policy, _ in
                guard let self else { return false }
                return !policy.hotkeyOnly && self.settingsStore.get(.isAppEnabled)
            },
            ignoredWindowFrames: { [weak self] in
                self?.ownWindowFrames() ?? []
            },
            holdDuration: { [weak self] in
                guard let self, self.settingsStore.get(.isMouseHoldEnabled) else { return nil }
                let duration = self.settingsStore.get(.mouseHoldDuration)
                return duration > 0 ? duration : nil
            },
            isWindowChrome: { [weak self] point, pid in
                guard let self else { return false }
                let isChrome = await self.isPressOnWindowChrome(point, pid)
                if isChrome {
                    let bundleID = self.monitor.selectionSourceApp?.bundleIdentifier
                        ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                        ?? "unknown"
                    Log.selection.debug("monitor: skipped press on window chrome bundleID=\(bundleID, privacy: .public)")
                }
                return isChrome
            },
            enableAccessibility: { [weak self] app in
                self?.requestAppAccessibility(app)
            },
            admitsLocality: { [weak self] axBounds, gesture in
                guard let self else { return true }
                let screens = self.gestureScreens()
                switch gesture {
                case .drag(let from, let to):
                    return SelectionGestureLocality.admits(axBounds: axBounds, gesture: .drag(from: from, to: to), screens: screens)
                case .multiClick(let at, let clickCount) where clickCount == 2:
                    return SelectionGestureLocality.admits(axBounds: axBounds, gesture: .multiClick(at: at), screens: screens)
                default:
                    return true
                }
            },
            isEditableAtPoint: { [weak self] point, pid in
                await self?.isPressOverEditableText(point, pid) ?? false
            },
            canSnapshotPasteboard: { [weak self] in
                guard let self else { return false }
                if !self.canReadPasteboard {
                    self.notePasteboardAccessDenied()
                    return false
                }
                if !self.canSnapshotPasteboard {
                    self.noteSlowPasteboard()
                    return false
                }
                return true
            },
            isOverlayPresent: { [weak self] point in
                self?.isOverlayPresent(point) ?? false
            },
            onWillRetrieve: { [weak self] app, _, gesture in
                guard let self else { return }
                if case .mouseHold = gesture {
                    let policy = self.resolvedAppPolicy(for: app).policy
                    let task = self.preparePasteProbe?(app, policy)
                    self.activeHoldProbe = (self.monitor.pressGeneration, task)
                }
            },
            onGestureInvalidated: { [weak self] in
                guard let self else { return }
                self.activeGestureContext = nil
                self.activeHoldProbe = nil
                self.invalidatePageURLCache()
                self.clearSelection()
            },
            onSelectionCleared: { [weak self] in
                self?.clearSelection()
            },
            onNonTriggerKeyDown: { [weak self] _, flags in
                if !flags.intersection([.command, .control]).isEmpty {
                    self?.invalidatePageURLCache()
                }
            }
        )

        monitor.onEvent = { [weak self] event in
            guard let self else { return false }
            return await self.handleSelectionEvent(event)
        }
    }

    // MARK: - Lifecycle & Public API

    internal func start() {
        monitor.start()
    }

    internal func stop() {
        monitor.stop()
        activeGestureContext = nil
        activeHoldProbe = nil
    }

    public func clearSelection() {
        selectionGeneration = (selectionGeneration ?? 0) &+ 1
        latestSelection = nil
    }

    internal func cancelPendingSelection() {
        monitor.cancelPendingSelection()
    }

    public func currentSelection(for bundleID: String?) async -> (context: SelectionContext, canPaste: Bool?)? {
        if let debounceTask {
            _ = await debounceTask.value
        }
        return synchronousSelection(for: bundleID)
    }

    public func currentSelection(for app: AppIdentity) async -> (context: SelectionContext, canPaste: Bool?)? {
        if let debounceTask {
            _ = await debounceTask.value
        }
        return synchronousSelection(for: app)
    }

    public func synchronousSelection(for bundleID: String?) -> (context: SelectionContext, canPaste: Bool?)? {
        guard let latest = latestSelection,
              let targetBundle = bundleID,
              latest.context.sourceApp.bundleIdentifier == targetBundle else {
            return nil
        }
        guard now().timeIntervalSince(latest.context.timestamp) <= Constants.selectionMaxAge else {
            latestSelection = nil
            return nil
        }
        return latest
    }

    public func synchronousSelection(for app: AppIdentity) -> (context: SelectionContext, canPaste: Bool?)? {
        guard let latest = latestSelection else { return nil }
        if let targetPID = app.processIdentifier, let sourcePID = latest.context.sourceApp.processIdentifier {
            guard targetPID == sourcePID else { return nil }
        }
        guard app.isSameApp(as: latest.context.sourceApp) else { return nil }
        guard now().timeIntervalSince(latest.context.timestamp) <= Constants.selectionMaxAge else {
            latestSelection = nil
            return nil
        }
        return latest
    }

    // MARK: - Event & Probe Forwarding

    internal func handleMouseDown(at point: CGPoint) {
        monitor.handleMouseDown(at: point)
    }

    internal func handleMouseDragged(at point: CGPoint) {
        monitor.handleMouseDragged(at: point)
    }

    internal func handleMouseCancelled() {
        monitor.handleMouseCancelled()
    }

    internal func handleMouseUp(app: NSRunningApplication, cursor: CGPoint, clickCount: Int) {
        monitor.handleMouseUp(app: app, cursor: cursor, clickCount: clickCount)
    }

    internal func handleKeyDown(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        monitor.handleKeyDown(keyCode: keyCode, flags: flags)
    }

    internal func handleSelectionTrigger(isSelectAll: Bool) {
        monitor.handleSelectionTrigger(isSelectAll: isSelectAll)
    }

    internal func handleApplicationActivation(_ app: NSRunningApplication?) {
        monitor.handleApplicationActivation(app)
    }

    internal func shouldSuppress(for bundleID: String? = nil) -> Bool {
        if isSuppressed() { return true }
        let effectiveBundle = bundleID ?? frontmostAppProvider()?.bundleIdentifier
        return effectiveBundle.map { isSuppressedForApp($0) } ?? false
    }

    internal func websiteMode(for policy: AppPolicyContext, app: NSRunningApplication) async -> WebsiteRuleMode? {
        guard !policy.websiteRules.isEmpty, let url = await documentURLProvider(app) else { return nil }
        return policy.websiteMode(for: url)
    }

    internal func captureAutomaticCopy(
        _ request: CopyRequest,
        capture: @MainActor (CopyRequest) async -> SelectionResult? = { request in
            await AutomaticCopyCapture.capture(request: request)
        }
    ) async -> SelectionResult? {
        guard let source = monitor.selectionSourceApp, isSelectionSourceActive(source) else { return nil }
        return await capture(request)
    }

    internal func captureAutomaticCopyResponse(_ request: CopyRequest) async -> SelectionReadResponse {
        if Task.isCancelled { return .init(status: .cancelled) }
        guard let source = monitor.selectionSourceApp, isSelectionSourceActive(source) else {
            return .init(status: isSuppressed() ? .copyBlocked : .targetChanged)
        }
        guard canReadPasteboard else {
            notePasteboardAccessDenied()
            return .init(status: .copyBlocked)
        }
        guard canSnapshotPasteboard else {
            noteSlowPasteboard()
            return .init(status: .copyBlocked)
        }
        return await AutomaticCopyCapture.captureResponse(request: request)
    }

    // MARK: - Private Adapter Logic

    private var isPaused: Bool {
        settingsStore.get(.pauseUntilTimestamp) > now().timeIntervalSince1970
    }

    private var canReadPasteboard: Bool { !pasteboardAccess.deniesReads }
    private var canSnapshotPasteboard: Bool { PasteboardCopySafety.canSnapshot(fallbackPasteboard) }

    private func isOverOwnWindow(_ point: CGPoint) -> Bool {
        CocoaWindowFrameIndex(cocoaFrames: ownWindowFrames()).contains(cocoaPoint: point)
    }

    private func isSelectionSourceActive(_ app: NSRunningApplication) -> Bool {
        guard !Task.isCancelled, !isPaused, !shouldSuppress(for: app.bundleIdentifier),
              let frontmost = frontmostAppProvider() else { return false }
        return frontmost.processIdentifier == app.processIdentifier
    }

    private func notePasteboardAccessDenied() {
        guard !didReportPasteboardAccessDenied else { return }
        didReportPasteboardAccessDenied = true
        Log.selection.notice("automatic copy withheld: clipboard reads are denied by the system pasteboard access policy")
        onPasteboardAccessDenied?()
    }

    private func noteSlowPasteboard() {
        guard !didReportSlowPasteboard else { return }
        didReportSlowPasteboard = true
        let matched = PasteboardCopySafety.matchedSlowTypes(in: fallbackPasteboard)
            .map(\.rawValue)
            .joined(separator: ", ")
        Log.selection.notice("automatic copy withheld: clipboard declares a slow or lazy pasteboard type (\(matched, privacy: .public))")
    }

    private func recordRead(_ response: SelectionTriggerResponse) {
        lastReadResponse = response
        onReadOutcome?(response)
        if let traceID = response.traceID, response.status != .selection {
            Log.selection.debug("[Trace#\(traceID, privacy: .public)] monitor delivery outcome: \(response.status.rawValue, privacy: .public)")
        }
    }

    private func resolvedAppPolicy(for app: NSRunningApplication, generation: UInt64? = nil) -> (policy: AppPolicyContext, siteMode: WebsiteRuleMode?) {
        if let ctx = activeGestureContext, generation == nil || ctx.generation == generation {
            return (ctx.policy, ctx.siteMode)
        }
        return (policyResolver(AppIdentity(app)), nil)
    }

    private func handleSelectionEvent(_ event: SelectionEvent) async -> Bool {
        if Task.isCancelled || event.pressGeneration != monitor.pressGeneration {
            if event.response.status == .cancelled, event.response.result == nil, latestSelection == nil {
                recordRead(.init(status: .cancelled, traceID: event.response.traceID))
            }
            return false
        }
        let app = event.sourceApp
        let appIdentity = AppIdentity(app)
        let (policy, siteMode) = resolvedAppPolicy(for: app, generation: event.pressGeneration)

        if case .mouseHold = event.gesture {
            return await handleMouseHoldEvent(event, app: app, appIdentity: appIdentity, policy: policy)
        }

        guard isSelectionSourceActive(app) else {
            recordRead(.init(status: Task.isCancelled ? .cancelled : .targetChanged, traceID: event.response.traceID))
            return false
        }
        guard let result = event.response.result else {
            recordRead(.init(status: event.response.status, traceID: event.response.traceID))
            latestSelection = nil
            return false
        }
        let text = result.formattedText
        guard TextSanitizer.isSubstantial(text), text.utf8.count <= Constants.maxTextLength else {
            recordRead(.init(status: text.utf8.count > Constants.maxTextLength ? .tooLarge : .noSelection, traceID: event.response.traceID))
            latestSelection = nil
            return false
        }

        let siteHotkeyOnly = siteMode == .hotkeyOnly
        let presents = event.shouldPresent && !siteHotkeyOnly
        let capturedContext = SelectionContext(
            text: text,
            sourceApp: appIdentity,
            cursorPosition: event.anchor,
            mouseDownLocation: event.mouseDownPoint,
            selectionBounds: result.bounds,
            timestamp: now(),
            appPolicy: policy,
            html: result.html,
            rtf: result.rtf,
            flavors: result.flavors,
            selectionGeneration: selectionGeneration,
            isEditable: event.response.isEditable,
            usedKeyboardCopy: result.strategy == .keyboardCopy,
            pasteTargetAvailable: nil,
            traceID: event.response.traceID
        )

        let pasteProbeTask = presents ? preparePasteProbe?(app, policy) : nil
        let canPaste = await pasteProbeTask?.value
        guard isSelectionSourceActive(app) else {
            recordRead(.init(status: Task.isCancelled ? .cancelled : .targetChanged, traceID: event.response.traceID))
            return false
        }
        let context = capturedContext.with(pasteTargetAvailable: canPaste)
        if presents {
            prewarmInlineActions(for: context)
            await InlineResultEvaluator.shared.awaitPrewarmed(timeout: 0.025)
        }
        guard !Task.isCancelled, isSelectionSourceActive(app) else {
            recordRead(.init(status: Task.isCancelled ? .cancelled : .targetChanged, traceID: event.response.traceID))
            return false
        }
        latestSelection = (context, canPaste)
        recordRead(.init(
            context: context,
            canPaste: canPaste,
            status: presents ? .selection : .policyBlocked,
            traceID: event.response.traceID
        ))
        if presents, !policy.hotkeyOnly, settingsStore.get(.isAppEnabled) {
            onSelection?(context, canPaste)
            return true
        } else {
            Log.selection.debug("[Trace#\(event.response.traceID ?? 0, privacy: .public)] presentation blocked hotkeyOnly=\(policy.hotkeyOnly, privacy: .public) enabled=\(self.settingsStore.get(.isAppEnabled), privacy: .public)")
            return false
        }
    }

    private func handleMouseHoldEvent(
        _ event: SelectionEvent,
        app: NSRunningApplication,
        appIdentity: AppIdentity,
        policy: AppPolicyContext
    ) async -> Bool {
        let read = event.response
        let probeTask: Task<Bool?, Never>?
        if let active = activeHoldProbe, active.generation == event.pressGeneration {
            probeTask = active.task
            activeHoldProbe = nil
        } else {
            probeTask = nil
        }

        if read.status == .targetChanged || read.status == .cancelled || read.status == .policyBlocked {
            recordRead(.init(status: read.status, traceID: read.traceID))
            return false
        }
        recordRead(.init(status: read.status, traceID: read.traceID))

        var retrievedText = ""
        var selectionBounds: CGRect?
        var selectionHTML: String?
        var selectionRTF: String?
        var selectionFlavors: [PasteboardFlavor] = []
        var isClipboardFallback = false

        if let result = read.result {
            retrievedText = result.formattedText
            selectionBounds = result.bounds
            selectionHTML = result.html
            selectionRTF = result.rtf
            selectionFlavors = result.flavors
        }

        let canPaste = await probeTask?.value
        guard isSelectionSourceActive(app) else {
            recordRead(.init(status: Task.isCancelled ? .cancelled : .targetChanged, traceID: read.traceID))
            return false
        }

        if retrievedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if !canReadPasteboard {
                notePasteboardAccessDenied()
                Log.selection.debug("monitor: hold clipboard fallback skipped, pasteboard reads are denied")
            } else {
                let isEditableContext = isOverOwnWindow(event.anchor)
                    ? false
                    : await monitor.hooks.isEditableAtPoint(event.anchor, app.processIdentifier)
                guard isSelectionSourceActive(app) else {
                    recordRead(.init(status: Task.isCancelled ? .cancelled : .targetChanged, traceID: read.traceID))
                    return false
                }
                if isEditableContext && canPaste != false,
                   let clipboard = fallbackPasteboard.string(forType: .string),
                   !clipboard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Log.selection.debug("monitor: hold falling back to clipboard for \(appIdentity.bundleIdentifier ?? "unknown", privacy: .public); cursor=\(event.cursor.rawValue, privacy: .public)")
                    retrievedText = clipboard
                    isClipboardFallback = true
                } else {
                    Log.selection.debug("monitor: hold clipboard fallback skipped for \(appIdentity.bundleIdentifier ?? "unknown", privacy: .public); pressOverEditable=\(isEditableContext, privacy: .public), isEditable=\(read.isEditable, privacy: .public), cursor=\(event.cursor.rawValue, privacy: .public), canPaste=\(String(describing: canPaste), privacy: .public)")
                }
            }
        }

        guard !Task.isCancelled else { return false }
        guard TextSanitizer.isSubstantial(retrievedText),
              retrievedText.utf8.count <= Constants.maxTextLength else {
            recordRead(.init(status: retrievedText.utf8.count > Constants.maxTextLength ? .tooLarge : read.status, traceID: read.traceID))
            return false
        }

        let context = SelectionContext(
            text: retrievedText,
            sourceApp: appIdentity,
            cursorPosition: event.anchor,
            mouseDownLocation: event.mouseDownPoint,
            selectionBounds: selectionBounds,
            timestamp: now(),
            appPolicy: policy,
            isClipboardFallback: isClipboardFallback,
            html: selectionHTML,
            rtf: selectionRTF,
            flavors: selectionFlavors,
            selectionGeneration: selectionGeneration,
            isEditable: read.isEditable,
            usedKeyboardCopy: read.result?.strategy == .keyboardCopy,
            pasteTargetAvailable: canPaste,
            traceID: read.traceID
        )
        guard !Task.isCancelled else { return false }
        guard isSelectionSourceActive(app) else {
            recordRead(.init(status: Task.isCancelled ? .cancelled : .targetChanged, traceID: read.traceID))
            return false
        }
        prewarmInlineActions(for: context)
        await InlineResultEvaluator.shared.awaitPrewarmed(timeout: 0.025)
        guard isSelectionSourceActive(app) else {
            recordRead(.init(status: Task.isCancelled ? .cancelled : .targetChanged, traceID: read.traceID))
            return false
        }
        guard monitor.pressGeneration == event.pressGeneration else {
            recordRead(.init(status: .cancelled, traceID: read.traceID))
            return false
        }
        latestSelection = (context, canPaste)
        recordRead(.init(
            context: context,
            canPaste: canPaste,
            status: isClipboardFallback ? .clipboardFallback : .selection,
            retrievalStatus: read.status,
            traceID: read.traceID
        ))
        onSelection?(context, canPaste)
        return true
    }

    private func prewarmInlineActions(for context: SelectionContext) {
        let actionContext = ActionContext(selection: context, modifiers: [])
        let catalog = ActionCoordinator.shared.searchCatalog(for: actionContext)
        PopupSearchView.prewarmIndex(catalog: catalog)
        let inlineActions = catalog.filter { $0.chrome.isInlineResult }
        if !inlineActions.isEmpty {
            InlineResultEvaluator.shared.prewarm(actions: inlineActions, context: actionContext)
        }
    }
}
