// SelectionCenter.swift
// OpenSelection
//
// Stateful, per-instance entry point for selection capture, live gesture streaming,
// selection replacement, target probing, and serialized pasteboard leases.
public import AppKit
internal import CoreGraphics
public import Foundation
public import OpenSelectionCore

@MainActor
public final class SelectionCenter {
    public struct Configuration: @unchecked Sendable, Equatable {
        public var axReadTimeout: TimeInterval = 0.5
        public var axMaxConcurrentInspects: Int = 4
        public var pasteboardCopyTimeout: TimeInterval = 0.25
        public var multiProcessCopyTimeout: TimeInterval = 0.4
        public var lateCopyGrace: TimeInterval = 0.25
        public var pasteboard: NSPasteboard = .general
        public var transientMarkers: Bool = true
        public var restoreDelay: TimeInterval = 0.25
        public var pasteProbeTimeout: TimeInterval = 0.4
        public var pasteProbeMaxConcurrent: Int = 4
        public var enrichRichContent: Bool = false
        public var maxTextLength: Int = 10_485_760
        public var excludedBundleIDs: Set<String> = AppRules.defaultExcludedBundleIDs

        public init(
            axReadTimeout: TimeInterval = 0.5,
            axMaxConcurrentInspects: Int = 4,
            pasteboardCopyTimeout: TimeInterval = 0.25,
            multiProcessCopyTimeout: TimeInterval = 0.4,
            lateCopyGrace: TimeInterval = 0.25,
            pasteboard: NSPasteboard = .general,
            transientMarkers: Bool = true,
            restoreDelay: TimeInterval = 0.25,
            pasteProbeTimeout: TimeInterval = 0.4,
            pasteProbeMaxConcurrent: Int = 4,
            enrichRichContent: Bool = false,
            maxTextLength: Int = 10_485_760,
            excludedBundleIDs: Set<String> = AppRules.defaultExcludedBundleIDs
        ) {
            self.axReadTimeout = axReadTimeout
            self.axMaxConcurrentInspects = axMaxConcurrentInspects
            self.pasteboardCopyTimeout = pasteboardCopyTimeout
            self.multiProcessCopyTimeout = multiProcessCopyTimeout
            self.lateCopyGrace = lateCopyGrace
            self.pasteboard = pasteboard
            self.transientMarkers = transientMarkers
            self.restoreDelay = restoreDelay
            self.pasteProbeTimeout = pasteProbeTimeout
            self.pasteProbeMaxConcurrent = pasteProbeMaxConcurrent
            self.enrichRichContent = enrichRichContent
            self.maxTextLength = maxTextLength
            self.excludedBundleIDs = excludedBundleIDs
        }

        public static let `default` = Configuration()

        internal var internalConfiguration: InternalConfiguration {
            InternalConfiguration(
                axReadTimeout: axReadTimeout,
                axMaxConcurrentInspects: axMaxConcurrentInspects,
                pasteboardCopyTimeout: pasteboardCopyTimeout,
                multiProcessCopyTimeout: multiProcessCopyTimeout,
                lateCopyGrace: lateCopyGrace,
                pasteboard: pasteboard,
                transientMarkers: transientMarkers,
                restoreDelay: restoreDelay,
                pasteProbeTimeout: pasteProbeTimeout,
                pasteProbeMaxConcurrent: pasteProbeMaxConcurrent,
                enrichRichContent: enrichRichContent,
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
    private let browserURL: BrowserDocumentURL
    private let editabilityProbe: EditabilityProbe
    private let pasteProbe: PasteAvailabilityProbe
    private let pasteboardAccess: PasteboardAccessPolicy
    private let replacer: SelectionReplacer

    // Injectable test seams (internal)
    internal var frontmostAppProvider: @MainActor () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
    internal var inspectProvider: SelectionRetrievalCoordinator.TargetProvider?
    internal var scriptRunner: SelectionRetrievalCoordinator.ScriptRunner = SelectionRetrievalCoordinator.defaultScriptRunner
    internal var overlayChecker: (@MainActor (CopyTriggerGate.Intent) -> Bool)?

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
            transientMarkers: configuration.transientMarkers
        )
        self.pasteboardCoordinator = pbCoordinator
        self.menuProbe = CopyMenuProbe(maxConcurrent: configuration.axMaxConcurrentInspects)
        self.electronEnabler = ElectronAccessibilityEnabler(
            axTimeout: configuration.axReadTimeout,
            diagnostics: diagnostics
        )
        self.browserURL = BrowserDocumentURL(
            timeout: configuration.axReadTimeout,
            maxConcurrent: configuration.axMaxConcurrentInspects
        )
        self.editabilityProbe = EditabilityProbe(configuration: internalConfig, diagnostics: diagnostics)
        self.pasteProbe = PasteAvailabilityProbe(configuration: internalConfig, diagnostics: diagnostics)
        self.pasteboardAccess = PasteboardAccessPolicy()
        self.replacer = SelectionReplacer(
            configuration: internalConfig,
            coordinator: pbCoordinator,
            diagnostics: diagnostics
        )
    }

    // 1. Pull (90% convenience)
    public func current(
        in app: NSRunningApplication? = nil,
        mode: CaptureMode = .automatic
    ) async -> Selection? {
        if case .selected(let selection) = await capture(in: app, mode: mode, formats: .text, isSelectAll: false) {
            return selection
        }
        return nil
    }

    // 2. Pull (detailed typed outcome + optional rich formats)
    public func capture(
        in app: NSRunningApplication? = nil,
        mode: CaptureMode = .automatic,
        formats: ContentFormats = .text,
        isSelectAll: Bool = false
    ) async -> CaptureOutcome {
        await captureInternal(in: app, mode: mode, formats: formats, isSelectAll: isSelectAll, trace: nil)
    }

    package func captureWithTrace(
        in app: NSRunningApplication? = nil,
        mode: CaptureMode = .automatic,
        formats: ContentFormats = .text,
        isSelectAll: Bool = false,
        trace: SelectionTrace
    ) async -> CaptureOutcome {
        await captureInternal(in: app, mode: mode, formats: formats, isSelectAll: isSelectAll, trace: trace)
    }

    private func captureInternal(
        in app: NSRunningApplication?,
        mode: CaptureMode,
        formats: ContentFormats,
        isSelectAll: Bool,
        trace: SelectionTrace?
    ) async -> CaptureOutcome {
        if Task.isCancelled { return .failed(.cancelled) }
        let targetNSApp = app ?? frontmostAppProvider()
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

        let effectiveFormats = configuration.enrichRichContent ? formats.union(.rich) : formats
        let wantsRich = !effectiveFormats.isSubset(of: [.plainText])

        let response: InternalReadResponse
        switch mode {
        case .accessibilityOnly:
            let nonIntrusiveAllowed = appRule.capture.allowed.intersection(.nonIntrusive)
            guard !nonIntrusiveAllowed.isEmpty else {
                return .blocked(.copyBlocked)
            }
            let nonIntrusiveRule = AppRule(
                capture: CapturePolicy(allowed: nonIntrusiveAllowed, preferCopy: false),
                gate: appRule.gate,
                allowsPaste: appRule.allowsPaste,
                isDisabled: false
            )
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
                rule: nonIntrusiveRule,
                cursor: CursorClassifier.current,
                options: InternalReadOptions(
                    trigger: .programmatic,
                    isSelectAll: isSelectAll,
                    copyFallback: .disabled,
                    requireCopyEvidence: true
                ),
                trace: trace,
                diagnostics: diagnostics
            )

        case .automatic:
            electronEnabler.enableIfNeeded(for: targetNSApp)
            let pbCoordinator = pasteboardCoordinator
            let probe = menuProbe
            let config = internalConfig
            let sink = diagnostics
            let overlayCheck = overlayChecker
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
                        frontmostPID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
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
                rule: appRule,
                cursor: CursorClassifier.current,
                options: InternalReadOptions(
                    trigger: .programmatic,
                    isSelectAll: isSelectAll,
                    copyFallback: .automatic,
                    requireCopyEvidence: true
                ),
                trace: trace,
                diagnostics: sink
            )

        case .explicit:
            electronEnabler.enableIfNeeded(for: targetNSApp)
            let allowsCopy = !appRule.capture.allowed.isDisjoint(with: [.keyboardCopy, .menuCopy])
                || (wantsRich && AppCatalog.isRichDocumentApp(targetApp.bundleID))
            let useMenuCopy = !appRule.capture.allowed.contains(.keyboardCopy) && appRule.capture.allowed.contains(.menuCopy)

            if wantsRich && allowsCopy, let targetNSApp {
                let sink = diagnostics
                let overlayCheck = overlayChecker
                let operation = SelectionCaptureOperation(
                    configuration: internalConfig,
                    coordinator: pasteboardCoordinator,
                    menuProbe: menuProbe,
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
                    useMenuCopy: useMenuCopy
                )
            } else {
                let pbCoordinator = pasteboardCoordinator
                let config = internalConfig
                let access = pasteboardAccess
                let sink = diagnostics
                let overlayCheck = overlayChecker
                let coordinator = SelectionRetrievalCoordinator(
                    configuration: config,
                    pasteboardCoordinator: pbCoordinator,
                    menuProbe: menuProbe,
                    inspect: inspectProvider,
                    detailedCopyCapture: { request in
                        await MainActor.run {
                            PasteboardCopyEngine(
                                configuration: config,
                                coordinator: pbCoordinator,
                                authorizationFailure: {
                                    if Task.isCancelled { return .cancelled }
                                    let blocked = overlayCheck?(.explicitUserCopy) ?? CopyTriggerGate.isForeignOverlayPresent(
                                        at: NSEvent.mouseLocation,
                                        intent: .explicitUserCopy,
                                        diagnostics: sink
                                    )
                                    return blocked ? .overlayActive : .copyBlocked
                                },
                                isCopyAuthorized: {
                                    guard !Task.isCancelled else { return false }
                                    let blocked = overlayCheck?(.explicitUserCopy) ?? CopyTriggerGate.isForeignOverlayPresent(
                                        at: NSEvent.mouseLocation,
                                        intent: .explicitUserCopy,
                                        diagnostics: sink
                                    )
                                    return !blocked
                                },
                                pasteboardAccess: access,
                                safetyPolicy: .explicit,
                                diagnostics: sink
                            )
                        }.captureResponse(
                            pasteboard: config.pasteboard,
                            priority: .userAction,
                            trigger: request.trigger
                        )
                    },
                    scriptRunner: scriptRunner,
                    diagnostics: sink
                )
                response = await coordinator.retrieveResponse(
                    for: targetApp,
                    rule: appRule,
                    cursor: CursorClassifier.current,
                    options: InternalReadOptions(
                        trigger: .explicit,
                        isSelectAll: isSelectAll,
                        copyFallback: allowsCopy ? .explicit : .disabled,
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
                formats: effectiveFormats,
                isEditable: response.isEditable,
                traceID: response.traceID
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
        ignoredWindowFrames: @escaping @MainActor () -> [CGRect] = { [] },
        shouldProcess: @escaping @MainActor (TargetApp, CGPoint) -> Bool = { _, _ in true },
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
            ignoredWindowFrames: ignoredWindowFrames,
            shouldProcess: shouldProcess,
            rule: rule,
            diagnostics: diagnostics
        )
        let urlCache = browserURL
        monitor.onInvalidated = {
            urlCache.clearCache()
        }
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

    // 5. Unified Target Probe (editability, Paste availability, browser URL)
    public func target(
        for app: NSRunningApplication,
        at screenPoint: CGPoint? = nil
    ) async -> Target {
        let targetApp = TargetApp(app)
        let appRule = rules.rule(for: targetApp)
        let pid = app.processIdentifier
        let isTerminated = app.isTerminated

        async let editableTask: Bool? = {
            guard pid > 0, !isTerminated else { return nil }
            if let screenPoint {
                let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
                    ?? NSScreen.screens.first?.frame.height ?? 0
                let axPoint = CGPoint(x: screenPoint.x, y: primaryHeight - screenPoint.y)
                return await editabilityProbe.isEditable(at: axPoint, pid: pid)
            }
            return await editabilityProbe.probe(pid: pid)
        }()

        async let pasteTask: Bool? = pasteProbe.canPaste(in: app, allowsPaste: appRule.allowsPaste)
        async let urlTask: URL? = browserURL.focusedDocumentURL(for: app, ignoreCache: true)

        return await Target(
            isEditable: editableTask,
            canPaste: pasteTask,
            url: urlTask
        )
    }

    // 6. Serialized Clipboard Lease
    public func withPasteboard<T>(
        priority: PasteboardPriority = .userAction,
        concealed: Bool = false,
        restoreOnError: Bool = true,
        _ body: @MainActor (NSPasteboard) async throws -> T
    ) async throws -> T {
        let pasteboard = configuration.pasteboard
        let session: PasteboardSession
        do {
            session = try await pasteboardCoordinator.acquireSession(priority: priority, pasteboard: pasteboard)
        } catch is CancellationError {
            throw OpenSelectionError.cancelled
        }

        let initialChangeCount = pasteboard.changeCount
        pasteboardCoordinator.markDelivering(for: session)

        do {
            let result = try await body(pasteboard)
            if concealed, pasteboard.changeCount != initialChangeCount {
                Self.attachConcealedMarkers(to: pasteboard, includeAutoGenerated: configuration.transientMarkers)
            }
            session.commitPermanent()
            return result
        } catch {
            if restoreOnError && pasteboard.changeCount != initialChangeCount {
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
