// MacSelectionMonitor.swift
// OpenClip
//
// Thin OpenClip adapter over OpenSelection's SelectionCenter.events(...), wiring SettingsStore,
// RuleEngine, website rules, PasteAvailabilityProbe, InlineResultEvaluator prewarming,
// selection caching, and hold clipboard fallback.
import AppKit
import CoreGraphics
import Core
import OpenSelection
import OpenSelectionCore

@MainActor
internal final class MacSelectionMonitor: SelectionMonitoring {
    internal struct HoldTargetState: Sendable {
        let isEditable: Bool?
        let canPaste: Bool?
    }

    internal private(set) var selectionGeneration: UInt64? = 0
    internal private(set) var lastReadResponse: SelectionTriggerResponse?
    internal var onReadOutcome: ((SelectionTriggerResponse) -> Void)?

    internal var onSelection: ((SelectionContext, Bool?) -> Void)?
    internal var onSelectionWithPrewarm: ((SelectionContext, Bool?, PopupPrewarmHandoff?) -> Void)?
    internal var preparePasteProbe: ((NSRunningApplication, AppPolicyContext) -> Task<Bool?, Never>?)?
    public internal(set) var latestSelection: (context: SelectionContext, canPaste: Bool?)?

    internal var onPasteboardAccessDenied: (@MainActor () -> Void)?
    private var didReportPasteboardAccessDenied = false
    private let settingsStore: SettingsStore
    private let selectionCenter: SelectionCenter
    internal var fallbackPasteboard: NSPasteboard = .general

    private var streamTask: Task<Void, Never>?
    private var activeEventTask: Task<Void, Never>?
    private var settingsObserver: NSObjectProtocol?
    private var enabledStateObserver: NSObjectProtocol?
    private var isStarted = false
    private var activeGestures: Set<GestureOption> = []
    private var activeGestureContext: (app: TargetApp, policy: AppPolicyContext, siteMode: WebsiteRuleMode?)?
    private var gestureGeneration: UInt64 = 0

    // MARK: - Injectable Seams

    internal var frontmostAppProvider: @MainActor () -> NSRunningApplication? = {
        NSWorkspace.shared.frontmostApplication
    }
    internal var focusedAppProvider: @MainActor () async -> NSRunningApplication? = {
        await SelectionCenter.focusedApplication()
    }
    internal var currentMouseLocation: @MainActor () -> CGPoint = {
        NSEvent.mouseLocation
    }
    internal var now: @MainActor () -> Date = { Date() }
    internal var isSuppressed: @MainActor () -> Bool = { false }
    internal var isSuppressedForApp: @MainActor (String?) -> Bool = { _ in false }
    internal var isExcludedBundle: @MainActor (String?) -> Bool = { bundleID in
        guard let bundleID else { return false }
        return AppFilter.isExcluded(bundleID: bundleID)
    }
    internal var ownWindowFrames: @MainActor () -> [CGRect] = {
        MacSelectionMonitor.visibleOwnWindowFrames()
    }
    internal var policyResolver: @MainActor (TargetApp) -> AppPolicyContext = { app in
        RuleEngine.shared.resolvePolicies(for: app)
    }
    internal var documentURLProvider: @MainActor (NSRunningApplication) async -> URL?
    internal var targetProbe: @MainActor (NSRunningApplication, CGPoint?) async -> HoldTargetState
    internal var pasteboardAccessProvider: @MainActor () -> PasteboardAccess = {
        Permissions.current.pasteboard
    }
    internal var eventStreamFactory: (
        @MainActor (
            Set<GestureOption>,
            Bool,
            @escaping @MainActor () -> Bool,
            @escaping @MainActor (TargetApp) -> Bool,
            (@MainActor (NSRunningApplication, TargetApp) async -> AppRule?)?
        ) -> AsyncStream<SelectionEvent>
    )?

    internal static func visibleOwnWindowFrames() -> [CGRect] {
        NSApp.windows
            .filter { $0.isVisible && $0.isOnActiveSpace && !$0.frame.isEmpty && $0.level > .normal }
            .map(\.frame)
    }

    // MARK: - Initialization

    internal init(
        settingsStore: SettingsStore = DefaultSettingsStore.shared,
        selectionCenter: SelectionCenter? = nil
    ) {
        let center = selectionCenter ?? AppSelectionCenter.shared
        self.settingsStore = settingsStore
        self.selectionCenter = center
        self.documentURLProvider = { app in
            guard BrowserClassifier.isBrowser(bundleIdentifier: app.bundleIdentifier) else { return nil }
            return await BrowserDocumentURL.shared.focusedDocumentURL(for: app)
        }
        self.targetProbe = { app, point in
            let pid = app.processIdentifier
            guard pid > 0, !app.isTerminated else {
                return HoldTargetState(isEditable: nil, canPaste: nil)
            }
            async let editableTask: Bool? = if let point {
                await FocusedEditabilityProbe.shared.isEditable(at: point, pid: pid)
            } else {
                await FocusedEditabilityProbe.shared.probe(pid: pid)
            }
            async let pasteTask: Bool? = PasteAvailabilityProbe.liveCanPaste(in: app)
            return await HoldTargetState(isEditable: editableTask, canPaste: pasteTask)
        }
    }

    // MARK: - Lifecycle & Public API

    private var desiredGestures: Set<GestureOption> {
        var gestures: Set<GestureOption> = []
        if settingsStore.get(.isAppEnabled) {
            gestures.formUnion([.drag, .multiClick, .keyboard])
        }
        if settingsStore.get(.isMouseHoldEnabled) {
            let duration = settingsStore.get(.mouseHoldDuration)
            if duration > 0 {
                gestures.insert(.hold(duration: duration))
            }
        }
        return gestures
    }

    internal func start() {
        guard !isStarted else { return }
        isStarted = true
        let gestures = desiredGestures
        if !gestures.isEmpty {
            startEventStream(gestures: gestures)
        } else {
            activeGestures = []
            clearSelection()
        }
        if settingsObserver == nil {
            settingsObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.restartStreamIfGesturesChanged()
                }
            }
        }
        if enabledStateObserver == nil {
            enabledStateObserver = NotificationCenter.default.addObserver(
                forName: .openClipEnabledStateChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleEnabledStateChanged()
                }
            }
        }
    }

    private func handleEnabledStateChanged() {
        guard isStarted else { return }
        if !settingsStore.get(.isAppEnabled) {
            clearSelection()
        }
        restartStreamIfGesturesChanged()
    }

    private func restartStreamIfGesturesChanged() {
        guard isStarted else { return }
        let updated = desiredGestures
        guard updated != activeGestures else { return }
        streamTask?.cancel()
        streamTask = nil
        activeEventTask?.cancel()
        activeEventTask = nil
        activeGestureContext = nil
        guard !updated.isEmpty else {
            activeGestures = []
            clearSelection()
            return
        }
        if !settingsStore.get(.isAppEnabled) {
            clearSelection()
        }
        startEventStream(gestures: updated)
    }

    private func startEventStream(gestures: Set<GestureOption>) {
        guard !gestures.isEmpty else {
            activeGestures = []
            return
        }
        activeGestures = gestures
        let shouldMonitor: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return !self.isPaused && !self.isSuppressed()
        }
        let shouldCapture: @MainActor (TargetApp) -> Bool = { [weak self] targetApp in
            self?.shouldCaptureTarget(targetApp) ?? false
        }
        let ruleResolver: @MainActor (NSRunningApplication, TargetApp) async -> AppRule? = { [weak self] app, targetApp in
            guard let self else { return nil }
            return await self.resolveSelectionRule(for: app, targetApp: targetApp)
        }

        let stream = eventStreamFactory?(gestures, true, shouldMonitor, shouldCapture, ruleResolver)
            ?? selectionCenter.events(
                on: gestures,
                ignoreOwnProcess: true,
                shouldMonitor: shouldMonitor,
                shouldCapture: shouldCapture,
                rule: ruleResolver
            )

        streamTask = Task { @MainActor [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { break }
                self.activeEventTask?.cancel()
                self.gestureGeneration &+= 1
                let expectedGeneration = self.gestureGeneration
                if case .empty = event.outcome, case .programmatic = event.gesture {
                    self.clearSelection()
                    BrowserDocumentURL.shared.clearCache()
                    self.activeGestureContext = nil
                    continue
                }
                let task = Task { @MainActor [weak self] in
                    _ = await self?.processEvent(event, expectedGeneration: expectedGeneration)
                }
                self.activeEventTask = task
            }
        }
    }

    internal func stop() {
        isStarted = false
        activeGestures = []
        streamTask?.cancel()
        streamTask = nil
        activeEventTask?.cancel()
        activeEventTask = nil
        activeGestureContext = nil
        BrowserDocumentURL.shared.clearCache()
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
            self.settingsObserver = nil
        }
        if let enabledStateObserver {
            NotificationCenter.default.removeObserver(enabledStateObserver)
            self.enabledStateObserver = nil
        }
    }

    public func clearSelection() {
        selectionGeneration = (selectionGeneration ?? 0) &+ 1
        latestSelection = nil
        BrowserDocumentURL.shared.clearCache()
    }

    internal func cancelPendingSelection() {
        gestureGeneration &+= 1
        activeEventTask?.cancel()
        activeEventTask = nil
        activeGestureContext = nil
    }

    public func currentSelection(for bundleID: String?) async -> (context: SelectionContext, canPaste: Bool?)? {
        if let activeEventTask {
            _ = await activeEventTask.value
        }
        return synchronousSelection(for: bundleID)
    }

    public func currentSelection(for app: TargetApp) async -> (context: SelectionContext, canPaste: Bool?)? {
        if let activeEventTask {
            _ = await activeEventTask.value
        }
        return synchronousSelection(for: app)
    }

    public func synchronousSelection(for bundleID: String?) -> (context: SelectionContext, canPaste: Bool?)? {
        guard let latest = latestSelection,
              let targetBundle = bundleID,
              latest.context.sourceApp.bundleID == targetBundle else {
            return nil
        }
        guard now().timeIntervalSince(latest.context.timestamp) <= Constants.selectionMaxAge else {
            latestSelection = nil
            return nil
        }
        return latest
    }

    public func synchronousSelection(for app: TargetApp) -> (context: SelectionContext, canPaste: Bool?)? {
        guard let latest = latestSelection else { return nil }
        if let targetPID = app.pid, let sourcePID = latest.context.sourceApp.pid {
            guard targetPID == sourcePID else { return nil }
        }
        guard app.isSameApp(as: latest.context.sourceApp) else { return nil }
        guard now().timeIntervalSince(latest.context.timestamp) <= Constants.selectionMaxAge else {
            latestSelection = nil
            return nil
        }
        return latest
    }

    // MARK: - Policy & Website Rules

    internal func shouldSuppress(for bundleID: String? = nil) -> Bool {
        if isSuppressed() { return true }
        let effectiveBundle = bundleID ?? frontmostAppProvider()?.bundleIdentifier
        return effectiveBundle.map { isSuppressedForApp($0) } ?? false
    }

    internal func websiteMode(for policy: AppPolicyContext, app: NSRunningApplication) async -> WebsiteRuleMode? {
        guard !policy.websiteRules.isEmpty, let url = await documentURLProvider(app) else { return nil }
        return policy.websiteMode(for: url)
    }

    internal func resolveSelectionRule(for app: NSRunningApplication, targetApp: TargetApp) async -> AppRule? {
        let appPolicy = policyResolver(targetApp)
        guard !appPolicy.disabled else {
            activeGestureContext = (targetApp, appPolicy, nil)
            return AppRule(isDisabled: true)
        }
        let siteMode = await websiteMode(for: appPolicy, app: app)
        activeGestureContext = (targetApp, appPolicy, siteMode)
        if siteMode == .disabled {
            Log.selection.debug("monitor: website rule (disabled) blocked passive selection bundleID=\(app.bundleIdentifier ?? "unknown", privacy: .public)")
            return AppRule(isDisabled: true)
        }
        if siteMode == .hotkeyOnly || appPolicy.hotkeyOnly || !settingsStore.get(.isAppEnabled) {
            if siteMode == .hotkeyOnly {
                Log.selection.debug("monitor: website rule (hotkeyOnly) silenced automatic popup bundleID=\(app.bundleIdentifier ?? "unknown", privacy: .public)")
            }
            let nonIntrusive = appPolicy.capture.allowed.intersection(.nonIntrusive)
            return AppRule(
                capture: CapturePolicy(allowed: nonIntrusive, preferCopy: false),
                gate: appPolicy.gate.openSelectionGate,
                isDisabled: false
            )
        }
        return appPolicy.selectionRule
    }

    // MARK: - Event Handling

    @discardableResult
    internal func processEvent(_ event: SelectionEvent, expectedGeneration: UInt64? = nil) async -> Bool {
        let targetGeneration = expectedGeneration ?? gestureGeneration
        let frontApp = frontmostAppProvider()
        let app = frontApp.flatMap { TargetApp($0).isSameApp(as: event.app) ? $0 : nil }
            ?? event.app.pid.flatMap { NSRunningApplication(processIdentifier: $0) }

        let resolved = await resolvedPolicy(for: event.app, runningApp: app)
        guard !Task.isCancelled, gestureGeneration == targetGeneration else {
            return false
        }
        let policy = resolved.policy
        let siteMode = resolved.siteMode

        if case .hold = event.gesture {
            return await handleMouseHoldEvent(
                event,
                app: app,
                policy: policy,
                siteMode: siteMode,
                expectedGeneration: targetGeneration
            )
        }

        if policy.disabled || siteMode == .disabled {
            clearSelection()
            recordRead(.init(status: .policyBlocked, blockReason: .ruleDisabled))
            return false
        }

        if case .blocked(.pasteboardDenied) = event.outcome {
            notePasteboardAccessDenied()
        }

        if !(await isSelectionSourceActive(event.app)) {
            recordRead(.init(status: Task.isCancelled ? .cancelled : .targetChanged))
            return false
        }

        guard case .selected(let selection) = event.outcome else {
            let blockReason: BlockReason? = if case .blocked(let reason) = event.outcome { reason } else { nil }
            recordRead(.init(status: SelectionTriggerStatus(outcome: event.outcome), blockReason: blockReason))
            latestSelection = nil
            return false
        }

        guard Constants.isSubstantialText(selection.text),
              selection.text.utf8.count <= Constants.maxTextLength else {
            let status: SelectionTriggerStatus = selection.text.utf8.count > Constants.maxTextLength ? .tooLarge : .noSelection
            recordRead(.init(status: status))
            latestSelection = nil
            return false
        }

        let presents = siteMode != .hotkeyOnly && !policy.hotkeyOnly && settingsStore.get(.isAppEnabled)
        let canPaste: Bool? = if presents, let app {
            await preparePasteProbe?(app, policy)?.value
        } else {
            nil
        }

        guard !Task.isCancelled, gestureGeneration == targetGeneration else {
            recordRead(.init(status: .cancelled))
            return false
        }

        if !(await isSelectionSourceActive(event.app)) {
            recordRead(.init(status: Task.isCancelled ? .cancelled : .targetChanged))
            return false
        }

        let rtfString = selection.rich?.rtf.flatMap(RichTextCoding.string(from:))
        let context = SelectionContext(
            text: selection.text,
            sourceApp: event.app,
            cursorPosition: event.anchor,
            mouseDownLocation: event.origin,
            selectionBounds: selection.bounds,
            timestamp: now(),
            appPolicy: policy,
            html: selection.rich?.html,
            rtf: rtfString,
            flavors: selection.rich?.flavors ?? [],
            selectionGeneration: selectionGeneration,
            isEditable: selection.isEditable,
            usedKeyboardCopy: selection.source == .copy && policy.usesKeyboardCopySurface(for: event.app),
            pasteTargetAvailable: canPaste
        )

        var prewarm: PopupPrewarmHandoff?
        if presents {
            prewarm = prewarmInlineActions(for: context)
            await InlineResultEvaluator.shared.awaitPrewarmed(timeout: 0.025)
        }
        guard !Task.isCancelled, gestureGeneration == targetGeneration else {
            recordRead(.init(status: .cancelled))
            return false
        }
        if !(await isSelectionSourceActive(event.app)) {
            recordRead(.init(status: .targetChanged))
            return false
        }

        latestSelection = (context, canPaste)
        recordRead(.init(
            context: context,
            canPaste: canPaste,
            status: presents ? .selection : .policyBlocked
        ))

        if presents {
            emitSelection(context, canPaste: canPaste, prewarm: prewarm)
            return true
        }
        Log.selection.debug("presentation blocked hotkeyOnly=\(policy.hotkeyOnly, privacy: .public) enabled=\(self.settingsStore.get(.isAppEnabled), privacy: .public)")
        return false
    }

    private func handleMouseHoldEvent(
        _ event: SelectionEvent,
        app: NSRunningApplication?,
        policy: AppPolicyContext,
        siteMode: WebsiteRuleMode?,
        expectedGeneration: UInt64
    ) async -> Bool {
        if policy.disabled || siteMode == .disabled || siteMode == .hotkeyOnly || policy.hotkeyOnly {
            recordRead(.init(status: .policyBlocked))
            return false
        }

        if case .blocked(.pasteboardDenied) = event.outcome {
            notePasteboardAccessDenied()
        }

        if case .failed(let reason) = event.outcome, reason == .targetChanged || reason == .cancelled {
            recordRead(.init(status: SelectionTriggerStatus(outcome: event.outcome)))
            return false
        }

        if !(await isSelectionSourceActive(event.app)) {
            recordRead(.init(status: Task.isCancelled ? .cancelled : .targetChanged))
            return false
        }

        var retrievedText = ""
        var selectionBounds: CGRect?
        var selectionHTML: String?
        var selectionRTF: String?
        var selectionFlavors: [PasteboardFlavor] = []
        var isEditable = false
        var usedKeyboardCopy = false
        var isClipboardFallback = false

        if case .selected(let selection) = event.outcome {
            retrievedText = selection.text
            selectionBounds = selection.bounds
            selectionHTML = selection.rich?.html
            selectionRTF = selection.rich?.rtf.flatMap(RichTextCoding.string(from:))
            selectionFlavors = selection.rich?.flavors ?? []
            isEditable = selection.isEditable
            usedKeyboardCopy = selection.source == .copy && policy.usesKeyboardCopySurface(for: event.app)
        }

        var canPaste: Bool? = if let app {
            await preparePasteProbe?(app, policy)?.value
        } else {
            nil
        }

        guard !Task.isCancelled, gestureGeneration == expectedGeneration else {
            recordRead(.init(status: .cancelled))
            return false
        }

        if !(await isSelectionSourceActive(event.app)) {
            recordRead(.init(status: Task.isCancelled ? .cancelled : .targetChanged))
            return false
        }

        if retrievedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if pasteboardAccessProvider() == .denied {
                notePasteboardAccessDenied()
                Log.selection.debug("monitor: hold clipboard fallback skipped, pasteboard reads are denied")
            } else if let app, !isOverOwnWindow(event.anchor), shouldCaptureTarget(event.app) {
                let target = await targetProbe(app, event.anchor)
                guard !Task.isCancelled, gestureGeneration == expectedGeneration else {
                    recordRead(.init(status: .cancelled))
                    return false
                }
                if !(await isSelectionSourceActive(event.app)) {
                    recordRead(.init(status: Task.isCancelled ? .cancelled : .targetChanged))
                    return false
                }
                if canPaste == nil {
                    canPaste = PasteAvailability.effective(policy: policy, probe: target.canPaste)
                }
                if target.isEditable == true && canPaste != false,
                   let clipboard = fallbackPasteboard.string(forType: .string),
                   !clipboard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Log.selection.debug("monitor: hold falling back to clipboard for \(event.app.bundleID ?? "unknown", privacy: .public)")
                    retrievedText = clipboard
                    isClipboardFallback = true
                    isEditable = true
                }
            }
        }

        guard !Task.isCancelled else { return false }
        let retrievalStatus = SelectionTriggerStatus(outcome: event.outcome)
        let blockReason: BlockReason? = if case .blocked(let reason) = event.outcome { reason } else { nil }
        guard Constants.isSubstantialText(retrievedText),
              retrievedText.utf8.count <= Constants.maxTextLength else {
            let status: SelectionTriggerStatus = retrievedText.utf8.count > Constants.maxTextLength ? .tooLarge : retrievalStatus
            recordRead(.init(status: status, blockReason: status == retrievalStatus ? blockReason : nil))
            return false
        }

        let context = SelectionContext(
            text: retrievedText,
            sourceApp: event.app,
            cursorPosition: event.anchor,
            mouseDownLocation: event.origin,
            selectionBounds: selectionBounds,
            timestamp: now(),
            appPolicy: policy,
            isClipboardFallback: isClipboardFallback,
            html: selectionHTML,
            rtf: selectionRTF,
            flavors: selectionFlavors,
            selectionGeneration: selectionGeneration,
            isEditable: isEditable,
            usedKeyboardCopy: usedKeyboardCopy,
            pasteTargetAvailable: canPaste
        )

        if !(await isSelectionSourceActive(event.app)) {
            recordRead(.init(status: Task.isCancelled ? .cancelled : .targetChanged))
            return false
        }

        let prewarm = prewarmInlineActions(for: context)
        await InlineResultEvaluator.shared.awaitPrewarmed(timeout: 0.025)

        guard !Task.isCancelled, gestureGeneration == expectedGeneration else {
            recordRead(.init(status: .cancelled))
            return false
        }
        if !(await isSelectionSourceActive(event.app)) {
            recordRead(.init(status: Task.isCancelled ? .cancelled : .targetChanged))
            return false
        }

        latestSelection = (context, canPaste)
        recordRead(.init(
            context: context,
            canPaste: canPaste,
            status: isClipboardFallback ? .clipboardFallback : .selection,
            retrievalStatus: retrievalStatus
        ))
        emitSelection(context, canPaste: canPaste, prewarm: prewarm)
        return true
    }

    // MARK: - Private Helpers

    internal func shouldCaptureTarget(_ targetApp: TargetApp) -> Bool {
        if let bundleID = targetApp.bundleID, isExcludedBundle(bundleID) {
            return false
        }
        guard !isPaused && !shouldSuppress(for: targetApp.bundleID) else {
            return false
        }
        let policy = policyResolver(targetApp)
        guard !policy.disabled, !policy.hotkeyOnly else { return false }
        if !policy.websiteRules.isEmpty,
           BrowserClassifier.isBrowser(bundleIdentifier: targetApp.bundleID) {
            let runningApp = targetApp.pid.flatMap { NSRunningApplication(processIdentifier: $0) }
                ?? frontmostAppProvider().flatMap { TargetApp($0).isSameApp(as: targetApp) ? $0 : nil }
            if let runningApp,
               case .some(let cachedURL) = BrowserDocumentURL.shared.cachedDocumentURL(for: runningApp),
               WebsitePolicyGate.blocksPassiveCapture(url: cachedURL, policy: policy) {
                return false
            }
        }
        return true
    }

    private var isPaused: Bool {
        settingsStore.get(.pauseUntilTimestamp) > now().timeIntervalSince1970
    }

    private func isOverOwnWindow(_ point: CGPoint) -> Bool {
        ownWindowFrames().contains { $0.contains(point) }
    }

    private func isSelectionSourceActive(_ targetApp: TargetApp) async -> Bool {
        guard !Task.isCancelled, !isPaused, !shouldSuppress(for: targetApp.bundleID),
              let frontmost = frontmostAppProvider() else { return false }
        let frontmostMatches: Bool
        if let pid = targetApp.pid {
            frontmostMatches = frontmost.processIdentifier == pid
        } else {
            frontmostMatches = TargetApp(frontmost).isSameApp(as: targetApp)
        }
        if frontmostMatches { return true }
        guard let focused = await focusedAppProvider() else { return false }
        guard !Task.isCancelled, !isPaused, !shouldSuppress(for: targetApp.bundleID),
              frontmostAppProvider() != nil else { return false }
        if let pid = targetApp.pid {
            return focused.processIdentifier == pid
        }
        return TargetApp(focused).isSameApp(as: targetApp)
    }

    private func notePasteboardAccessDenied() {
        guard !didReportPasteboardAccessDenied else { return }
        didReportPasteboardAccessDenied = true
        Log.selection.notice("automatic copy withheld: clipboard reads are denied by the system pasteboard access policy")
        onPasteboardAccessDenied?()
    }

    private func recordRead(_ response: SelectionTriggerResponse) {
        lastReadResponse = response
        onReadOutcome?(response)
        guard response.status != .selection else { return }
        if let traceID = response.traceID {
            let reasonSuffix = response.blockReason.map { " (reason=\($0.rawValue))" } ?? ""
            Log.selection.debug("[Trace#\(traceID, privacy: .public)] monitor delivery outcome: \(response.status.rawValue, privacy: .public)\(reasonSuffix, privacy: .public)")
        } else if let blockReason = response.blockReason {
            Log.selection.debug("monitor delivery outcome: \(response.status.rawValue, privacy: .public) (reason=\(blockReason.rawValue, privacy: .public))")
        }
    }

    private func resolvedPolicy(
        for targetApp: TargetApp,
        runningApp: NSRunningApplication?
    ) async -> (policy: AppPolicyContext, siteMode: WebsiteRuleMode?) {
        if let cached = activeGestureContext {
            activeGestureContext = nil
            if cached.app.isSameApp(as: targetApp) {
                return (cached.policy, cached.siteMode)
            }
        }
        let policy = policyResolver(targetApp)
        let siteMode = if let runningApp {
            await websiteMode(for: policy, app: runningApp)
        } else {
            WebsiteRuleMode?.none
        }
        return (policy, siteMode)
    }

    private func emitSelection(_ context: SelectionContext, canPaste: Bool?, prewarm: PopupPrewarmHandoff?) {
        if let onSelectionWithPrewarm {
            onSelectionWithPrewarm(context, canPaste, prewarm)
        } else {
            onSelection?(context, canPaste)
        }
    }

    private func prewarmInlineActions(for context: SelectionContext) -> PopupPrewarmHandoff {
        let actionContext = ActionContext(selection: context, modifiers: [])
        let catalog = ActionCoordinator.shared.searchCatalog(for: actionContext)
        PopupSearchView.prewarmIndex(catalog: catalog)
        let inlineActions = catalog.filter { $0.chrome.isInlineResult }
        if !inlineActions.isEmpty {
            InlineResultEvaluator.shared.prewarm(actions: inlineActions, context: actionContext)
        }
        return PopupPrewarmHandoff(
            selectionText: context.text,
            sourceBundleID: context.sourceApp.bundleID,
            pasteTargetAvailable: context.pasteTargetAvailable,
            visibilityMemo: actionContext.visibilityMemo,
            searchCatalog: catalog
        )
    }
}
