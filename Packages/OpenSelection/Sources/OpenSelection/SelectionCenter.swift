// SelectionCenter.swift
// OpenSelection
//
// Stateful, per-instance entry point for selection capture, live gesture streaming,
// selection replacement, and serialized pasteboard leases.
public import AppKit
internal import CoreGraphics
public import Foundation
public import OpenSelectionCore

@MainActor
public final class SelectionCenter {
    public struct Configuration: @unchecked Sendable, Equatable {
        public var timeout: TimeInterval = 0.5
        public var maxTextLength: Int = 10_485_760
        public var excludedBundleIDs: Set<String> = AppRules.defaultExcludedBundleIDs
        public var pasteboard: NSPasteboard = .general

        public init(
            timeout: TimeInterval = 0.5,
            maxTextLength: Int = 10_485_760,
            excludedBundleIDs: Set<String> = AppRules.defaultExcludedBundleIDs,
            pasteboard: NSPasteboard = .general
        ) {
            self.timeout = timeout
            self.maxTextLength = maxTextLength
            self.excludedBundleIDs = excludedBundleIDs
            self.pasteboard = pasteboard
        }

        public static let `default` = Configuration()

        internal var internalConfiguration: InternalConfiguration {
            InternalConfiguration(
                axReadTimeout: timeout,
                pasteboard: pasteboard,
                pasteProbeTimeout: min(timeout, 0.4),
                maxTextLength: maxTextLength,
                excludedBundleIDs: excludedBundleIDs
            )
        }
    }

    public let configuration: Configuration
    public let rules: AppRules

    private let diagnostics: (any DiagnosticSink)?
    private let internalConfig: InternalConfiguration
    private let pasteboardCoordinator: PasteboardCoordinator
    private let menuProbe: CopyMenuProbe
    private let electronEnabler: ElectronAccessibilityEnabler
    private let pasteboardAccess: PasteboardAccessPolicy
    private let replacer: SelectionReplacer

    // Injectable test seams (internal)
    internal var frontmostAppProvider: @MainActor () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
    internal var focusedAppProvider: @MainActor () async -> NSRunningApplication? = {
        await FocusedAppIdentity.resolveFocusedApplication()
    }
    internal var cursorProvider: @MainActor () -> SelectionCursor = { CursorClassifier.current }
    internal var inspectProvider: SelectionRetrievalCoordinator.TargetProvider?
    internal var scriptRunner: SelectionRetrievalCoordinator.ScriptRunner = SelectionRetrievalCoordinator.defaultScriptRunner
    internal var overlayChecker: (@MainActor (CopyTriggerGate.Intent) -> Bool)?
    internal var waitForModifiersProvider: (@MainActor @Sendable () async -> Void)?
    internal var postKeyProvider: (@MainActor @Sendable (CGKeyCode, CGEventFlags) -> Void)?

    public init(
        configuration: Configuration = .default,
        rules: AppRules = .builtIn,
        diagnostics: (any DiagnosticSink)? = nil
    ) {
        self.configuration = configuration
        self.rules = rules
        self.diagnostics = diagnostics

        let internalConfig = configuration.internalConfiguration
        self.internalConfig = internalConfig
        let pbCoordinator = PasteboardCoordinator(
            diagnostics: diagnostics,
            transientMarkers: internalConfig.transientMarkers
        )
        self.pasteboardCoordinator = pbCoordinator
        self.menuProbe = CopyMenuProbe(maxConcurrent: internalConfig.axMaxConcurrentInspects)
        self.electronEnabler = ElectronAccessibilityEnabler(
            axTimeout: configuration.timeout,
            diagnostics: diagnostics
        )
        self.pasteboardAccess = PasteboardAccessPolicy()
        self.replacer = SelectionReplacer(
            configuration: internalConfig,
            coordinator: pbCoordinator,
            diagnostics: diagnostics
        )
    }

    /// Resolves the app currently holding AX keyboard focus (such as a non-activating floating
    /// panel), or `nil` when unavailable or belonging to this process.
    public static func focusedApplication() async -> NSRunningApplication? {
        await FocusedAppIdentity.resolveFocusedApplication()
    }

    /// True when `app` is frontmost (fast path) or, for non-activating apps, holds AX keyboard focus.
    public static func isApplicationActive(_ app: NSRunningApplication) async -> Bool {
        await FocusedAppIdentity.isTargetActive(app)
    }

    /// Chooses `focused` only when it is a separate app from `frontmost` (such as a non-activating
    /// floating panel), preserving `frontmost`'s identity for nested AX helpers in its bundle.
    public static func preferredActiveApplication(
        frontmost: NSRunningApplication?,
        focused: NSRunningApplication?
    ) -> NSRunningApplication? {
        FocusedAppIdentity.preferredActiveApp(frontmost: frontmost, focused: focused)
    }

    // 1. Pull (90% convenience)
    public func current(
        in app: NSRunningApplication? = nil,
        policy: CapturePolicy? = nil
    ) async -> Selection? {
        if case .selected(let selection) = await capture(in: app, formats: .text, policy: policy, passive: false) {
            return selection
        }
        return nil
    }

    // 2. Pull (detailed typed outcome + optional rich formats)
    public func capture(
        in app: NSRunningApplication? = nil,
        formats: ContentFormats = .text,
        policy: CapturePolicy? = nil,
        passive: Bool = false
    ) async -> CaptureOutcome {
        await captureInternal(in: app, formats: formats, policy: policy, passive: passive, trace: nil)
    }

    package func captureWithTrace(
        in app: NSRunningApplication? = nil,
        formats: ContentFormats = .text,
        policy: CapturePolicy? = nil,
        passive: Bool = false,
        trace: SelectionTrace
    ) async -> CaptureOutcome {
        await captureInternal(in: app, formats: formats, policy: policy, passive: passive, trace: trace)
    }

    private func captureInternal(
        in app: NSRunningApplication?,
        formats: ContentFormats,
        policy: CapturePolicy?,
        passive: Bool,
        trace: SelectionTrace?
    ) async -> CaptureOutcome {
        if Task.isCancelled { return .failed(.cancelled) }
        let targetNSApp: NSRunningApplication?
        if let app {
            targetNSApp = app
        } else {
            let frontmost = frontmostAppProvider()
            let focused = await focusedAppProvider()
            targetNSApp = FocusedAppIdentity.preferredActiveApp(frontmost: frontmost, focused: focused)
        }
        if targetNSApp == nil && inspectProvider == nil {
            return .empty
        }
        let targetApp = TargetApp(targetNSApp)

        if let bundleID = targetApp.bundleID, configuration.excludedBundleIDs.contains(bundleID) {
            return .blocked(.excludedApp)
        }
        let appRule = rules.rule(for: targetApp)
        if appRule.isDisabled {
            return .blocked(.ruleDisabled)
        }

        let effectivePolicy = policy ?? appRule.capture
        let effectiveRule = AppRule(capture: effectivePolicy, gate: appRule.gate, isDisabled: appRule.isDisabled)
        let allowsCopy = !effectivePolicy.allowed.isDisjoint(with: [.keyboardCopy, .menuCopy])
        let wantsRich = !formats.isSubset(of: [.plainText])

        let response: InternalReadResponse
        if !allowsCopy {
            guard !effectivePolicy.allowed.isEmpty else {
                let outcome = CaptureOutcome.blocked(.copyBlocked)
                trace?.recordOutcome(outcome)
                return outcome
            }
            let coordinator = SelectionRetrievalCoordinator(
                configuration: internalConfig,
                pasteboardCoordinator: pasteboardCoordinator,
                menuProbe: menuProbe,
                inspect: inspectProvider,
                copyCapture: { _ in nil },
                scriptRunner: scriptRunner,
                diagnostics: diagnostics
            )
            response = await coordinator.retrieveResponse(
                for: targetApp,
                rule: effectiveRule,
                gate: effectiveRule.gate,
                cursor: cursorProvider(),
                options: InternalReadOptions(
                    trigger: passive ? .programmatic : .explicit,
                    isSelectAll: false,
                    copyFallback: .disabled,
                    requireCopyEvidence: passive
                ),
                trace: trace,
                diagnostics: diagnostics
            )
        } else if passive {
            electronEnabler.enableIfNeeded(for: targetNSApp)
            let pbCoordinator = pasteboardCoordinator
            let probe = menuProbe
            let config = internalConfig
            let sink = diagnostics
            let overlayCheck = overlayChecker
            let frontmostProvider = frontmostAppProvider
            let coordinator = SelectionRetrievalCoordinator(
                configuration: config,
                pasteboardCoordinator: pbCoordinator,
                menuProbe: probe,
                inspect: inspectProvider,
                detailedCopyCapture: { request in
                    await AutomaticCopyCapture.captureResponse(
                        configuration: config,
                        coordinator: pbCoordinator,
                        request: request,
                        pasteboard: config.pasteboard,
                        frontmostPID: { frontmostProvider()?.processIdentifier },
                        menuState: { await probe.settledState(for: $0, timeout: min(0.15, config.axReadTimeout)) },
                        overlayPresent: {
                            if let overlayCheck { return overlayCheck(.automaticCapture) }
                            return CopyTriggerGate.isForeignOverlayPresent(
                                at: NSEvent.mouseLocation,
                                intent: .automaticCapture,
                                diagnostics: sink
                            )
                        },
                        diagnostics: sink
                    )
                },
                scriptRunner: scriptRunner,
                diagnostics: sink
            )
            response = await coordinator.retrieveResponse(
                for: targetApp,
                rule: effectiveRule,
                gate: effectiveRule.gate,
                cursor: cursorProvider(),
                options: InternalReadOptions(
                    trigger: .programmatic,
                    isSelectAll: false,
                    copyFallback: .automatic,
                    requireCopyEvidence: true
                ),
                trace: trace,
                diagnostics: sink
            )
        } else {
            electronEnabler.enableIfNeeded(for: targetNSApp)
            let useMenuCopy = effectivePolicy.allowed.contains(.menuCopy)
            let fallbackToKeyboardCopy = effectivePolicy.allowed.contains(.keyboardCopy)

            if wantsRich, let targetNSApp {
                let sink = diagnostics
                let overlayCheck = overlayChecker
                let frontmostProvider = frontmostAppProvider
                let focusedProvider = focusedAppProvider
                let richTargetActiveChecker: (@MainActor (pid_t) async -> Bool)?
                if targetNSApp.activationPolicy != .regular {
                    richTargetActiveChecker = { @MainActor pid in
                        if frontmostProvider()?.processIdentifier == pid { return true }
                        return (await focusedProvider())?.processIdentifier == pid
                    }
                } else {
                    richTargetActiveChecker = nil
                }
                let operation = SelectionCaptureOperation(
                    configuration: internalConfig,
                    coordinator: pasteboardCoordinator,
                    menuProbe: menuProbe,
                    frontmostPID: { frontmostProvider()?.processIdentifier },
                    targetActiveChecker: richTargetActiveChecker,
                    pasteboard: internalConfig.pasteboard,
                    isOverlayPresent: {
                        if let overlayCheck { return overlayCheck(.explicitUserCopy) }
                        return CopyTriggerGate.isForeignOverlayPresent(
                            at: NSEvent.mouseLocation,
                            intent: .explicitUserCopy,
                            diagnostics: sink
                        )
                    },
                    pasteboardAccess: pasteboardAccess,
                    diagnostics: sink
                )
                response = await operation.capture(
                    sourcePID: targetNSApp.processIdentifier,
                    bundleIdentifier: targetNSApp.bundleIdentifier,
                    useMenuCopy: useMenuCopy,
                    fallbackToKeyboardCopy: fallbackToKeyboardCopy
                )
            } else {
                let pbCoordinator = pasteboardCoordinator
                let config = internalConfig
                let access = pasteboardAccess
                let sink = diagnostics
                let overlayCheck = overlayChecker
                let frontmostProvider = frontmostAppProvider
                let focusedProvider = focusedAppProvider
                let requestedPID = targetNSApp?.processIdentifier
                let initialFrontmostPID = frontmostProvider()?.processIdentifier
                let isNonActivatingTarget = (targetNSApp?.activationPolicy != .regular)
                    && (requestedPID != nil)
                    && (requestedPID != initialFrontmostPID)
                let isOverlayBlocked: @MainActor @Sendable () -> Bool = {
                    overlayCheck?(.explicitUserCopy) ?? CopyTriggerGate.isForeignOverlayPresent(
                        at: NSEvent.mouseLocation,
                        intent: .explicitUserCopy,
                        diagnostics: sink
                    )
                }
                let isTargetActive: @MainActor @Sendable () -> Bool = {
                    guard let requestedPID, requestedPID > 0 else { return true }
                    let currentFrontPID = frontmostProvider()?.processIdentifier
                    if currentFrontPID == requestedPID { return true }
                    return isNonActivatingTarget && currentFrontPID == initialFrontmostPID
                }
                let isAuthorized: @MainActor @Sendable () -> Bool = {
                    !Task.isCancelled && isTargetActive() && !isOverlayBlocked()
                }
                let explicitTargetActiveChecker: (@MainActor @Sendable (pid_t) async -> Bool)?
                if isNonActivatingTarget {
                    explicitTargetActiveChecker = { @MainActor @Sendable pid in
                        if frontmostProvider()?.processIdentifier == pid { return true }
                        return (await focusedProvider())?.processIdentifier == pid
                    }
                } else {
                    explicitTargetActiveChecker = nil
                }
                let coordinator = SelectionRetrievalCoordinator(
                    configuration: config,
                    pasteboardCoordinator: pbCoordinator,
                    menuProbe: menuProbe,
                    inspect: inspectProvider,
                    detailedCopyCapture: { request in
                        if isNonActivatingTarget, let requestedPID {
                            let frontMatches = await MainActor.run { frontmostProvider()?.processIdentifier == requestedPID }
                            if !frontMatches {
                                let focusedMatches = await MainActor.run { focusedProvider }
                                let focusedPID = (await focusedMatches())?.processIdentifier
                                if focusedPID != requestedPID {
                                    return InternalReadResponse(status: .targetChanged)
                                }
                            }
                        }
                        return await MainActor.run {
                            PasteboardCopyEngine(
                                configuration: config,
                                coordinator: pbCoordinator,
                                authorizationFailure: {
                                    if Task.isCancelled { return .cancelled }
                                    if !isTargetActive() { return .targetChanged }
                                    return isOverlayBlocked() ? .overlayActive : nil
                                },
                                isCopyAuthorized: isAuthorized,
                                pasteboardAccess: access,
                                safetyPolicy: .explicit,
                                diagnostics: sink
                            )
                        }.captureResponse(
                            pasteboard: config.pasteboard,
                            priority: .userAction,
                            asyncTrigger: { await request.perform(isAuthorized: isAuthorized) }
                        )
                    },
                    scriptRunner: scriptRunner,
                    frontmostPID: { frontmostProvider()?.processIdentifier },
                    targetActiveChecker: explicitTargetActiveChecker,
                    isOverlayPresent: { _ in isOverlayBlocked() },
                    waitForModifiers: waitForModifiersProvider ?? {
                        await KeyboardEventPoster.waitForConflictingModifiersToRelease()
                    },
                    postKey: postKeyProvider ?? { KeyboardEventPoster.postKey(keyCode: $0, flags: $1) },
                    diagnostics: sink
                )
                response = await coordinator.retrieveResponse(
                    for: targetApp,
                    rule: effectiveRule,
                    gate: effectiveRule.gate,
                    cursor: cursorProvider(),
                    options: InternalReadOptions(
                        trigger: .explicit,
                        isSelectAll: false,
                        copyFallback: .explicit,
                        requireCopyEvidence: false
                    ),
                    trace: trace,
                    diagnostics: sink
                )
            }
        }

        let outcome: CaptureOutcome
        if let result = response.result {
            let selection = result.toSelection(
                app: targetApp,
                formats: formats,
                isEditable: response.isEditable
            )
            if !TextSanitizer.isSubstantial(selection.text) {
                outcome = .empty
            } else if selection.text.utf8.count > configuration.maxTextLength {
                outcome = .failed(.tooLarge)
            } else {
                outcome = .selected(selection)
            }
        } else {
            outcome = response.status.toNonSelectionOutcome()
        }
        trace?.recordOutcome(outcome)
        return outcome
    }

    // 3. Push (auto-starts & tears down on Task cancellation)
    public func events(
        on gestures: Set<GestureOption> = [.drag, .multiClick, .keyboard],
        ignoreOwnProcess: Bool = true,
        shouldMonitor: @escaping @MainActor () -> Bool = { true },
        shouldCapture: @escaping @MainActor (TargetApp) -> Bool = { _ in true },
        rule: (@MainActor (NSRunningApplication, TargetApp) async -> AppRule?)? = nil
    ) -> AsyncStream<SelectionEvent> {
        let monitor = OpenSelectionMonitor(
            configuration: internalConfig,
            rules: rules,
            pasteboardCoordinator: pasteboardCoordinator,
            menuProbe: menuProbe,
            electronEnabler: electronEnabler,
            pasteboardAccess: pasteboardAccess,
            gestures: gestures,
            ignoreOwnProcess: ignoreOwnProcess,
            shouldMonitor: shouldMonitor,
            shouldCapture: shouldCapture,
            rule: rule,
            diagnostics: diagnostics
        )
        return AsyncStream { continuation in
            monitor.onEvent = { event in
                continuation.yield(event)
            }
            monitor.start()
            continuation.onTermination = { _ in
                Task { @MainActor in
                    monitor.stop()
                }
            }
        }
    }

    // 4. Write / Replace
    public func replace(
        with replacement: Replacement,
        in app: NSRunningApplication? = nil,
        options: ReplaceOptions = .default
    ) async throws {
        try await replacer.replace(with: replacement, in: app, options: options)
    }

    // 5. Serialized Clipboard Lease
    public func withPasteboard<T>(
        concealed: Bool = false,
        _ body: @MainActor (NSPasteboard) async throws -> T
    ) async throws -> T {
        let pasteboard = configuration.pasteboard
        let session: PasteboardSession
        do {
            session = try await pasteboardCoordinator.acquireSession(priority: .userAction, pasteboard: pasteboard)
        } catch is CancellationError {
            throw OpenSelectionError.cancelled
        }

        let initialChangeCount = pasteboard.changeCount
        pasteboardCoordinator.markDelivering(for: session)

        do {
            let result = try await body(pasteboard)
            if concealed, pasteboard.changeCount != initialChangeCount {
                Self.attachConcealedMarkers(to: pasteboard, includeAutoGenerated: internalConfig.transientMarkers)
            }
            session.commitPermanent()
            return result
        } catch {
            if pasteboard.changeCount != initialChangeCount {
                pasteboardCoordinator.markDirty(for: session)
                session.restoreImmediately()
            } else {
                session.commitPermanent()
            }
            throw error
        }
    }

    private static func attachConcealedMarkers(to pasteboard: NSPasteboard, includeAutoGenerated: Bool) {
        var markers: [NSPasteboard.PasteboardType] = [
            PasteboardSnapshot.concealedType,
            PasteboardSnapshot.transientType
        ]
        if includeAutoGenerated {
            markers.append(PasteboardSnapshot.autoGeneratedType)
        }
        pasteboard.addTypes(markers, owner: nil)
        for marker in markers {
            pasteboard.setData(Data(), forType: marker)
        }
    }
}
