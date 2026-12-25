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
    internal var editabilityProbe: EditabilityProbe
    internal var pasteAvailabilityProbe: PasteAvailabilityProbe
    internal var frontmostAppProvider: @MainActor () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
    internal var focusedAppProvider: @MainActor () async -> NSRunningApplication? = {
        await FocusedAppIdentity.resolveFocusedApplication()
    }
    internal var cursorProvider: @MainActor () -> SelectionCursor = { CursorClassifier.current }
    internal var inspectProvider: SelectionRetrievalCoordinator.TargetProvider?
    internal var scriptRunner: SelectionRetrievalCoordinator.ScriptRunner = SelectionRetrievalCoordinator.defaultScriptRunner
    internal var overlayChecker: (@MainActor (CopyTriggerGate.Intent) -> Bool)?
    internal var menuStateProvider: (@MainActor @Sendable (pid_t) async -> CopyMenuState)?
    internal var waitForModifiersProvider: (@MainActor @Sendable () async -> Void)?
    internal var postKeyProvider: (@MainActor @Sendable (CGKeyCode, CGEventFlags) -> Void)?
    internal var appActivator: @MainActor @Sendable (NSRunningApplication) -> Void = { _ = $0.activate() }
    internal var targetActiveChecker: @MainActor @Sendable (NSRunningApplication) async -> Bool = SelectionReplacer.defaultTargetActiveChecker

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
        self.editabilityProbe = EditabilityProbe(configuration: internalConfig, diagnostics: diagnostics)
        self.pasteAvailabilityProbe = PasteAvailabilityProbe(configuration: internalConfig, diagnostics: diagnostics)
    }

    // MARK: - Pull

    public func current(
        in app: NSRunningApplication? = nil,
        policy: CapturePolicy? = nil
    ) async -> Selection? {
        if case .selected(let selection) = await capture(in: app, formats: .text, policy: policy, passive: false) {
            return selection
        }
        return nil
    }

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
        let targetNSApp = await resolveTargetApplication(in: app)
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
        let effectiveRule = AppRule(
            capture: effectivePolicy,
            gate: appRule.gate,
            isDisabled: appRule.isDisabled,
            isBrowser: appRule.isBrowser
        )
        let allowsCopy = !effectivePolicy.allowed.isDisjoint(with: [.keyboardCopy, .menuCopy])
        let wantsRich = !formats.isSubset(of: [.plainText])

        let response: InternalReadResponse
        if !allowsCopy {
            guard !effectivePolicy.allowed.isEmpty else {
                let outcome = CaptureOutcome.blocked(.copyBlocked)
                trace?.recordOutcome(outcome)
                return outcome
            }
            response = await captureAccessibilityOnly(
                targetApp: targetApp,
                effectiveRule: effectiveRule,
                passive: passive,
                trace: trace
            )
        } else if passive {
            response = await capturePassive(
                targetNSApp: targetNSApp,
                targetApp: targetApp,
                effectiveRule: effectiveRule,
                trace: trace
            )
        } else if wantsRich, let targetNSApp {
            response = await captureExplicitRich(
                targetNSApp: targetNSApp,
                effectiveRule: effectiveRule
            )
        } else {
            response = await captureExplicit(
                targetNSApp: targetNSApp,
                targetApp: targetApp,
                effectiveRule: effectiveRule,
                trace: trace
            )
        }

        let outcome = finalizeOutcome(response: response, targetApp: targetApp, formats: formats)
        trace?.recordOutcome(outcome)
        return outcome
    }

    private func captureAccessibilityOnly(
        targetApp: TargetApp,
        effectiveRule: AppRule,
        passive: Bool,
        trace: SelectionTrace?
    ) async -> InternalReadResponse {
        let coordinator = SelectionRetrievalCoordinator(
            configuration: internalConfig,
            pasteboardCoordinator: pasteboardCoordinator,
            menuProbe: menuProbe,
            inspect: inspectProvider,
            copyCapture: { _ in nil },
            scriptRunner: scriptRunner,
            diagnostics: diagnostics
        )
        return await coordinator.retrieveResponse(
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
    }

    private func capturePassive(
        targetNSApp: NSRunningApplication?,
        targetApp: TargetApp,
        effectiveRule: AppRule,
        trace: SelectionTrace?
    ) async -> InternalReadResponse {
        electronEnabler.enableIfNeeded(for: targetNSApp)
        let pbCoordinator = pasteboardCoordinator
        let probe = menuProbe
        let config = internalConfig
        let sink = diagnostics
        let overlayCheck = overlayChecker
        let menuStateOverride = menuStateProvider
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
                    menuState: { pid in
                        if let menuStateOverride {
                            return await menuStateOverride(pid)
                        }
                        return await probe.settledState(for: pid, timeout: min(0.15, config.axReadTimeout))
                    },
                    overlayPresent: ActiveTargetGuard.overlayChecker(
                        intent: .automaticCapture,
                        override: overlayCheck,
                        diagnostics: sink
                    ),
                    diagnostics: sink
                )
            },
            scriptRunner: scriptRunner,
            diagnostics: sink
        )
        return await coordinator.retrieveResponse(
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
    }

    private func captureExplicitRich(
        targetNSApp: NSRunningApplication,
        effectiveRule: AppRule
    ) async -> InternalReadResponse {
        let effectivePolicy = effectiveRule.capture
        electronEnabler.enableIfNeeded(for: targetNSApp)
        let sink = diagnostics
        let frontmostProvider = frontmostAppProvider
        let operation = SelectionCaptureOperation(
            configuration: internalConfig,
            coordinator: pasteboardCoordinator,
            menuProbe: menuProbe,
            frontmostPID: { frontmostProvider()?.processIdentifier },
            targetActiveChecker: makeNonActivatingFocusChecker(for: targetNSApp),
            pasteboard: internalConfig.pasteboard,
            isOverlayPresent: ActiveTargetGuard.overlayChecker(
                intent: .explicitUserCopy,
                override: overlayChecker,
                diagnostics: sink
            ),
            pasteboardAccess: pasteboardAccess,
            diagnostics: sink
        )
        return await operation.capture(
            sourcePID: targetNSApp.processIdentifier,
            bundleIdentifier: targetNSApp.bundleIdentifier,
            isBrowser: effectiveRule.isBrowser,
            useMenuCopy: effectivePolicy.allowed.contains(.menuCopy),
            fallbackToKeyboardCopy: effectivePolicy.allowed.contains(.keyboardCopy)
        )
    }

    private func captureExplicit(
        targetNSApp: NSRunningApplication?,
        targetApp: TargetApp,
        effectiveRule: AppRule,
        trace: SelectionTrace?
    ) async -> InternalReadResponse {
        electronEnabler.enableIfNeeded(for: targetNSApp)
        let pbCoordinator = pasteboardCoordinator
        let config = internalConfig
        let access = pasteboardAccess
        let sink = diagnostics
        let frontmostProvider = frontmostAppProvider
        let isOverlayBlocked = ActiveTargetGuard.overlayChecker(
            intent: .explicitUserCopy,
            override: overlayChecker,
            diagnostics: sink
        )
        let verifyNonActivatingFocus = targetNSApp.flatMap { makeNonActivatingFocusChecker(for: $0) }
        let targetGuard = ActiveTargetGuard(
            targetPID: targetNSApp?.processIdentifier,
            frontmostPID: { frontmostProvider()?.processIdentifier },
            verifyNonActivatingFocus: verifyNonActivatingFocus,
            isOverlayPresent: isOverlayBlocked
        )
        let coordinator = SelectionRetrievalCoordinator(
            configuration: config,
            pasteboardCoordinator: pbCoordinator,
            menuProbe: menuProbe,
            inspect: inspectProvider,
            detailedCopyCapture: { request in
                if targetGuard.isNonActivating, !(await targetGuard.verifyTargetActiveAsync()) {
                    return InternalReadResponse(status: .targetChanged)
                }
                return await MainActor.run {
                    PasteboardCopyEngine(
                        configuration: config,
                        coordinator: pbCoordinator,
                        authorizationFailure: { targetGuard.authorizationFailure() },
                        isCopyAuthorized: { targetGuard.isAuthorized() },
                        pasteboardAccess: access,
                        safetyPolicy: .explicit,
                        diagnostics: sink
                    )
                }.captureResponse(
                    pasteboard: config.pasteboard,
                    timeout: PasteboardCopyEngine.pollingTimeout(
                        for: targetApp.bundleID,
                        isBrowser: effectiveRule.isBrowser,
                        configuration: config
                    ),
                    priority: .userAction,
                    asyncTrigger: { await request.perform(isAuthorized: { targetGuard.isAuthorized() }) }
                )
            },
            scriptRunner: scriptRunner,
            frontmostPID: { frontmostProvider()?.processIdentifier },
            targetActiveChecker: targetGuard.isNonActivating ? verifyNonActivatingFocus : nil,
            isOverlayPresent: { _ in isOverlayBlocked() },
            waitForModifiers: waitForModifiersProvider ?? {
                await KeyboardEventPoster.waitForConflictingModifiersToRelease()
            },
            postKey: postKeyProvider ?? { KeyboardEventPoster.postKey(keyCode: $0, flags: $1) },
            diagnostics: sink
        )
        return await coordinator.retrieveResponse(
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

    private func makeNonActivatingFocusChecker(
        for targetNSApp: NSRunningApplication
    ) -> (@MainActor @Sendable (pid_t) async -> Bool)? {
        guard targetNSApp.activationPolicy != .regular else { return nil }
        let frontmostProvider = frontmostAppProvider
        let focusedProvider = focusedAppProvider
        return { @MainActor @Sendable pid in
            if frontmostProvider()?.processIdentifier == pid { return true }
            return (await focusedProvider())?.processIdentifier == pid
        }
    }

    private func finalizeOutcome(
        response: InternalReadResponse,
        targetApp: TargetApp,
        formats: ContentFormats
    ) -> CaptureOutcome {
        guard let result = response.result else {
            return response.status.toNonSelectionOutcome()
        }
        let selection = result.toSelection(
            app: targetApp,
            formats: formats,
            isEditable: response.isEditable
        )
        if !TextSanitizer.isSubstantial(selection.text) {
            return .empty
        }
        if selection.text.utf8.count > configuration.maxTextLength {
            return .failed(.tooLarge)
        }
        return .selected(selection)
    }

    // MARK: - Push

    public func events(_ configuration: EventConfiguration = .default) -> AsyncStream<SelectionEvent> {
        let monitor = OpenSelectionMonitor(
            configuration: internalConfig,
            rules: rules,
            pasteboardCoordinator: pasteboardCoordinator,
            menuProbe: menuProbe,
            electronEnabler: electronEnabler,
            pasteboardAccess: pasteboardAccess,
            gestures: configuration.gestures,
            ignoreOwnProcess: configuration.ignoreOwnProcess,
            shouldMonitor: configuration.shouldMonitor,
            shouldCapture: configuration.shouldCapture,
            rule: configuration.rule,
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

    // MARK: - Write / Replace

    public func replace(
        with replacement: Replacement,
        in app: NSRunningApplication? = nil,
        options: ReplaceOptions = .default
    ) async throws {
        try await replacer.replace(with: replacement, in: app, options: options)
    }

    // MARK: - Explicit Native Copy

    public func copy(
        in app: NSRunningApplication? = nil,
        options: CopyOptions = .default
    ) async throws {
        guard !Task.isCancelled else { throw OpenSelectionError.cancelled }
        guard let sourceApp = await resolveTargetApplication(in: app),
              !sourceApp.isTerminated,
              sourceApp.processIdentifier > 0 else {
            throw OpenSelectionError.targetUnavailable
        }
        let pid = sourceApp.processIdentifier
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let isNonActivating = sourceApp.activationPolicy != .regular
        let frontmostProvider = self.frontmostAppProvider
        let initialFrontmostPID = frontmostProvider()?.processIdentifier
        let shouldProceed = options.shouldProceed
        let nonActivatingChecker = makeNonActivatingFocusChecker(for: sourceApp)
        let isSourceActive: @MainActor () async -> Bool = {
            if let nonActivatingChecker {
                return await nonActivatingChecker(pid)
            }
            return frontmostProvider()?.processIdentifier == pid
        }

        let sourceIsCurrent: @MainActor () -> Bool = {
            guard !Task.isCancelled, shouldProceed?() ?? true else { return false }
            let frontmost = frontmostProvider()?.processIdentifier
            return frontmost == pid
                || frontmost == ownPID
                || (isNonActivating && frontmost == initialFrontmostPID)
        }

        guard sourceIsCurrent() else { throw OpenSelectionError.targetUnavailable }
        if isNonActivating, frontmostProvider()?.processIdentifier != pid, !(await isSourceActive()) {
            throw OpenSelectionError.targetUnavailable
        }

        let targetApp = TargetApp(sourceApp)
        let appRule = rules.rule(for: targetApp)
        let useMenuCopy = options.preferMenuCopy
            || appRule.capture.allowed == [.menuCopy]
        let copyTimeout = options.timeout ?? (
            AppCatalog.isBrowser(for: targetApp, rule: appRule)
                ? internalConfig.multiProcessCopyTimeout
                : internalConfig.pasteboardCopyTimeout
        )
        let isOverlayBlocked = ActiveTargetGuard.overlayChecker(
            intent: .explicitUserCopy,
            override: overlayChecker,
            diagnostics: diagnostics
        )
        let activator = self.appActivator
        let activeChecker = self.targetActiveChecker
        let postKey = self.postKeyProvider ?? { KeyboardEventPoster.postKey(keyCode: $0, flags: $1) }
        let copyKey = self.internalConfig.copyVirtualKey
        let menuTimeout = self.configuration.timeout
        let probe = self.menuProbe
        let operation = NativeCopyOperation(coordinator: pasteboardCoordinator, menuProbe: probe)

        do {
            try await operation.perform(
                pasteboard: configuration.pasteboard,
                timeout: copyTimeout,
                isAuthorized: sourceIsCurrent
            ) {
                if options.activateIfNeeded {
                    let needsActivate: Bool
                    if !isNonActivating {
                        needsActivate = true
                    } else {
                        needsActivate = !(await isSourceActive())
                    }
                    if needsActivate {
                        activator(sourceApp)
                    }
                }
                let active = await activeChecker(sourceApp)
                let frontMatches = frontmostProvider()?.processIdentifier == pid
                let nonActivatingStillStable = isNonActivating && frontmostProvider()?.processIdentifier == initialFrontmostPID
                guard active,
                      shouldProceed?() ?? true,
                      frontMatches || nonActivatingStillStable else {
                    throw OpenSelectionError.targetUnavailable
                }
                let canPost: @MainActor () -> Bool = {
                    !Task.isCancelled
                        && (shouldProceed?() ?? true)
                        && (frontmostProvider()?.processIdentifier == pid
                            || (isNonActivating && frontmostProvider()?.processIdentifier == initialFrontmostPID))
                }
                guard canPost() else { throw OpenSelectionError.targetUnavailable }
                guard !isOverlayBlocked() else { throw OpenSelectionError.copyBlocked }
                if useMenuCopy {
                    try await NativeCopyOperation.pressMenuCopy(
                        processIdentifier: pid,
                        timeout: menuTimeout,
                        menuProbe: probe,
                        isAuthorized: canPost
                    )
                } else {
                    postKey(copyKey, .maskCommand)
                }
            }
        } catch is CancellationError {
            throw OpenSelectionError.cancelled
        }
    }

    // MARK: - Probes

    /// Checks whether `app` accepts text edits at the focused element, or at Cocoa screen `point` when provided.
    public func canEdit(
        in app: NSRunningApplication? = nil,
        at point: CGPoint? = nil
    ) async -> Bool? {
        guard !Task.isCancelled else { return nil }
        guard let targetApp = await resolveTargetApplication(in: app),
              !targetApp.isTerminated,
              targetApp.processIdentifier > 0 else {
            return nil
        }
        let pid = targetApp.processIdentifier
        if let point {
            let axPoint = Self.axPoint(fromCocoa: point)
            return await editabilityProbe.isEditableResult(at: axPoint, pid: pid)
        }
        return await editabilityProbe.probe(pid: pid)
    }

    /// Checks whether `app` can paste. When `respectingPolicy` is `true`, built-in deny-paste
    /// rules (such as terminals) return `false` before probing the Edit -> Paste menu; pass `false`
    /// when the host has already resolved its own paste policy override.
    public func canPaste(
        in app: NSRunningApplication? = nil,
        respectingPolicy: Bool = true
    ) async -> Bool? {
        guard !Task.isCancelled else { return nil }
        guard let targetApp = await resolveTargetApplication(in: app),
              !targetApp.isTerminated,
              targetApp.processIdentifier > 0 else {
            return nil
        }
        let allowsPaste = respectingPolicy ? AppCatalog.allowsPaste(for: TargetApp(targetApp)) : nil
        return await pasteAvailabilityProbe.canPaste(in: targetApp, allowsPaste: allowsPaste)
    }

    private func resolveTargetApplication(in app: NSRunningApplication?) async -> NSRunningApplication? {
        if let app { return app }
        let frontmost = frontmostAppProvider()
        let focused = await focusedAppProvider()
        return FocusedAppIdentity.preferredActiveApp(frontmost: frontmost, focused: focused)
    }

    private static func axPoint(fromCocoa point: CGPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    // MARK: - Serialized Clipboard Lease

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
