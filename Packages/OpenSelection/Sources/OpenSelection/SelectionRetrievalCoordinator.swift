// SelectionRetrievalCoordinator.swift
// OpenSelection
//
// Routes a selection-retrieval request through the gate (skip-roles / cursor class), resolves the
// app's retrieval mode, and delegates to the matching strategy. The blocking AX snapshot
// (AXElementInspector.inspect) runs off the cooperative pool on a dedicated queue, raced against
// configuration.axReadTimeout so a slow or unresponsive target app can never hang the caller.
import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation
import os

public struct CopyEvidence: Sendable, Equatable {
    public enum Strength: Int, Sendable, Comparable {
        case weak = 0
        case strong = 1

        public static func < (lhs: Strength, rhs: Strength) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    public let reason: String
    public let strength: Strength

    public init(_ reason: String, _ strength: Strength) {
        self.reason = reason
        self.strength = strength
    }
}

public struct CopyRequest: Sendable {
    public let trigger: SelectionRetrievalCoordinator.CopyTrigger
    public let evidence: CopyEvidence
    /// Weak evidence may trigger copy only when the target's Copy command is confirmed enabled.
    /// Defaults to false for compatibility with explicit/legacy capture callers.
    public let requiresEnabledCopyMenu: Bool

    public init(
        trigger: @escaping SelectionRetrievalCoordinator.CopyTrigger,
        evidence: CopyEvidence,
        requiresEnabledCopyMenu: Bool = false
    ) {
        self.trigger = trigger
        self.evidence = evidence
        self.requiresEnabledCopyMenu = requiresEnabledCopyMenu
    }

    @MainActor
    public func callAsFunction() {
        trigger()
    }
}

public struct SelectionRetrievalCoordinator: Sendable {
    public typealias TargetProvider = @Sendable (SelectionTrace?) -> AXElementInspector.Target
    public typealias SimpleTargetProvider = @Sendable () -> AXElementInspector.Target
    public typealias CopyTrigger = PasteboardCopyEngine.CopyTrigger
    public typealias LegacyCopyCapture = @Sendable (@escaping CopyTrigger) async -> SelectionResult?
    public typealias DetailedCopyCapture = @Sendable (CopyRequest) async -> SelectionReadResponse
    public typealias CopyCapture = @Sendable (CopyRequest) async -> SelectionResult?
    public typealias MenuPress = @Sendable (AXUIElement?) -> Void
    public typealias ScriptRunner = @Sendable (String) async throws -> String

    /// Dedicated concurrent queue for blocking AX work (the inspect snapshot and the Edit ▸ Copy
    /// AXPress). Concurrent so a blocked accessibility call cannot prevent later inspectWithWatchdog
    /// and pressCopyMenuWithWatchdog work from starting.
    private static let axInspectQueue = DispatchQueue(label: "com.openselection.ax-inspect", qos: .userInitiated, attributes: .concurrent)

    /// Regulates concurrent accessibility inspect and menu-press calls up to `configuration.axMaxConcurrentInspects`.
    private actor InspectConcurrencyGate {
        private var inFlight = 0
        func tryAcquire(limit: Int) -> Bool {
            guard inFlight < limit else { return false }
            inFlight += 1
            return true
        }
        func release() { inFlight -= 1 }
    }
    private static let inspectGate = InspectConcurrencyGate()

    public let configuration: SelectionConfiguration
    private let inspect: TargetProvider
    private let copyCapture: DetailedCopyCapture
    private let menuPress: MenuPress
    private let scriptRunner: ScriptRunner

    /// Designated initializer accepting a trace-aware target provider.
    public init(
        configuration: SelectionConfiguration = .default,
        inspect: @escaping TargetProvider = { trace in AXElementInspector.inspect(trace: trace) },
        copyCapture: CopyCapture? = nil,
        detailedCopyCapture: DetailedCopyCapture? = nil,
        menuPress: @escaping MenuPress = Self.pressEditCopyMenu,
        scriptRunner: @escaping ScriptRunner = Self.defaultScriptRunner
    ) {
        self.configuration = configuration
        self.inspect = inspect
        if let detailedCopyCapture {
            self.copyCapture = detailedCopyCapture
        } else if let copyCapture {
            self.copyCapture = { request in
                let result = await copyCapture(request)
                return SelectionReadResponse(result: result, status: Task.isCancelled ? .cancelled : (result == nil ? .noSelection : .selection))
            }
        } else {
            self.copyCapture = { request in
                await PasteboardCopyEngine(configuration: configuration).captureResponse(trigger: request.trigger)
            }
        }
        self.menuPress = menuPress
        self.scriptRunner = scriptRunner
    }

    /// Convenience initializer accepting a parameterless target provider.
    public init(
        configuration: SelectionConfiguration = .default,
        inspect: @escaping SimpleTargetProvider,
        copyCapture: CopyCapture? = nil,
        detailedCopyCapture: DetailedCopyCapture? = nil,
        menuPress: @escaping MenuPress = Self.pressEditCopyMenu,
        scriptRunner: @escaping ScriptRunner = Self.defaultScriptRunner
    ) {
        self.init(
            configuration: configuration,
            inspect: { _ in inspect() },
            copyCapture: copyCapture,
            detailedCopyCapture: detailedCopyCapture,
            menuPress: menuPress,
            scriptRunner: scriptRunner
        )
    }

    /// Convenience initializer accepting inspectWithTrace explicitly.
    public init(
        configuration: SelectionConfiguration = .default,
        inspectWithTrace: @escaping TargetProvider,
        copyCapture: CopyCapture? = nil,
        detailedCopyCapture: DetailedCopyCapture? = nil,
        menuPress: @escaping MenuPress = Self.pressEditCopyMenu,
        scriptRunner: @escaping ScriptRunner = Self.defaultScriptRunner
    ) {
        self.init(
            configuration: configuration,
            inspect: inspectWithTrace,
            copyCapture: copyCapture,
            detailedCopyCapture: detailedCopyCapture,
            menuPress: menuPress,
            scriptRunner: scriptRunner
        )
    }

    /// Overload supporting legacy copyCapture closures taking CopyTrigger directly.
    public init(
        configuration: SelectionConfiguration = .default,
        inspect: @escaping SimpleTargetProvider,
        legacyCopyCapture: @escaping LegacyCopyCapture,
        menuPress: @escaping MenuPress = Self.pressEditCopyMenu,
        scriptRunner: @escaping ScriptRunner = Self.defaultScriptRunner
    ) {
        self.init(
            configuration: configuration,
            inspect: { _ in inspect() },
            copyCapture: { request in await legacyCopyCapture(request.trigger) },
            menuPress: menuPress,
            scriptRunner: scriptRunner
        )
    }

    /// Overload supporting legacy copyCapture closures with trace-aware target provider.
    public init(
        configuration: SelectionConfiguration = .default,
        inspect: @escaping TargetProvider = { trace in AXElementInspector.inspect(trace: trace) },
        legacyCopyCapture: @escaping LegacyCopyCapture,
        menuPress: @escaping MenuPress = Self.pressEditCopyMenu,
        scriptRunner: @escaping ScriptRunner = Self.defaultScriptRunner
    ) {
        self.init(
            configuration: configuration,
            inspect: inspect,
            copyCapture: { request in await legacyCopyCapture(request.trigger) },
            menuPress: menuPress,
            scriptRunner: scriptRunner
        )
    }

    /// Default AppleScript runner for Office selection retrieval.
    public static func defaultScriptRunner(_ script: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var errorInfo: NSDictionary?
                let appleScript = NSAppleScript(source: script)
                let descriptor = appleScript?.executeAndReturnError(&errorInfo)
                if let errorInfo {
                    let message = (errorInfo[NSAppleScript.errorMessage] as? String) ?? "AppleScript error"
                    continuation.resume(throwing: NSError(domain: "OpenSelection.AppleScript", code: 1, userInfo: [NSLocalizedDescriptionKey: message]))
                } else if let descriptor {
                    continuation.resume(returning: Self.extractString(from: descriptor))
                } else {
                    continuation.resume(returning: "")
                }
            }
        }
    }

    /// Extracts text from AppleScript descriptors, recursively flattening nested lists (e.g. Excel cell ranges).
    public static func extractString(from descriptor: NSAppleEventDescriptor) -> String {
        if let str = descriptor.stringValue {
            return str
        }
        if descriptor.numberOfItems > 0 {
            var rows: [String] = []
            for i in 1...descriptor.numberOfItems {
                guard let item = descriptor.atIndex(i) else { continue }
                if item.numberOfItems > 0 {
                    var cols: [String] = []
                    for j in 1...item.numberOfItems {
                        if let cellStr = item.atIndex(j)?.stringValue {
                            cols.append(cellStr)
                        }
                    }
                    rows.append(cols.joined(separator: "\t"))
                } else if let val = item.stringValue {
                    rows.append(val)
                }
            }
            return rows.joined(separator: "\n")
        }
        return ""
    }

    /// Press the Edit ▸ Copy menu item in `app`'s menu bar.
    public static func pressEditCopyMenu(app: AXUIElement?) {
        AXMenuNavigator.press(.copy, in: app)
    }

    // MARK: - Retrieval Methods

    /// Reads the current selection and context details for an app under `policy` and `options`.
    public func retrieveResponse(
        for app: AppIdentity = AppIdentity(),
        policy: SelectionPolicy = .default,
        cursor: CursorClass = .unknown,
        options: SelectionReadOptions,
        trace: SelectionTrace? = nil
    ) async -> SelectionReadResponse {
        let activeTrace = trace ?? SelectionTrace.create(trigger: options.trigger)
        return await SelectionTrace.$current.withValue(activeTrace) {
            await retrieveTraced(
                for: app,
                policy: policy,
                cursor: cursor,
                options: options,
                trace: activeTrace,
                callerSuppliedTrace: trace != nil
            )
        }
    }

    /// Convenience for `NSRunningApplication` with `SelectionReadOptions`.
    public func retrieveResponse(
        for app: NSRunningApplication?,
        policy: SelectionPolicy = .default,
        cursor: CursorClass = .unknown,
        options: SelectionReadOptions,
        trace: SelectionTrace? = nil
    ) async -> SelectionReadResponse {
        await retrieveResponse(
            for: AppIdentity(app),
            policy: policy,
            cursor: cursor,
            options: options,
            trace: trace
        )
    }

    /// Reads the current selection and context details for an app under `policy`.
    public func retrieveResponse(
        for app: AppIdentity = AppIdentity(),
        policy: SelectionPolicy = .default,
        cursor: CursorClass = .unknown,
        isSelectAll: Bool = false,
        allowCopyFallback: Bool = true,
        requireCopyEvidence: Bool = true,
        trigger: TriggerSource = .programmatic,
        trace: SelectionTrace? = nil
    ) async -> SelectionReadResponse {
        let options = SelectionReadOptions(
            trigger: trigger,
            isSelectAll: isSelectAll,
            copyFallback: allowCopyFallback ? .automatic : .disabled,
            requireCopyEvidence: requireCopyEvidence
        )
        return await retrieveResponse(
            for: app,
            policy: policy,
            cursor: cursor,
            options: options,
            trace: trace
        )
    }

    private func retrieveTraced(
        for app: AppIdentity,
        policy: SelectionPolicy,
        cursor: CursorClass,
        options: SelectionReadOptions,
        trace activeTrace: SelectionTrace,
        callerSuppliedTrace: Bool
    ) async -> SelectionReadResponse {
        let bundleID = app.bundleIdentifier ?? "unknown"
        func finish(_ result: SelectionResult? = nil, _ editable: Bool = false,
                    _ status: SelectionReadStatus) -> SelectionReadResponse {
            activeTrace.recordReadStatus(status)
            activeTrace.complete(status: status, configured: policy.retrievalMode, winner: result?.strategy, bundleID: app.bundleIdentifier)
            let final: FinalOutcome = status == .cancelled ? .cancelled
                : result.map { .selection(strategy: $0.strategy, presence: .nonEmpty) } ?? .none
            let report = activeTrace.buildReport(outcome: final)
            if callerSuppliedTrace || DiagnosticsHub.shared.isReportRequired(outcome: final, elapsedMicros: activeTrace.elapsedMicros) {
                DiagnosticsHub.shared.emitReport(report)
                return SelectionReadResponse(result: result?.withDiagnostics(report), isEditable: editable, status: status, traceID: activeTrace.id.rawValue)
            }
            return SelectionReadResponse(result: result, isEditable: editable, status: status, traceID: activeTrace.id.rawValue)
        }
        if Task.isCancelled { return finish(nil, false, .cancelled) }
        if policy.disabled { return finish(nil, false, .policyBlocked) }

        activeTrace.log(.trace, .cascade, "retrieval started", fields: [
            "bundleID": .token(bundleID),
            "cursor": .token(cursor.rawValue)
        ])

        let target = await inspectWithWatchdog(trace: activeTrace)
        guard let target else {
            activeTrace.log(.trace, .ax, "ax inspect returned no target", fields: [
                "bundleID": .token(bundleID)
            ])
            return finish(nil, false, Task.isCancelled ? .cancelled : activeTrace.selectionReadStatus)
        }

        let isEditable = Self.isEditableContext(target)

        if let requestedPID = app.processIdentifier, let focusedApp = target.focusedApp {
            var inspectedPID: pid_t = 0
            let requested = FocusedAppIdentity.Descriptor(pid: requestedPID)
                ?? FocusedAppIdentity.Descriptor(processIdentifier: requestedPID,
                                                 bundleIdentifier: app.bundleIdentifier)
            let focusedPID: pid_t? = AXUIElementGetPid(focusedApp, &inspectedPID) == .success
                ? inspectedPID
                : nil
            let focused = focusedPID.flatMap { FocusedAppIdentity.Descriptor(pid: $0) }
            if !FocusedAppIdentity.accepts(requested: requested,
                                           focusedPID: focusedPID,
                                           focused: focused) {
                activeTrace.log(.warning, .ax, "focused app changed", fields: [
                    "requestedPID": .int(Int64(requestedPID)),
                    "focusedPID": focusedPID.map { .int(Int64($0)) } ?? .token("unavailable"),
                    "focusedBundle": .token(focused?.bundleIdentifier ?? "unknown")
                ])
                return finish(nil, false, .targetChanged)
            }
            if let focusedPID {
                if focusedPID != requestedPID, let focused {
                    activeTrace.log(.debug, .ax, "focused app accepted", fields: [
                        "requestedPID": .int(Int64(requestedPID)),
                        "focusedPID": .int(Int64(focusedPID)),
                        "focusedBundle": .token(focused.bundleIdentifier ?? "unknown")
                    ])
                }
            } else {
                // AXUIElementGetPid can fail on a transient or invalid helper element. Retrieval
                // intentionally proceeds on the requested app, but the unknown identity must stay
                // distinguishable from an exact PID match when diagnosing a missing popup.
                activeTrace.log(.debug, .ax, "focused app accepted", fields: [
                    "requestedPID": .int(Int64(requestedPID)),
                    "focusedPID": .token("unavailable"),
                    "focusedBundle": .token("unknown")
                ])
            }
        }
        var targetPID: pid_t = app.processIdentifier ?? 0
        if targetPID == 0, let axApp = target.focusedApp {
            var pid: pid_t = 0
            if AXUIElementGetPid(axApp, &pid) == .success {
                targetPID = pid
            }
        }
        if targetPID == 0 {
            targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        }

        var targetArch: TargetArchitecture
        #if arch(arm64)
        targetArch = .arm64
        #elseif arch(x86_64)
        targetArch = .x86_64
        #else
        targetArch = .unknown
        #endif

        var isRosetta = false
        if targetPID > 0, let running = NSRunningApplication(processIdentifier: targetPID) {
            #if arch(arm64)
            if running.executableArchitecture == NSBundleExecutableArchitectureX86_64 {
                targetArch = .x86_64
                isRosetta = true
            } else if running.executableArchitecture == NSBundleExecutableArchitectureARM64 {
                targetArch = .arm64
            }
            #elseif arch(x86_64)
            if running.executableArchitecture == NSBundleExecutableArchitectureX86_64 {
                targetArch = .x86_64
            }
            #endif
        }

        let targetSnapshot = TargetSnapshot(
            pid: targetPID,
            bundleID: app.bundleIdentifier ?? NSRunningApplication(processIdentifier: targetPID)?.bundleIdentifier,
            architecture: targetArch,
            isRosettaTranslated: isRosetta,
            framework: Self.frameworkFingerprint(for: app.bundleIdentifier),
            cursor: Self.cursorKind(from: cursor),
            windowBounds: target.bounds
        )
        activeTrace.recordTarget(targetSnapshot)

        // Gate 1: skip UI roles that can never hold a text selection.
        let isWeb = target.webArea != nil || target.role == "AXWebArea" || target.containedInRoles.contains("AXWebArea")
        if let role = target.role, policy.gate.skipRoles.contains(role) {
            if !(isWeb && role == "AXButton") {
                activeTrace.log(.debug, .gate, "role is gated", fields: [
                    "bundleID": .token(bundleID),
                    "role": .token(role)
                ])
                return finish(nil, isEditable, .copyBlocked)
            }
        }

        // Gate 2: only read when the cursor class suggests a text context.
        if cursor != .unknown, !policy.gate.allowedCursors.contains(cursor) {
            activeTrace.log(.debug, .gate, "cursor not allowed", fields: [
                "bundleID": .token(bundleID),
                "cursor": .token(cursor.rawValue)
            ])
            return finish(nil, isEditable, .copyBlocked)
        }

        // Whole-container select gesture (⌘A, ⌘L) landing on a row selection (Finder, Mail, table views)
        if options.isSelectAll, Self.isRowSelectionContext(target) {
            activeTrace.log(.debug, .gate, "select-all on row-selection element skipped")
            return finish(nil, isEditable, .copyBlocked)
        }

        activeTrace.log(.trace, .cascade, "gate passed", fields: [
            "bundleID": .token(bundleID),
            "strategy": .token(policy.retrievalMode.rawValue)
        ])

        let readResult = Self.nonBlank(await read(
            for: app,
            target: target,
            policy: policy,
            cursor: cursor,
            allowCopyFallback: options.allowCopyFallback,
            requireCopyEvidence: options.requireCopyEvidence,
            trace: activeTrace
        ))

        if Task.isCancelled { return finish(nil, isEditable, .cancelled) }
        if activeTrace.selectionReadStatus == .targetChanged { return finish(nil, isEditable, .targetChanged) }
        return finish(readResult, isEditable, readResult == nil ? activeTrace.selectionReadStatus : .selection)
    }

    /// Compatibility projection. New callers should use retrieveResponse to retain reasons.
    public func retrieveDetails(
        for app: AppIdentity = AppIdentity(), policy: SelectionPolicy = .default,
        cursor: CursorClass = .unknown, isSelectAll: Bool = false,
        allowCopyFallback: Bool = true, requireCopyEvidence: Bool = true,
        trigger: TriggerSource = .programmatic, trace: SelectionTrace? = nil
    ) async -> (result: SelectionResult?, isEditable: Bool) {
        let response = await retrieveResponse(for: app, policy: policy, cursor: cursor,
            isSelectAll: isSelectAll, allowCopyFallback: allowCopyFallback,
            requireCopyEvidence: requireCopyEvidence, trigger: trigger, trace: trace)
        return (response.result, response.isEditable)
    }

    /// Convenience for NSRunningApplication.
    public func retrieveDetails(
        for app: NSRunningApplication?,
        policy: SelectionPolicy = .default,
        cursor: CursorClass = .unknown,
        isSelectAll: Bool = false,
        allowCopyFallback: Bool = true,
        requireCopyEvidence: Bool = true,
        trigger: TriggerSource = .programmatic,
        trace: SelectionTrace? = nil
    ) async -> (result: SelectionResult?, isEditable: Bool) {
        await retrieveDetails(
            for: AppIdentity(app),
            policy: policy,
            cursor: cursor,
            isSelectAll: isSelectAll,
            allowCopyFallback: allowCopyFallback,
            requireCopyEvidence: requireCopyEvidence,
            trigger: trigger,
            trace: trace
        )
    }

    /// Reads the current selection for `app` under `policy`.
    public func retrieve(
        for app: AppIdentity = AppIdentity(),
        policy: SelectionPolicy = .default,
        cursor: CursorClass = .unknown,
        isSelectAll: Bool = false,
        allowCopyFallback: Bool = true,
        requireCopyEvidence: Bool = true,
        trigger: TriggerSource = .programmatic,
        trace: SelectionTrace? = nil
    ) async -> SelectionResult? {
        await retrieveDetails(
            for: app,
            policy: policy,
            cursor: cursor,
            isSelectAll: isSelectAll,
            allowCopyFallback: allowCopyFallback,
            requireCopyEvidence: requireCopyEvidence,
            trigger: trigger,
            trace: trace
        ).result
    }

    /// Convenience for NSRunningApplication.
    public func retrieve(
        for app: NSRunningApplication?,
        policy: SelectionPolicy = .default,
        cursor: CursorClass = .unknown,
        isSelectAll: Bool = false,
        allowCopyFallback: Bool = true,
        requireCopyEvidence: Bool = true,
        trigger: TriggerSource = .programmatic,
        trace: SelectionTrace? = nil
    ) async -> SelectionResult? {
        await retrieve(
            for: AppIdentity(app),
            policy: policy,
            cursor: cursor,
            isSelectAll: isSelectAll,
            allowCopyFallback: allowCopyFallback,
            requireCopyEvidence: requireCopyEvidence,
            trigger: trigger,
            trace: trace
        )
    }

    // MARK: - Internal Cascade & Execution

    private func read(
        for app: AppIdentity,
        target: AXElementInspector.Target,
        policy: SelectionPolicy,
        cursor: CursorClass,
        allowCopyFallback: Bool = true,
        requireCopyEvidence: Bool = true,
        trace: SelectionTrace
    ) async -> SelectionResult? {
        let bundleID = app.bundleIdentifier ?? "unknown"
        var strategies = strategyCascade(for: policy, target: target, bundleIdentifier: app.bundleIdentifier)
        if !allowCopyFallback {
            if strategies.contains(.keyboardCopy) || strategies.contains(.menuCopy) { trace.recordReadStatus(.copyBlocked) }
            let nonCopy = strategies.filter { $0 != .keyboardCopy && $0 != .menuCopy }
            if nonCopy.isEmpty {
                // The overlay gate forbids the synthetic ⌘C, not reading. An app whose cascade is
                // copy-only (Typora, CotEditor) would otherwise be left with nothing to try and
                // return nil, so the popup never appears while any overlay is up. The AX strategies
                // post no events, so degrading to them keeps the gate's promise and can still read
                // the selection (Electron/web views expose it via AXWebArea).
                strategies = [.axTextControl, .axWebArea]
                trace.log(.trace, .gate, "overlay gate active, trying ax only", fields: ["bundleID": .token(bundleID)])
            } else {
                strategies = nonCopy
            }
        }

        for (index, strategy) in strategies.enumerated() {
            guard !Task.isCancelled else { trace.recordReadStatus(.cancelled); return nil }
            let attemptStart = UInt32(min(UInt64(UInt32.max), trace.elapsedMicros))
            if index > 0 {
                let previous = strategies[index - 1]
                trace.log(.trace, .cascade, "strategy fallback", fields: [
                    "bundleID": .token(bundleID),
                    "fromStrategy": .token(previous.rawValue),
                    "toStrategy": .token(strategy.rawValue)
                ])
            }
            var evidence: CopyEvidence? = nil
            if strategy == .keyboardCopy || strategy == .menuCopy {
                if requireCopyEvidence {
                    if let initial = Self.copyEvidence(
                        strategy,
                        target: target,
                        cursor: cursor,
                        bundleID: app.bundleIdentifier,
                        isFallbackFromAX: index > 0,
                        trigger: trace.trigger
                    ) {
                        let ev = await settledCopyEvidence(
                            initial,
                            strategy: strategy,
                            cursor: cursor,
                            bundleID: app.bundleIdentifier,
                            isFallbackFromAX: index > 0,
                            trace: trace
                        )
                        evidence = ev
                        trace.log(.trace, .gate, "copy strategy permitted", fields: [
                            "bundleID": .token(bundleID),
                            "strategy": .token(strategy.rawValue),
                            "evidence": .token(ev.reason)
                        ])
                    } else {
                        trace.recordReadStatus(.copyBlocked)
                        trace.log(.debug, .gate, "copy strategy skipped, no evidence", fields: [
                            "bundleID": .token(bundleID),
                            "strategy": .token(strategy.rawValue),
                            "cursor": .token(cursor.rawValue),
                            "role": .token(target.role ?? "none"),
                            "ancestorRoles": .token(target.containedInRoles.sorted().joined(separator: ","))
                        ])
                        let duration = UInt32(min(UInt64(UInt32.max), trace.elapsedMicros - UInt64(attemptStart)))
                        trace.recordAttempt(StrategyAttempt(
                            strategy: strategy,
                            outcome: .skipped(.noTextEvidence),
                            startOffsetMicros: attemptStart,
                            durationMicros: duration
                        ))
                        continue
                    }
                } else {
                    evidence = CopyEvidence("waived-ax-blind-surface", .strong)
                }
            }
            let (rawResult, outcome) = await run(
                strategy,
                app: app,
                target: target,
                evidence: evidence,
                requiresEnabledCopyMenu: requireCopyEvidence,
                settleWebArea: !(allowCopyFallback && requireCopyEvidence
                    && Self.canAvoidWebAreaSettle(target, cursor: cursor, trigger: trace.trigger)),
                trace: trace
            )
            if trace.selectionReadStatus == .targetChanged || trace.selectionReadStatus == .cancelled {
                return nil
            }
            if let result = Self.nonBlank(rawResult) {
                let duration = UInt32(min(UInt64(UInt32.max), trace.elapsedMicros - UInt64(attemptStart)))
                trace.recordAttempt(StrategyAttempt(
                    strategy: strategy,
                    outcome: .succeeded,
                    startOffsetMicros: attemptStart,
                    durationMicros: duration
                ))
                if index > 0 {
                    trace.log(.trace, .cascade, "fallback strategy succeeded", fields: [
                        "bundleID": .token(bundleID),
                        "strategy": .token(strategy.rawValue)
                    ])
                } else {
                    trace.log(.trace, .cascade, "primary strategy succeeded", fields: [
                        "bundleID": .token(bundleID),
                        "strategy": .token(strategy.rawValue)
                    ])
                }
                return await enrichRichContent(
                    result,
                    strategy: strategy,
                    app: app,
                    target: target,
                    allowCopyFallback: allowCopyFallback,
                    trace: trace
                )
            } else {
                switch outcome {
                case .timedOut: trace.recordReadStatus(.timedOut)
                case .cancelled: trace.recordReadStatus(.cancelled)
                case .failed: trace.recordReadStatus(.failed)
                default: break
                }
                let duration = UInt32(min(UInt64(UInt32.max), trace.elapsedMicros - UInt64(attemptStart)))
                trace.recordAttempt(StrategyAttempt(
                    strategy: strategy,
                    outcome: outcome,
                    startOffsetMicros: attemptStart,
                    durationMicros: duration
                ))
            }
        }
        trace.log(.trace, .cascade, "all strategies exhausted", fields: ["bundleID": .token(bundleID)])
        return nil
    }

    private static func cursorKind(from cursor: CursorClass) -> CursorKind {
        switch cursor {
        case .beam: return .iBeam
        case .arrow: return .arrow
        case .pointingHand: return .pointingHand
        default: return .other
        }
    }

    private static func frameworkFingerprint(for bundleID: String?) -> FrameworkFingerprint {
        guard let bundleID else { return .unknown }
        if AppMatching.isBrowser(bundleID) {
            return bundleID == "com.apple.Safari" ? .webkit : .chromium
        }
        if AppMatching.isMultiProcess(bundleID) {
            return .electron
        }
        if AppMatching.isMicrosoftOffice(bundleID) {
            return .office
        }
        if AppMatching.isTerminal(bundleID) {
            return .terminal
        }
        return .native
    }

    private func enrichRichContent(
        _ result: SelectionResult,
        strategy: SelectionStrategy,
        app: AppIdentity,
        target: AXElementInspector.Target,
        allowCopyFallback: Bool = true,
        trace: SelectionTrace
    ) async -> SelectionResult {
        guard configuration.enrichRichContent else { return result }
        guard allowCopyFallback else { return result }
        guard result.html == nil && result.rtf == nil else { return result }
        guard strategy != .keyboardCopy && strategy != .menuCopy && strategy != .officeScript else { return result }
        guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { return result }
        // The winning result is substantial text read from the target app by a non-copy strategy
        // (copy strategies are excluded above), so a real text selection is already established.
        // Checking `target` for evidence here would be wrong anyway: the web-area cascade may have
        // retrieved the text from a fresh settle-retry snapshot, leaving `target` (the original
        // inspect) stale and evidence-free.
        let bundleIsBrowser = AppMatching.isBrowser(bundleID)
        let isMultiProcessApp = AppMatching.isMultiProcess(bundleID)
        let isRichDocumentApp = AppMatching.isRichDocumentApp(bundleID)
        let hasWebArea = target.webArea != nil || target.role == "AXWebArea" || target.containedInRoles.contains("AXWebArea")
        guard bundleIsBrowser || isMultiProcessApp || isRichDocumentApp || hasWebArea else { return result }
        trace.log(.debug, .enrichment, "enriching via pasteboard rich capture", fields: ["bundleID": .token(bundleID)])
        // Keep the capture when it carries anything the AX read cannot express: HTML, RTF,
        // multi-line text, or app-private pasteboard flavors (e.g. `com.apple.notes.richtext`).
        // A single-line capture with only flavors must still replace the flavorless AX result.
        let (capturedRaw, _) = await run(
            .keyboardCopy,
            app: app,
            target: target,
            evidence: CopyEvidence("rich-enrichment", .strong),
            requiresEnabledCopyMenu: false,
            trace: trace
        )
        guard let captured = Self.nonBlank(capturedRaw),
              captured.html != nil || captured.rtf != nil || !captured.flavors.isEmpty || captured.text.contains("\n") else {
            return result
        }
        return SelectionResult(
            text: captured.text,
            bounds: result.bounds ?? captured.bounds,
            html: captured.html,
            rtf: captured.rtf,
            flavors: captured.flavors,
            sourceApp: result.sourceApp,
            strategy: strategy,
            isEditable: result.isEditable
        )
    }

    private func strategyCascade(
        for policy: SelectionPolicy,
        target: AXElementInspector.Target,
        bundleIdentifier: String?
    ) -> [SelectionStrategy] {
        switch policy.retrievalMode {
        case .axTextControl:
            if let bundleIdentifier, Self.isMicrosoftOffice(bundleIdentifier) {
                return [.officeScript]
            }
            if target.webArea != nil || target.role == "AXWebArea" || target.containedInRoles.contains("AXWebArea") {
                return [.axWebArea, .keyboardCopy]
            }
            if bundleIdentifier == "com.apple.Preview" {
                return [.axTextControl, .keyboardCopy]
            }
            if let bundleIdentifier, AppMatching.isStrictlyNative(bundleIdentifier) {
                return [.axTextControl]
            }
            return [.axTextControl, .keyboardCopy]

        case .axWebArea, .browserScript:
            return [.axWebArea, .keyboardCopy]

        case .menuCopy:
            return [.menuCopy]

        case .keyboardCopy:
            // Electron/Chromium apps (Discord, Slack, VS Code, Linear…) expose their selection
            // through AX once accessibility is active. Try those non-destructive reads before
            // posting a synthetic ⌘C, so the copy is a genuine last resort rather than the
            // default even when AX can see the selection.
            if AppMatching.isMultiProcess(bundleIdentifier) {
                if target.webArea != nil || target.role == "AXWebArea" || target.containedInRoles.contains("AXWebArea") {
                    return [.axWebArea, .keyboardCopy]
                }
                return [.axTextControl, .keyboardCopy]
            }
            return [.keyboardCopy]

        case .officeScript:
            return [.officeScript]
        }
    }

    /// A native static-text list has no web selection surface to settle. Read AX once,
    /// then let the existing weak-evidence Copy gate decide whether capture is safe.
    /// Genuine web areas and marker-bearing targets retain the full settle policy.
    internal static func canAvoidWebAreaSettle(
        _ target: AXElementInspector.Target, cursor: CursorClass, trigger: TriggerSource?
    ) -> Bool {
        guard target.role == "AXStaticText", target.containedInRoles.contains("AXList"),
              target.webArea == nil, !target.containedInRoles.contains("AXWebArea"),
              target.selectedTextMarkerRange == nil,
              let evidence = copyEvidence(.keyboardCopy, target: target, cursor: cursor, trigger: trigger),
              evidence.strength == .weak
        else { return false }
        return true
    }

    private func run(
        _ strategy: SelectionStrategy,
        app: AppIdentity,
        target: AXElementInspector.Target,
        evidence: CopyEvidence? = nil,
        requiresEnabledCopyMenu: Bool,
        settleWebArea: Bool = true,
        trace: SelectionTrace? = nil
    ) async -> (result: SelectionResult?, outcome: StrategyOutcome) {
        switch strategy {
        case .axTextControl:
            if let res = AXTextControlStrategy.read(from: target) {
                return (res, .succeeded)
            }
            if let len = Self.rangeLength(of: target), len == 0 {
                return (nil, .empty(.rangeZero))
            }
            return (nil, .empty(.noSelection))

        case .axWebArea:
            let phaseStart = trace?.elapsedMicros ?? 0
            defer { if let trace { trace.addMetric("webAreaMicros", trace.elapsedMicros - phaseStart) } }
            var snapshot: AXElementInspector.Target? = target
            var attempts = 0
            let maxAttempts = settleWebArea ? configuration.webAreaSettleMaxRetries : 1
            while attempts < maxAttempts {
                if let snapshot, let result = AXWebAreaStrategy.read(from: snapshot) {
                    return (result, .succeeded)
                }
                attempts += 1
                if attempts < maxAttempts {
                    trace?.addMetric("webAreaRetries")
                    try? await Task.sleep(nanoseconds: UInt64(configuration.webAreaSettleInterval * 1_000_000_000))
                    if let element = snapshot?.webArea ?? snapshot?.focusedElement,
                       let result = AXWebAreaStrategy.pollFresh(from: element) {
                        return (result, .succeeded)
                    }
                    snapshot = await inspectWithWatchdog(trace: trace)
                }
            }
            return (nil, .empty(.noSelection))

        case .officeScript:
            return await runOfficeScript(for: app, target: target, trace: trace)

        case .browserScript:
            return (nil, .skipped(.noTextEvidence))

        case .menuCopy, .keyboardCopy:
            let trigger: CopyTrigger
            switch strategy {
            case .menuCopy:
                let press = menuPress
                let timeout = configuration.axReadTimeout
                let maxConcurrent = configuration.axMaxConcurrentInspects
                trigger = {
                    Task.detached {
                        await SelectionTrace.$current.withValue(trace) {
                            await Self.pressCopyMenuWithWatchdog(
                                app: target.focusedApp, press: press,
                                timeout: timeout, maxConcurrent: maxConcurrent)
                        }
                    }
                }
            case .keyboardCopy:
                let copyKey = configuration.copyVirtualKey
                trigger = { KeyboardEventPoster.postKey(keyCode: copyKey, flags: .maskCommand) }
            default:
                return (nil, .empty(.noSelection))
            }
            let request = CopyRequest(
                trigger: trigger,
                evidence: evidence ?? CopyEvidence("unspecified", .weak),
                requiresEnabledCopyMenu: requiresEnabledCopyMenu
            )
            let response = await copyCapture(request)
            guard let captured = response.result else {
                trace?.recordReadStatus(response.status)
                switch response.status {
                case .cancelled: return (nil, .cancelled)
                case .timedOut: return (nil, .timedOut)
                default: return (nil, .empty(.noSelection))
                }
            }
            let res = SelectionResult(
                text: captured.text,
                bounds: target.bounds,
                html: captured.html,
                rtf: captured.rtf,
                flavors: captured.flavors,
                sourceApp: nil,
                strategy: strategy,
                isEditable: false
            )
            return (res, .succeeded)
        }
    }

    // MARK: - Office Scripts

    public static func isMicrosoftOffice(_ bundleIdentifier: String?) -> Bool {
        AppMatching.isMicrosoftOffice(bundleIdentifier)
    }

    public static func officeScript(for bundleIdentifier: String) -> String? {
        switch bundleIdentifier {
        case "com.microsoft.Word":
            return "tell application id \"com.microsoft.Word\" to if (count of documents) > 0 then return content of text object of selection"
        case "com.microsoft.Excel":
            return "tell application id \"com.microsoft.Excel\" to if (count of workbooks) > 0 then return string value of selection"
        case "com.microsoft.Powerpoint":
            // PowerPoint's app-level `selection` does not resolve to the document window's
            // selection, so `text range of selection` throws -1728. The working reference is
            // `selection of active window`; the type guard returns empty instead of throwing when
            // a shape or slide (rather than text) is selected.
            return """
            tell application id "com.microsoft.Powerpoint"
                if (count of presentations) = 0 then return ""
                try
                    if (selection type of selection of active window) is selection type text then
                        return content of text range of selection of active window
                    end if
                end try
                return ""
            end tell
            """
        default:
            return nil
        }
    }

    private func runOfficeScript(
        for app: AppIdentity,
        target: AXElementInspector.Target,
        trace: SelectionTrace? = nil
    ) async -> (result: SelectionResult?, outcome: StrategyOutcome) {
        guard let bundleID = app.bundleIdentifier else { return (nil, .empty(.noSelection)) }
        guard let script = Self.officeScript(for: bundleID) else {
            trace?.log(.warning, .cascade, "office script template missing", fields: ["bundleID": .token(bundleID)])
            return (nil, .failed(.scriptError))
        }
        do {
            let timeout = configuration.officeScriptTimeout
            let runner = scriptRunner
            let output = try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask {
                    try await runner(script)
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    throw CancellationError()
                }
                let first = try await group.next()!
                group.cancelAll()
                return first
            }
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "missing value" else { return (nil, .empty(.noSelection)) }
            return (SelectionResult(
                text: trimmed,
                bounds: target.bounds,
                strategy: .officeScript,
                isEditable: true
            ), .succeeded)
        } catch is CancellationError {
            trace?.log(.warning, .cascade, "office script timed out", fields: [
                "bundleID": .token(bundleID),
                "timeoutMicros": .micros(UInt32(configuration.officeScriptTimeout * 1_000_000))
            ])
            return (nil, .timedOut)
        } catch {
            trace?.log(.warning, .cascade, "office script failed", fields: ["bundleID": .token(bundleID)])
            return (nil, .failed(.scriptError))
        }
    }

    // MARK: - Watchdog AX Workers

    private func inspectWithWatchdog(trace: SelectionTrace? = nil) async -> AXElementInspector.Target? {
        let phaseStart = trace?.elapsedMicros ?? 0
        trace?.addMetric("axInspects")
        defer { if let trace { trace.addMetric("axInspectMicros", trace.elapsedMicros - phaseStart) } }
        guard await Self.inspectGate.tryAcquire(limit: configuration.axMaxConcurrentInspects) else {
            trace?.recordReadStatus(.busy)
            trace?.log(.warning, .ax, "inspect concurrency cap reached")
            return nil
        }
        let inspect = self.inspect
        let timeoutSeconds = self.configuration.axReadTimeout
        // Each attempt gets a fresh watchdog-sized AX budget on the shared trace: lagging but
        // responsive apps keep full per-attempt behavior, while a stalled app's worker aborts
        // near the deadline instead of parking (and holding its gate permit) far past it.
        //
        // Known overlap: a still-parked worker from an earlier attempt can observe a retry's
        // refreshed deadline and keep querying past its own watchdog. Per-call caps bound
        // that overrun to ~one extra budget, so the gate degrades transiently instead of
        // wedging; per-worker deadlines would need a `TargetProvider` signature change, and
        // sharing one trace keeps settle diagnostics correlated.
        trace?.refreshDeadline(Date().addingTimeInterval(timeoutSeconds))
        return await withCheckedContinuation { (continuation: CheckedContinuation<AXElementInspector.Target?, Never>) in
            let resume = OnceResume<AXElementInspector.Target?>()
            let timeout = TaskBox()

            timeout.set(Task {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                if resume.resume(continuation, with: nil, beforeResume: { trace?.recordReadStatus(.timedOut) }) {
                    trace?.log(.warning, .ax, "ax inspect deadline exceeded", fields: [
                        "timeoutMicros": .micros(UInt32(timeoutSeconds * 1_000_000))
                    ])
                }
            })

            Self.axInspectQueue.async {
                let target = inspect(trace)
                Task {
                    await Self.inspectGate.release()
                    if resume.resume(continuation, with: target) { timeout.cancel() }
                }
            }
        }
    }

    private static func pressCopyMenuWithWatchdog(
        app: AXUIElement?,
        press: @escaping MenuPress,
        timeout: TimeInterval,
        maxConcurrent: Int
    ) async {
        guard await inspectGate.tryAcquire(limit: maxConcurrent) else {
            return
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resume = OnceResume<Void>()
            let watchdog = TaskBox()

            watchdog.set(Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if resume.resume(continuation, with: ()) {
                    DiagnosticsHub.shared.log(.warning, .ax, "menu press deadline exceeded", fields: [
                        "timeoutMicros": .micros(UInt32(timeout * 1_000_000))
                    ])
                }
            })

            nonisolated(unsafe) let element = app
            axInspectQueue.async {
                press(element)
                Task {
                    await inspectGate.release()
                    if resume.resume(continuation, with: ()) { watchdog.cancel() }
                }
            }
        }
    }

    // MARK: - Utilities

    public static func isEditableContext(_ target: AXElementInspector.Target) -> Bool {
        let editableRoles: Set<String> = [
            "AXTextField",
            "AXTextArea",
            "AXComboBox",
            "AXSearchField"
        ]
        // Positive settable proof wins even for a non-standard role: a contenteditable web
        // editor often reports a web area instead of a text control.
        if target.isValueSettable == true || target.isSelectedTextSettable == true {
            return true
        }
        guard let role = target.role, editableRoles.contains(role) else { return false }
        // A standard text control that reports both attributes non-settable is read-only.
        // A selected-text range alone means selectable, not editable.
        if target.isValueSettable == false && target.isSelectedTextSettable == false {
            return false
        }
        // The settable read is unavailable; keep the role fallback rather than hiding editing
        // in apps with a partial AX implementation.
        return true
    }

    /// Text-control roles that justify a copy-based read on their own. Deliberately excludes
    /// `AXWebArea`: an Electron canvas (Figma) lives inside a web area, so counting it as text
    /// evidence would let a plain object drag through.
    static let textEvidenceRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXSearchField",
        "AXComboBox"
    ]

    /// Returns the matching text-selection signal when a copy strategy is justified, else `nil`.
    ///
    /// Copy and menu strategies post a real, system-wide side effect (a ⌘C or an Edit ▸ Copy
    /// press), so they must be justified by positive evidence that text is actually selected.
    /// Without this, an app classified as copy-based fires ⌘C on every qualifying gesture — e.g.
    /// dragging a Figma object mutates Figma's selection and undo state instead of reading text.
    ///
    /// Strong evidence is `AXSelectedText` with content, a resolved
    /// `AXStringForTextMarkerRange` with content, or a *non-empty* `AXSelectedTextRange`.
    /// An I-beam cursor or text-control role is weak context evidence and needs a confirmed enabled
    /// Copy menu before automatic capture can post a shortcut.
    /// `isTextBearing` is intentionally *not* used here: it returns true whenever
    /// `webArea != nil` or an ancestor is `AXWebArea`.
    ///
    /// Two AX signals are deliberately excluded because they are non-nil even without a text
    /// selection in Electron/web canvases (Figma on its canvas): a collapsed caret exposes an
    /// `AXSelectedTextRange` with length 0 (so the range must have positive length), and a web
    /// area exposes a non-nil `AXSelectedTextMarkerRange` regardless — so only a marker range that
    /// *resolves to text* counts.
    static func rangeLength(of target: AXElementInspector.Target) -> Int? {
        guard let range = target.selectedTextRange, CFGetTypeID(range) == AXValueGetTypeID() else { return nil }
        var cfRange = CFRange()
        if AXValueGetValue(range as! AXValue, .cfRange, &cfRange) {
            return cfRange.length
        }
        return nil
    }

    static func copyEvidence(
        _ strategy: SelectionStrategy,
        target: AXElementInspector.Target,
        cursor: CursorClass,
        bundleID: String? = nil,
        isFallbackFromAX: Bool = false,
        trigger: TriggerSource? = nil
    ) -> CopyEvidence? {
        guard strategy == .keyboardCopy || strategy == .menuCopy else { return nil }

        // AX-positive signals are always strong.
        if TextSanitizer.isSubstantial(target.selectedText) { return .init("ax-selected-text", .strong) }
        if TextSanitizer.isSubstantial(target.selectedMarkerText) { return .init("ax-marker-text", .strong) }

        let rangeLength = Self.rangeLength(of: target)
        if let len = rangeLength, len > 0 { return .init("ax-selected-text-range", .strong) }

        // A text selection signal above wins over the focused element's broader structural role.
        // Without one, image and collection/item surfaces describe selected objects, not text.
        // Static text can be selectable inside a document list without being a selected row.
        // This supplies only weak context; automatic Copy still requires an enabled menu.
        let isStaticTextListGesture = target.role == "AXStaticText"
            && target.containedInRoles.contains("AXList")
            && target.containedInRoles.isDisjoint(with: nonTextSelectionRoles.subtracting(["AXList"]))
            && cursor == .beam
            && trigger.map { selectionGestureTriggers.contains($0) } == true
        // SwiftUI Lists/Tables wrap selectable content in AXGroup/AXHostingView inside AXCell/AXRow.
        // Unlike AppKit row selections, Copy stays disabled unless text is actually selected, so a
        // completed selection gesture can safely defer to the enabled-Copy-menu gate.
        let isHostingViewListGesture = target.role == "AXGroup"
            && target.subRole == "AXHostingView"
            && target.containedInRoles.isDisjoint(with: ["AXImage", "AXCollection", "AXGrid"])
            && trigger.map { selectionGestureTriggers.contains($0) } == true
        // Chromium/Firefox can hit-test a text run to an embedded image (a video surface, a canvas,
        // a poster frame) while the page still holds a real text selection. An I-beam at the
        // gesture plus a web-area ancestor is text context, not a selected object; the enabled
        // Copy-menu gate still vets the weak evidence before any synthetic ⌘C is posted.
        let isWebImageTextGesture = target.role == "AXImage"
            && target.containedInRoles.contains("AXWebArea")
            && cursor == .beam
            && trigger.map { selectionGestureTriggers.contains($0) } == true
            && bundleID.map(AppMatching.isBrowser) == true
        if Self.isNonTextSelectionContext(target),
           !isStaticTextListGesture, !isHostingViewListGesture, !isWebImageTextGesture { return nil }

        let isTextControl = target.role.map { textEvidenceRoles.contains($0) } == true
            || !target.containedInRoles.isDisjoint(with: textEvidenceRoles)

        if cursor == .beam {
            // The I-beam establishes a text context, but it does not prove text is selected.
            return .init(isTextControl ? "beam-cursor+text-control" : "beam-cursor", .weak)
        }
        if isTextControl { return .init("ax-text-control", .weak) }

        let exposesWebContent = target.webArea != nil || target.role == "AXWebArea"
            || target.containedInRoles.contains("AXWebArea")

        if let bundleID, AppMatching.isBrowser(bundleID) {
            // WebKit (Safari/Orion) exposes DOM selections natively through AXWebArea, so an
            // exposed web area with no selection on a non-text cursor means nothing is selected.
            // Chromium/Firefox/Arc can expose an AXWebArea container while still hiding the text
            // selection from AX, so they still need the weak fallback (gated on enabled Copy).
            let isWebKitBrowser = AppMatching.matchesAny(AppMatching.safariGroup, bundleID: bundleID)
            if !(isWebKitBrowser && exposesWebContent) {
                if isFallbackFromAX { return .init("ax-empty-browser-fallback", .weak) }
                if cursor == .unknown || cursor == .pointingHand { return .init("browser-cursor:\(cursor.rawValue)", .weak) }
            }
        }
        // Electron pages often show an arrow or custom cursor over selectable text, and with no
        // AX tree the selection is invisible to AX. A completed drag or multi-click is still
        // selection intent; as weak evidence it posts Copy only if the Copy command is confirmed
        // enabled. A web area that AX *does* expose and that reports no selected text is a
        // contrary signal (a Figma canvas object drag), so it never qualifies.
        if let trigger, selectionGestureTriggers.contains(trigger), !exposesWebContent {
            return .init("selection-gesture:\(trigger.raw)", .weak)
        }
        return nil
    }

    /// Triggers that fire only after the monitor confirmed a drag past the movement threshold
    /// or a multi-click. A press-and-hold or keyboard trigger is not selection intent by itself.
    static let selectionGestureTriggers: [TriggerSource] = [.dragEnd, .doubleClick, .mouseUp]

    /// Upgrades a weak text-control evidence verdict by briefly re-inspecting the target.
    ///
    /// On the first touch after a target app has been idle, its AX state can lag the gesture that
    /// just made the selection: the inspect resolves the text-control role but `AXSelectedText`
    /// still reads empty, so the verdict degrades to `ax-text-control`/`beam-cursor+text-control`
    /// (weak) and the copy is then refused downstream for a selection that exists. A short
    /// re-inspect — mirroring the AXWebArea settle retries — lets the lagging read settle into
    /// strong evidence before the verdict reaches the menu gate. Anything but a strictly stronger
    /// verdict keeps the original evidence: a re-inspect that comes back worse must not downgrade
    /// the gate (and an app whose AX state genuinely reports no selection keeps the weak verdict,
    /// which the menu gate still vets).
    private func settledCopyEvidence(
        _ evidence: CopyEvidence,
        strategy: SelectionStrategy,
        cursor: CursorClass,
        bundleID: String?,
        isFallbackFromAX: Bool,
        trace: SelectionTrace
    ) async -> CopyEvidence {
        guard evidence.strength == .weak,
              evidence.reason == "ax-text-control" || evidence.reason == "beam-cursor+text-control"
        else { return evidence }
        let phaseStart = trace.elapsedMicros
        defer { trace.addMetric("evidenceSettleMicros", trace.elapsedMicros - phaseStart) }
        let maxRetries = max(0, configuration.evidenceSettleMaxRetries)
        for _ in 0..<maxRetries {
            trace.addMetric("evidenceRetries")
            if Task.isCancelled { return evidence }
            try? await Task.sleep(nanoseconds: UInt64(configuration.evidenceSettleInterval * 1_000_000_000))
            guard let fresh = await inspectWithWatchdog(trace: trace) else { return evidence }
            guard let candidate = Self.copyEvidence(
                strategy,
                target: fresh,
                cursor: cursor,
                bundleID: bundleID,
                isFallbackFromAX: isFallbackFromAX,
                trigger: trace.trigger
            ), candidate.strength > evidence.strength
            else { continue }
            trace.log(.trace, .gate, "copy evidence settled", fields: [
                "from": .token(evidence.reason),
                "to": .token(candidate.reason)
            ])
            return candidate
        }
        return evidence
    }

    private static func nonBlank(_ result: SelectionResult?) -> SelectionResult? {
        guard let result else { return nil }
        guard TextSanitizer.isSubstantial(result.text) else { return nil }
        return result
    }

    private static let rowSelectionRoles: Set<String> = [
        "AXTable", "AXOutline", "AXBrowser", "AXList", "AXRow", "AXCell", "AXColumn", "AXGrid", "AXCollection"
    ]

    private static let nonTextSelectionRoles: Set<String> = rowSelectionRoles.union(["AXImage"])

    private static func isNonTextSelectionContext(_ target: AXElementInspector.Target) -> Bool {
        // An element that is itself an image or collection remains a non-text surface until a
        // strong selected-text signal above proves otherwise.
        if target.role == "AXImage" || target.role == "AXCollection" { return true }

        // Editable controls nested in rows/collections are legitimate text surfaces. Let their
        // weak role evidence settle and require the enabled-menu check if AX still lags.
        if target.role.map({ textEvidenceRoles.contains($0) }) == true
            || !target.containedInRoles.isDisjoint(with: textEvidenceRoles) {
            return false
        }

        if let role = target.role, nonTextSelectionRoles.contains(role) { return true }
        return !target.containedInRoles.isDisjoint(with: nonTextSelectionRoles)
    }

    private static func isRowSelectionContext(_ target: AXElementInspector.Target) -> Bool {
        if isTextBearing(target) { return false }
        if let role = target.role, rowSelectionRoles.contains(role) { return true }
        return !target.containedInRoles.isDisjoint(with: rowSelectionRoles)
    }

    private static func isTextBearing(_ target: AXElementInspector.Target) -> Bool {
        if target.selectedTextRange != nil { return true }
        let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXWebArea"]
        if let role = target.role, textRoles.contains(role) { return true }
        if !target.containedInRoles.isDisjoint(with: textRoles) { return true }
        return target.webArea != nil
    }
}
