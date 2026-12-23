// SelectionRetrievalCoordinator.swift
// OpenSelection
//
// Routes a selection-retrieval request through the gate (skip-roles / cursor class), resolves the
// app's capture policy, and delegates to the matching strategy cascade. Blocking AX snapshots run
// off the cooperative pool on a dedicated queue, raced against `configuration.axReadTimeout`.
package import AppKit
@preconcurrency package import ApplicationServices
internal import CoreGraphics
package import Foundation
package import OpenSelectionCore
internal import os

internal struct CopyEvidence: Sendable, Equatable {
    enum Strength: Int, Sendable, Comparable {
        case weak = 0
        case strong = 1

        static func < (lhs: Strength, rhs: Strength) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    let kind: EvidenceKind
    let strength: Strength

    init(_ kind: EvidenceKind, _ strength: Strength) {
        self.kind = kind
        self.strength = strength
    }
}

package struct CopyFallbackGateResult: Sendable, Equatable {
    package let blockStatus: InternalReadStatus?
    package let overlayPresent: Bool
    package let safetyPrechecked: Bool

    package static let allowed = CopyFallbackGateResult(blockStatus: nil, overlayPresent: false, safetyPrechecked: true)

    package static func blocked(_ status: InternalReadStatus, overlayPresent: Bool = false) -> CopyFallbackGateResult {
        CopyFallbackGateResult(blockStatus: status, overlayPresent: overlayPresent, safetyPrechecked: false)
    }
}

package typealias CopyFallbackGate = @MainActor @Sendable () -> CopyFallbackGateResult

internal struct CopyRequest: Sendable {
    let trigger: PasteboardCopyEngine.CopyTrigger
    let asyncTrigger: (@MainActor @Sendable (_ isAuthorized: @MainActor () -> Bool) async -> Void)?
    let isTargetActive: (@MainActor @Sendable () -> Bool)?
    let evidence: CopyEvidence
    let requiresEnabledCopyMenu: Bool
    let gateResult: CopyFallbackGateResult?

    init(
        trigger: @escaping PasteboardCopyEngine.CopyTrigger,
        asyncTrigger: (@MainActor @Sendable (_ isAuthorized: @MainActor () -> Bool) async -> Void)? = nil,
        isTargetActive: (@MainActor @Sendable () -> Bool)? = nil,
        evidence: CopyEvidence,
        requiresEnabledCopyMenu: Bool = false,
        gateResult: CopyFallbackGateResult? = nil
    ) {
        self.trigger = trigger
        self.asyncTrigger = asyncTrigger
        self.isTargetActive = isTargetActive
        self.evidence = evidence
        self.requiresEnabledCopyMenu = requiresEnabledCopyMenu
        self.gateResult = gateResult
    }

    @MainActor
    func callAsFunction() {
        trigger()
    }

    @MainActor
    func perform(isAuthorized: @escaping @MainActor () -> Bool = { true }) async {
        if let asyncTrigger {
            await asyncTrigger(isAuthorized)
        } else {
            trigger()
        }
    }
}

package struct SelectionRetrievalCoordinator: Sendable {
    package typealias TargetProvider = @Sendable (ContinuousClock.Instant?, SelectionTrace?) -> AXElementInspector.Target
    package typealias SimpleTargetProvider = @Sendable () -> AXElementInspector.Target
    internal typealias CopyTrigger = PasteboardCopyEngine.CopyTrigger
    internal typealias DetailedCopyCapture = @Sendable (CopyRequest) async -> InternalReadResponse
    internal typealias CopyCapture = @Sendable (CopyRequest) async -> CapturedSelection?
    package typealias MenuPress = @Sendable (AXUIElement?) -> Void
    package typealias ScriptRunner = @Sendable (String) async throws -> String

    private static let axInspectQueue = DispatchQueue(
        label: "com.openselection.ax-inspect",
        qos: .userInitiated,
        attributes: .concurrent
    )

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

    package let configuration: InternalConfiguration
    private let inspect: TargetProvider
    private let copyCapture: DetailedCopyCapture
    private let menuPress: MenuPress
    private let scriptRunner: ScriptRunner
    private let menuProbe: CopyMenuProbe?
    private let frontmostPID: @MainActor @Sendable () -> pid_t?
    private let targetActiveChecker: (@MainActor @Sendable (pid_t) async -> Bool)?
    private let isOverlayPresent: @MainActor @Sendable (CGPoint) -> Bool
    private let mouseLocation: @MainActor @Sendable () -> CGPoint
    private let waitForModifiers: @MainActor @Sendable () async -> Void
    private let postKey: @MainActor @Sendable (CGKeyCode, CGEventFlags) -> Void

    package init(
        configuration: InternalConfiguration = .default,
        inspect: TargetProvider? = nil,
        menuPress: @escaping MenuPress = Self.pressEditCopyMenu,
        scriptRunner: @escaping ScriptRunner = Self.defaultScriptRunner
    ) {
        let depth = configuration.ancestorWalkDepth
        self.configuration = configuration
        self.inspect = inspect ?? { deadline, trace in
            AXElementInspector.inspect(ancestorDepth: depth, deadline: deadline, trace: trace)
        }
        self.copyCapture = { _ in InternalReadResponse(status: .copyBlocked) }
        self.menuPress = menuPress
        self.scriptRunner = scriptRunner
        self.menuProbe = nil
        self.frontmostPID = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        self.targetActiveChecker = nil
        self.isOverlayPresent = {
            CopyTriggerGate.isForeignOverlayPresent(at: $0, intent: .explicitUserCopy)
        }
        self.mouseLocation = { NSEvent.mouseLocation }
        self.waitForModifiers = { await KeyboardEventPoster.waitForConflictingModifiersToRelease() }
        self.postKey = { KeyboardEventPoster.postKey(keyCode: $0, flags: $1) }
    }

    internal init(
        configuration: InternalConfiguration = .default,
        pasteboardCoordinator: PasteboardCoordinator? = nil,
        menuProbe: CopyMenuProbe? = nil,
        inspect: TargetProvider? = nil,
        copyCapture: CopyCapture? = nil,
        detailedCopyCapture: DetailedCopyCapture? = nil,
        menuPress: @escaping MenuPress = Self.pressEditCopyMenu,
        scriptRunner: @escaping ScriptRunner = Self.defaultScriptRunner,
        frontmostPID: @escaping @MainActor @Sendable () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        targetActiveChecker: (@MainActor @Sendable (pid_t) async -> Bool)? = nil,
        isOverlayPresent: (@MainActor @Sendable (CGPoint) -> Bool)? = nil,
        mouseLocation: @escaping @MainActor @Sendable () -> CGPoint = { NSEvent.mouseLocation },
        waitForModifiers: @escaping @MainActor @Sendable () async -> Void = { await KeyboardEventPoster.waitForConflictingModifiersToRelease() },
        postKey: @escaping @MainActor @Sendable (CGKeyCode, CGEventFlags) -> Void = { KeyboardEventPoster.postKey(keyCode: $0, flags: $1) },
        diagnostics: (any DiagnosticSink)? = nil
    ) {
        let depth = configuration.ancestorWalkDepth
        self.configuration = configuration
        self.inspect = inspect ?? { deadline, trace in
            AXElementInspector.inspect(ancestorDepth: depth, deadline: deadline, trace: trace)
        }
        if let detailedCopyCapture {
            self.copyCapture = detailedCopyCapture
        } else if let copyCapture {
            self.copyCapture = { request in
                let result = await copyCapture(request)
                return InternalReadResponse(
                    result: result,
                    status: Task.isCancelled ? .cancelled : (result == nil ? .noSelection : .selection)
                )
            }
        } else {
            let isOverlayClosure = isOverlayPresent ?? {
                CopyTriggerGate.isForeignOverlayPresent(at: $0, intent: .explicitUserCopy, diagnostics: diagnostics)
            }
            let mouseLocationClosure = mouseLocation
            self.copyCapture = { request in
                let coordinator = await MainActor.run { pasteboardCoordinator ?? PasteboardCoordinator() }
                let targetActive: @MainActor @Sendable () -> Bool = request.isTargetActive ?? { true }
                let isAuthorized: @MainActor @Sendable () -> Bool = {
                    !Task.isCancelled && targetActive() && !isOverlayClosure(mouseLocationClosure())
                }
                return await PasteboardCopyEngine(
                    configuration: configuration,
                    coordinator: coordinator,
                    authorizationFailure: {
                        if Task.isCancelled { return .cancelled }
                        if !targetActive() { return .targetChanged }
                        return isOverlayClosure(mouseLocationClosure()) ? .overlayActive : nil
                    },
                    isCopyAuthorized: isAuthorized,
                    diagnostics: diagnostics
                ).captureResponse(asyncTrigger: { await request.perform(isAuthorized: isAuthorized) })
            }
        }
        self.menuPress = menuPress
        self.scriptRunner = scriptRunner
        self.menuProbe = menuProbe
        self.frontmostPID = frontmostPID
        self.targetActiveChecker = targetActiveChecker
        self.isOverlayPresent = isOverlayPresent ?? {
            CopyTriggerGate.isForeignOverlayPresent(at: $0, intent: .explicitUserCopy, diagnostics: diagnostics)
        }
        self.mouseLocation = mouseLocation
        self.waitForModifiers = waitForModifiers
        self.postKey = postKey
    }

    internal init(
        configuration: InternalConfiguration = .default,
        pasteboardCoordinator: PasteboardCoordinator? = nil,
        menuProbe: CopyMenuProbe? = nil,
        inspect: @escaping SimpleTargetProvider,
        copyCapture: CopyCapture? = nil,
        detailedCopyCapture: DetailedCopyCapture? = nil,
        menuPress: @escaping MenuPress = Self.pressEditCopyMenu,
        scriptRunner: @escaping ScriptRunner = Self.defaultScriptRunner,
        frontmostPID: @escaping @MainActor @Sendable () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        targetActiveChecker: (@MainActor @Sendable (pid_t) async -> Bool)? = nil,
        isOverlayPresent: (@MainActor @Sendable (CGPoint) -> Bool)? = nil,
        mouseLocation: @escaping @MainActor @Sendable () -> CGPoint = { NSEvent.mouseLocation },
        waitForModifiers: @escaping @MainActor @Sendable () async -> Void = { await KeyboardEventPoster.waitForConflictingModifiersToRelease() },
        postKey: @escaping @MainActor @Sendable (CGKeyCode, CGEventFlags) -> Void = { KeyboardEventPoster.postKey(keyCode: $0, flags: $1) },
        diagnostics: (any DiagnosticSink)? = nil
    ) {
        self.init(
            configuration: configuration,
            pasteboardCoordinator: pasteboardCoordinator,
            menuProbe: menuProbe,
            inspect: { _, _ in inspect() },
            copyCapture: copyCapture,
            detailedCopyCapture: detailedCopyCapture,
            menuPress: menuPress,
            scriptRunner: scriptRunner,
            frontmostPID: frontmostPID,
            isOverlayPresent: isOverlayPresent,
            mouseLocation: mouseLocation,
            waitForModifiers: waitForModifiers,
            postKey: postKey,
            diagnostics: diagnostics
        )
    }

    package static func defaultScriptRunner(_ script: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var errorInfo: NSDictionary?
                let appleScript = NSAppleScript(source: script)
                let descriptor = appleScript?.executeAndReturnError(&errorInfo)
                if let errorInfo {
                    let message = (errorInfo[NSAppleScript.errorMessage] as? String) ?? "AppleScript error"
                    continuation.resume(throwing: NSError(
                        domain: "OpenSelection.AppleScript",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: message]
                    ))
                } else if let descriptor {
                    continuation.resume(returning: Self.extractString(from: descriptor))
                } else {
                    continuation.resume(returning: "")
                }
            }
        }
    }

    package static func extractString(from descriptor: NSAppleEventDescriptor) -> String {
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

    package static func pressEditCopyMenu(app: AXUIElement?) {
        AXMenuNavigator.press(.copy, in: app)
    }

    // MARK: - Retrieval

    package func retrieveResponse(
        for app: TargetApp = TargetApp(),
        rule: AppRule = .default,
        gate: SelectionGate = .default,
        cursor: SelectionCursor = .unknown,
        options: InternalReadOptions = .default,
        copyFallbackGate: CopyFallbackGate? = nil,
        trace: SelectionTrace? = nil,
        diagnostics: (any DiagnosticSink)? = nil
    ) async -> InternalReadResponse {
        let activeTrace = trace ?? SelectionTrace.create(trigger: options.trigger, sink: diagnostics)
        return await SelectionTrace.$current.withValue(activeTrace) {
            await retrieveTraced(
                for: app,
                rule: rule,
                gate: gate,
                cursor: cursor,
                options: options,
                copyFallbackGate: copyFallbackGate,
                trace: activeTrace
            )
        }
    }

    package func retrieveResponse(
        for app: NSRunningApplication?,
        rule: AppRule = .default,
        gate: SelectionGate = .default,
        cursor: SelectionCursor = .unknown,
        options: InternalReadOptions = .default,
        copyFallbackGate: CopyFallbackGate? = nil,
        trace: SelectionTrace? = nil,
        diagnostics: (any DiagnosticSink)? = nil
    ) async -> InternalReadResponse {
        await retrieveResponse(
            for: TargetApp(app),
            rule: rule,
            gate: gate,
            cursor: cursor,
            options: options,
            copyFallbackGate: copyFallbackGate,
            trace: trace,
            diagnostics: diagnostics
        )
    }

    private func retrieveTraced(
        for app: TargetApp,
        rule: AppRule,
        gate: SelectionGate,
        cursor: SelectionCursor,
        options: InternalReadOptions,
        copyFallbackGate: CopyFallbackGate?,
        trace activeTrace: SelectionTrace
    ) async -> InternalReadResponse {
        let bundleToken: FieldValue = app.bundleID.map(FieldValue.privateToken) ?? .sentinel(.unknown)
        func finish(
            _ result: CapturedSelection? = nil,
            _ editable: Bool = false,
            _ status: InternalReadStatus
        ) -> InternalReadResponse {
            activeTrace.recordReadStatus(status)
            let configuredStage = Self.primaryStage(for: rule, bundleIdentifier: app.bundleID)
            let winningStage = result?.strategy.cascadeStage
            activeTrace.complete(
                status: status,
                configured: configuredStage,
                winner: winningStage,
                bundleID: app.bundleID
            )
            return InternalReadResponse(
                result: result,
                isEditable: editable,
                status: status,
                traceID: activeTrace.id.rawValue
            )
        }

        if Task.isCancelled { return finish(nil, false, .cancelled) }
        if rule.isDisabled { return finish(nil, false, .policyBlocked) }

        activeTrace.log(.debug, .cascade, "retrieval started", fields: [
            "bundleID": bundleToken,
            "cursor": .cursor(cursor.fieldValue)
        ])

        let target = await inspectWithWatchdog(trace: activeTrace)
        guard let target else {
            activeTrace.log(.debug, .ax, "ax inspect returned no target", fields: [
                "bundleID": bundleToken
            ])
            return finish(nil, false, Task.isCancelled ? .cancelled : activeTrace.readStatus)
        }

        let isEditable = Self.isEditableContext(target)

        if let requestedPID = app.pid, requestedPID > 0, let focusedApp = target.focusedApp {
            var inspectedPID: pid_t = 0
            let requested = FocusedAppIdentity.Descriptor(pid: requestedPID)
                ?? FocusedAppIdentity.Descriptor(
                    processIdentifier: requestedPID,
                    bundleIdentifier: app.bundleID
                )
            let focusedPID: pid_t? = AXUIElementGetPid(focusedApp, &inspectedPID) == .success
                ? inspectedPID
                : nil
            let focused = focusedPID.flatMap { FocusedAppIdentity.Descriptor(pid: $0) }
            if !FocusedAppIdentity.accepts(
                requested: requested,
                focusedPID: focusedPID,
                focused: focused
            ) {
                activeTrace.log(.warning, .ax, "focused app changed", fields: [
                    "requestedPID": .int(Int64(requestedPID)),
                    "focusedPID": focusedPID.map { .int(Int64($0)) } ?? .sentinel(.unavailable),
                    "focusedBundle": focused?.bundleIdentifier.map(FieldValue.privateToken) ?? .sentinel(.unknown)
                ])
                return finish(nil, false, .targetChanged)
            }
            if let focusedPID {
                if focusedPID != requestedPID, let focused {
                    activeTrace.log(.debug, .ax, "focused app accepted", fields: [
                        "requestedPID": .int(Int64(requestedPID)),
                        "focusedPID": .int(Int64(focusedPID)),
                        "focusedBundle": focused.bundleIdentifier.map(FieldValue.privateToken) ?? .sentinel(.unknown)
                    ])
                }
            } else {
                activeTrace.log(.debug, .ax, "focused app accepted", fields: [
                    "requestedPID": .int(Int64(requestedPID)),
                    "focusedPID": .sentinel(.unavailable),
                    "focusedBundle": .sentinel(.unknown)
                ])
            }
        }

        var targetPID: pid_t = app.pid ?? 0
        if targetPID == 0, let axApp = target.focusedApp {
            var pid: pid_t = 0
            if AXUIElementGetPid(axApp, &pid) == .success {
                targetPID = pid
            }
        }
        if targetPID == 0 {
            targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        }

        var isRosetta = false
        if targetPID > 0, let running = NSRunningApplication(processIdentifier: targetPID) {
            #if arch(arm64)
            if running.executableArchitecture == NSBundleExecutableArchitectureX86_64 {
                isRosetta = true
            }
            #endif
        }

        let targetRecord = SelectionTrace.TargetRecord(
            pid: targetPID,
            bundleID: app.bundleID ?? NSRunningApplication(processIdentifier: targetPID)?.bundleIdentifier,
            isRosettaTranslated: isRosetta,
            cursor: cursor,
            windowBounds: target.bounds
        )
        activeTrace.recordTarget(targetRecord)

        let isWeb = target.webArea != nil || target.role == "AXWebArea" || target.containedInRoles.contains("AXWebArea")
        if let role = target.role, gate.skipRoles.contains(role) {
            if !(isWeb && role == "AXButton") {
                activeTrace.log(.debug, .gate, "role is gated", fields: [
                    "bundleID": bundleToken,
                    "role": .privateToken(role)
                ])
                return finish(nil, isEditable, .copyBlocked)
            }
        }

        if cursor != .unknown, !gate.allowedCursors.contains(cursor) {
            activeTrace.log(.debug, .gate, "cursor not allowed", fields: [
                "bundleID": bundleToken,
                "cursor": .cursor(cursor.fieldValue)
            ])
            return finish(nil, isEditable, .copyBlocked)
        }

        if options.isSelectAll, Self.isRowSelectionContext(target) {
            activeTrace.log(.debug, .gate, "select-all on row-selection element skipped")
            return finish(nil, isEditable, .copyBlocked)
        }

        if let stage = Self.primaryStage(for: rule, bundleIdentifier: app.bundleID) {
            activeTrace.log(.debug, .cascade, "gate passed", fields: [
                "bundleID": bundleToken,
                "strategy": .stage(stage)
            ])
        }

        let isExplicitPull = options.trigger == .explicit
        let readResult = Self.nonBlank(await read(
            for: app,
            target: target,
            rule: rule,
            cursor: cursor,
            allowCopyFallback: options.allowCopyFallback,
            requireCopyEvidence: options.requireCopyEvidence,
            isExplicitPull: isExplicitPull,
            copyFallbackGate: copyFallbackGate,
            trace: activeTrace
        ))

        if Task.isCancelled { return finish(nil, isEditable, .cancelled) }
        if activeTrace.readStatus == .targetChanged { return finish(nil, isEditable, .targetChanged) }
        return finish(readResult, isEditable, readResult == nil ? activeTrace.readStatus : .selection)
    }

    // MARK: - Internal Cascade & Execution

    private func read(
        for app: TargetApp,
        target: AXElementInspector.Target,
        rule: AppRule,
        cursor: SelectionCursor,
        allowCopyFallback: Bool = true,
        requireCopyEvidence: Bool = true,
        isExplicitPull: Bool = false,
        copyFallbackGate: CopyFallbackGate? = nil,
        trace: SelectionTrace
    ) async -> CapturedSelection? {
        let bundleToken: FieldValue = app.bundleID.map(FieldValue.privateToken) ?? .sentinel(.unknown)
        var strategies = strategyCascade(
            for: rule,
            target: target,
            bundleIdentifier: app.bundleID,
            preferMenuCopy: isExplicitPull
        )
        if !allowCopyFallback {
            let hadCopyStrategy = strategies.contains(.keyboardCopy) || strategies.contains(.menuCopy)
            if hadCopyStrategy {
                trace.recordReadStatus(.copyBlocked)
            }
            let nonCopy = strategies.filter { $0 != .keyboardCopy && $0 != .menuCopy }
            if nonCopy.isEmpty {
                // Copy fallback is unavailable, not non-destructive AX reading.
                if rule.capture.allowed.contains(.accessibility) || hadCopyStrategy {
                    strategies = [.axTextControl, .axWebArea]
                    trace.log(.debug, .gate, "copy fallback disabled, trying ax only", fields: [
                        "bundleID": bundleToken,
                        "reason": .staticToken("allowCopyFallbackFalse")
                    ])
                } else {
                    strategies = []
                }
            } else {
                if hadCopyStrategy {
                    trace.log(.debug, .gate, "copy fallback disallowed", fields: [
                        "bundleID": bundleToken,
                        "reason": .staticToken("allowCopyFallbackFalse")
                    ])
                }
                strategies = nonCopy
            }
        }

        var ranAXAndFoundEmpty = false
        var evaluatedCopyGate: CopyFallbackGateResult?

        var index = 0
        while index < strategies.count {
            defer { index += 1 }
            let strategy = strategies[index]
            guard !Task.isCancelled else { trace.recordReadStatus(.cancelled); return nil }
            let attemptStart = UInt32(min(UInt64(UInt32.max), trace.elapsedMicros))
            if index > 0 {
                let previous = strategies[index - 1]
                var fields: [String: FieldValue] = ["bundleID": bundleToken]
                if let from = previous.cascadeStage { fields["fromStrategy"] = .stage(from) }
                if let to = strategy.cascadeStage { fields["toStrategy"] = .stage(to) }
                trace.log(.debug, .cascade, "strategy fallback", fields: fields)
            }

            var evidence: CopyEvidence? = nil
            if strategy == .keyboardCopy || strategy == .menuCopy {
                if let copyFallbackGate {
                    let gateResult: CopyFallbackGateResult
                    if let cachedGate = evaluatedCopyGate {
                        gateResult = cachedGate
                    } else {
                        gateResult = await copyFallbackGate()
                        evaluatedCopyGate = gateResult
                    }
                    if let blockStatus = gateResult.blockStatus {
                        if trace.readStatus == .noSelection || trace.readStatus == .copyBlocked {
                            trace.recordReadStatus(blockStatus)
                        }
                        let fields: [String: FieldValue] = [
                            "bundleID": bundleToken,
                            "blockStatus": .staticToken(SelectionTrace.statusToken(blockStatus))
                        ]
                        if !strategies.contains(where: { $0 == .axTextControl || $0 == .axWebArea }) {
                            strategies.append(contentsOf: [.axTextControl, .axWebArea])
                            trace.log(.debug, .gate, "copy fallback blocked, trying ax only", fields: fields)
                        } else {
                            trace.log(.debug, .gate, "copy fallback blocked", fields: fields)
                        }
                        continue
                    }
                }
                if requireCopyEvidence {
                    if let initial = Self.copyEvidence(
                        strategy,
                        target: target,
                        cursor: cursor,
                        bundleID: app.bundleID,
                        isFallbackFromAX: index > 0,
                        trigger: trace.trigger
                    ) {
                        let ev = await settledCopyEvidence(
                            initial,
                            strategy: strategy,
                            cursor: cursor,
                            bundleID: app.bundleID,
                            isFallbackFromAX: index > 0,
                            trace: trace
                        )
                        evidence = ev
                        var fields: [String: FieldValue] = [
                            "bundleID": bundleToken,
                            "evidence": .evidence(ev.kind)
                        ]
                        if let stage = strategy.cascadeStage { fields["strategy"] = .stage(stage) }
                        trace.log(.debug, .gate, "copy strategy permitted", fields: fields)
                    } else {
                        if !ranAXAndFoundEmpty {
                            trace.recordReadStatus(.copyEvidenceMissing)
                        }
                        var fields: [String: FieldValue] = [
                            "bundleID": bundleToken,
                            "cursor": .cursor(cursor.fieldValue),
                            "role": target.role.map(FieldValue.privateToken) ?? .sentinel(.none),
                            "ancestorRoles": .privateToken(target.containedInRoles.sorted().joined(separator: ","))
                        ]
                        if let stage = strategy.cascadeStage { fields["strategy"] = .stage(stage) }
                        trace.log(.debug, .gate, "copy strategy skipped, no evidence", fields: fields)
                        let duration = UInt32(min(UInt64(UInt32.max), trace.elapsedMicros - UInt64(attemptStart)))
                        trace.recordAttempt(SelectionTrace.AttemptRecord(
                            strategy: strategy,
                            outcome: .skipped(.noTextEvidence),
                            startOffsetMicros: attemptStart,
                            durationMicros: duration
                        ))
                        continue
                    }
                } else {
                    evidence = CopyEvidence(.waivedAXBlindSurface, .strong)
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
                isExplicitPull: isExplicitPull,
                gateResult: evaluatedCopyGate,
                trace: trace
            )
            if trace.readStatus == .targetChanged || trace.readStatus == .cancelled {
                return nil
            }
            if let result = Self.nonBlank(rawResult) {
                let duration = UInt32(min(UInt64(UInt32.max), trace.elapsedMicros - UInt64(attemptStart)))
                trace.recordAttempt(SelectionTrace.AttemptRecord(
                    strategy: strategy,
                    outcome: .succeeded,
                    startOffsetMicros: attemptStart,
                    durationMicros: duration
                ))
                var fields: [String: FieldValue] = ["bundleID": bundleToken]
                if let stage = strategy.cascadeStage { fields["strategy"] = .stage(stage) }
                if index > 0 {
                    trace.log(.debug, .cascade, "fallback strategy succeeded", fields: fields)
                } else {
                    trace.log(.debug, .cascade, "primary strategy succeeded", fields: fields)
                }
                return result
            } else {
                if (strategy == .axTextControl || strategy == .axWebArea), case .empty = outcome {
                    ranAXAndFoundEmpty = true
                }
                switch outcome {
                case .timedOut: trace.recordReadStatus(.timedOut)
                case .cancelled: trace.recordReadStatus(.cancelled)
                case .failed: trace.recordReadStatus(.failed)
                default: break
                }
                let duration = UInt32(min(UInt64(UInt32.max), trace.elapsedMicros - UInt64(attemptStart)))
                trace.recordAttempt(SelectionTrace.AttemptRecord(
                    strategy: strategy,
                    outcome: outcome,
                    startOffsetMicros: attemptStart,
                    durationMicros: duration
                ))
            }
        }
        trace.log(.debug, .cascade, "all strategies exhausted", fields: ["bundleID": bundleToken])
        return nil
    }

    private static func primaryStage(for rule: AppRule, bundleIdentifier: String?) -> CascadeStage? {
        if let bundleIdentifier, AppCatalog.isMicrosoftOffice(bundleIdentifier), rule.capture.allowed.contains(.script) {
            return .officeScript
        }
        if rule.capture.preferCopy {
            if rule.capture.allowed.contains(.keyboardCopy) { return .keyboardCopy }
            if rule.capture.allowed.contains(.menuCopy) { return .menuCopy }
        }
        if rule.capture.allowed.contains(.accessibility) { return .axText }
        if rule.capture.allowed.contains(.keyboardCopy) { return .keyboardCopy }
        if rule.capture.allowed.contains(.menuCopy) { return .menuCopy }
        if rule.capture.allowed.contains(.script) { return .officeScript }
        return nil
    }

    internal func strategyCascade(
        for rule: AppRule,
        target: AXElementInspector.Target,
        bundleIdentifier: String?,
        preferMenuCopy: Bool = false
    ) -> [InternalStrategy] {
        let allowed = rule.capture.allowed
        let isWeb = target.webArea != nil || target.role == "AXWebArea" || target.containedInRoles.contains("AXWebArea")

        if let bundleIdentifier, AppCatalog.isMicrosoftOffice(bundleIdentifier), allowed.contains(.script) {
            return [.officeScript]
        }

        var result: [InternalStrategy] = []

        if rule.capture.preferCopy {
            if allowed.contains(.menuCopy) && !allowed.contains(.keyboardCopy) {
                return [.menuCopy]
            }
            if preferMenuCopy && allowed.contains(.menuCopy) && allowed.contains(.keyboardCopy) {
                result.append(.menuCopy)
                result.append(.keyboardCopy)
            } else if allowed.contains(.keyboardCopy) {
                result.append(.keyboardCopy)
            } else if allowed.contains(.menuCopy) {
                result.append(.menuCopy)
            }
            if allowed.contains(.accessibility) {
                result.append(isWeb ? .axWebArea : .axTextControl)
            }
            return result
        }

        if allowed.contains(.accessibility) {
            result.append(isWeb ? .axWebArea : .axTextControl)
        }

        if allowed.contains(.keyboardCopy) {
            if let bundleIdentifier, AppCatalog.isStrictlyNative(bundleIdentifier),
               bundleIdentifier != "com.apple.Preview",
               bundleIdentifier != "com.apple.mail",
               !isWeb {
                // Strictly native apps (TextEdit, Finder, etc.) rely solely on AX.
                return result
            }
            if preferMenuCopy && allowed.contains(.menuCopy) {
                result.append(.menuCopy)
            }
            result.append(.keyboardCopy)
        } else if allowed.contains(.menuCopy) {
            result.append(.menuCopy)
        }

        return result
    }

    internal static func canAvoidWebAreaSettle(
        _ target: AXElementInspector.Target,
        cursor: SelectionCursor,
        trigger: TriggerSource?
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
        _ strategy: InternalStrategy,
        app: TargetApp,
        target: AXElementInspector.Target,
        evidence: CopyEvidence? = nil,
        requiresEnabledCopyMenu: Bool,
        settleWebArea: Bool = true,
        isExplicitPull: Bool = false,
        gateResult: CopyFallbackGateResult? = nil,
        trace: SelectionTrace? = nil
    ) async -> (result: CapturedSelection?, outcome: SelectionTrace.AttemptOutcome) {
        if let stage = strategy.cascadeStage {
            trace?.beginStage(stage)
        }
        defer {
            if let stage = strategy.cascadeStage {
                trace?.endStage(stage)
            }
        }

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
            let asyncTrigger: (@MainActor @Sendable (_ isAuthorized: @MainActor () -> Bool) async -> Void)?
            let isTargetActive: (@MainActor @Sendable () -> Bool)?
            switch strategy {
            case .menuCopy:
                let press = menuPress
                let timeout = configuration.axReadTimeout
                let maxConcurrent = configuration.axMaxConcurrentInspects
                trigger = {
                    Task.detached {
                        await SelectionTrace.$current.withValue(trace) {
                            await Self.pressCopyMenuWithWatchdog(
                                app: target.focusedApp,
                                press: press,
                                timeout: timeout,
                                maxConcurrent: maxConcurrent,
                                trace: trace
                            )
                        }
                    }
                }
                asyncTrigger = nil
                isTargetActive = nil
            case .keyboardCopy:
                let copyKey = configuration.copyVirtualKey
                let postKey = self.postKey
                trigger = { postKey(copyKey, .maskCommand) }
                if isExplicitPull {
                    let waitForModifiers = self.waitForModifiers
                    let frontmostPID = self.frontmostPID
                    let activeChecker = self.targetActiveChecker
                    let isOverlayPresent = self.isOverlayPresent
                    let mouseLocation = self.mouseLocation
                    let initialFrontmost = await MainActor.run { frontmostPID() }
                    let targetPID = app.pid
                    let isNonActivatingTarget: Bool = {
                        guard let targetPID, targetPID > 0, targetPID != initialFrontmost else { return false }
                        if activeChecker != nil { return true }
                        return NSRunningApplication(processIdentifier: targetPID)?.activationPolicy != .regular
                    }()
                    let targetCheck: @MainActor @Sendable () -> Bool = {
                        if let frontmost = frontmostPID() {
                            if let pid = targetPID, pid > 0 {
                                if frontmost == pid { return true }
                                if isNonActivatingTarget, let initialFrontmost {
                                    return frontmost == initialFrontmost
                                }
                                return false
                            } else if let initialFrontmost {
                                return frontmost == initialFrontmost
                            }
                            return true
                        }
                        return targetPID == nil && initialFrontmost == nil
                    }
                    isTargetActive = targetCheck
                    asyncTrigger = { @MainActor isEngineAuthorized in
                        await waitForModifiers()
                        guard !Task.isCancelled, isEngineAuthorized(), targetCheck() else { return }
                        if isNonActivatingTarget, let pid = targetPID, pid > 0, frontmostPID() != pid {
                            let stillFocused: Bool
                            if let activeChecker {
                                stillFocused = await activeChecker(pid)
                            } else if let runningApp = NSRunningApplication(processIdentifier: pid) {
                                stillFocused = await FocusedAppIdentity.isTargetActive(runningApp)
                            } else {
                                stillFocused = false
                            }
                            guard stillFocused, !Task.isCancelled, isEngineAuthorized(), targetCheck() else { return }
                        }
                        guard !isOverlayPresent(mouseLocation()) else { return }
                        postKey(copyKey, .maskCommand)
                    }
                } else {
                    asyncTrigger = nil
                    isTargetActive = nil
                }
            default:
                return (nil, .empty(.noSelection))
            }
            let request = CopyRequest(
                trigger: trigger,
                asyncTrigger: asyncTrigger,
                isTargetActive: isTargetActive,
                evidence: evidence ?? CopyEvidence(.unspecified, .weak),
                requiresEnabledCopyMenu: requiresEnabledCopyMenu,
                gateResult: gateResult
            )
            let response = await copyCapture(request)
            guard let captured = response.result else {
                trace?.recordReadStatus(response.status)
                switch response.status {
                case .cancelled: return (nil, .cancelled)
                case .timedOut: return (nil, .timedOut)
                case .targetChanged: return (nil, .skipped(.blockedByPolicy))
                case .overlayActive: return (nil, .skipped(.foreignOverlayPresent))
                case .pasteboardDenied, .slowPasteboard, .copyBlocked: return (nil, .skipped(.blockedByPolicy))
                default: return (nil, .empty(.noSelection))
                }
            }
            let res = CapturedSelection(
                text: captured.text,
                bounds: target.bounds,
                html: captured.html,
                rtfData: captured.rtfData,
                flavors: captured.flavors,
                strategy: strategy,
                isEditable: false
            )
            return (res, .succeeded)
        }
    }

    // MARK: - Office Scripts

    static func officeScript(for bundleIdentifier: String) -> String? {
        switch bundleIdentifier {
        case "com.microsoft.Word":
            return "tell application id \"com.microsoft.Word\" to if (count of documents) > 0 then return content of text object of selection"
        case "com.microsoft.Excel":
            return "tell application id \"com.microsoft.Excel\" to if (count of workbooks) > 0 then return string value of selection"
        case "com.microsoft.Powerpoint":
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
        for app: TargetApp,
        target: AXElementInspector.Target,
        trace: SelectionTrace? = nil
    ) async -> (result: CapturedSelection?, outcome: SelectionTrace.AttemptOutcome) {
        guard let bundleID = app.bundleID else { return (nil, .empty(.noSelection)) }
        guard let script = Self.officeScript(for: bundleID) else {
            trace?.log(.warning, .cascade, "office script template missing", fields: ["bundleID": .privateToken(bundleID)])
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
            return (CapturedSelection(
                text: trimmed,
                bounds: target.bounds,
                strategy: .officeScript,
                isEditable: true
            ), .succeeded)
        } catch is CancellationError {
            trace?.log(.warning, .cascade, "office script timed out", fields: [
                "bundleID": .privateToken(bundleID),
                "timeoutMicros": .micros(UInt32(configuration.officeScriptTimeout * 1_000_000))
            ])
            return (nil, .timedOut)
        } catch {
            trace?.log(.warning, .cascade, "office script failed", fields: ["bundleID": .privateToken(bundleID)])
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
        let deadline = AXDeadlineRunner.deadline(after: timeoutSeconds)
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
                let target = inspect(deadline, trace)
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
        maxConcurrent: Int,
        trace: SelectionTrace?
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
                    trace?.log(.warning, .ax, "menu press deadline exceeded", fields: [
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

    static func isEditableContext(_ target: AXElementInspector.Target) -> Bool {
        let editableRoles: Set<String> = [
            "AXTextField",
            "AXTextArea",
            "AXComboBox",
            "AXSearchField"
        ]
        if target.isValueSettable == true || target.isSelectedTextSettable == true {
            return true
        }
        guard let role = target.role, editableRoles.contains(role) else { return false }
        if target.isValueSettable == false && target.isSelectedTextSettable == false {
            return false
        }
        return true
    }

    static let textEvidenceRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXSearchField",
        "AXComboBox"
    ]

    static func rangeLength(of target: AXElementInspector.Target) -> Int? {
        guard let range = target.selectedTextRange, CFGetTypeID(range) == AXValueGetTypeID() else { return nil }
        var cfRange = CFRange()
        if AXValueGetValue(range as! AXValue, .cfRange, &cfRange) {
            return cfRange.length
        }
        return nil
    }

    static func copyEvidence(
        _ strategy: InternalStrategy,
        target: AXElementInspector.Target,
        cursor: SelectionCursor,
        bundleID: String? = nil,
        isFallbackFromAX: Bool = false,
        trigger: TriggerSource? = nil
    ) -> CopyEvidence? {
        guard strategy == .keyboardCopy || strategy == .menuCopy else { return nil }

        if TextSanitizer.isSubstantial(target.selectedText) { return .init(.axSelectedText, .strong) }
        if TextSanitizer.isSubstantial(target.selectedMarkerText) { return .init(.axMarkerText, .strong) }

        let rangeLength = Self.rangeLength(of: target)
        if let len = rangeLength, len > 0 { return .init(.axSelectedTextRange, .strong) }

        let isStaticTextListGesture = target.role == "AXStaticText"
            && target.containedInRoles.contains("AXList")
            && target.containedInRoles.isDisjoint(with: nonTextSelectionRoles.subtracting(["AXList"]))
            && cursor == .beam
            && trigger.map { selectionGestureTriggers.contains($0) } == true
        let isHostingViewListGesture = target.role == "AXGroup"
            && target.subRole == "AXHostingView"
            && target.containedInRoles.isDisjoint(with: ["AXImage", "AXCollection", "AXGrid"])
            && trigger.map { selectionGestureTriggers.contains($0) } == true
        let isWebImageTextGesture = target.role == "AXImage"
            && target.containedInRoles.contains("AXWebArea")
            && cursor == .beam
            && trigger.map { selectionGestureTriggers.contains($0) } == true
            && bundleID.map { AppCatalog.isBrowser(bundleID: $0) } == true
        if Self.isNonTextSelectionContext(target),
           !isStaticTextListGesture, !isHostingViewListGesture, !isWebImageTextGesture { return nil }

        let isTextControl = target.role.map { textEvidenceRoles.contains($0) } == true
            || !target.containedInRoles.isDisjoint(with: textEvidenceRoles)

        if cursor == .beam {
            return .init(isTextControl ? .beamCursorTextControl : .beamCursor, .weak)
        }
        if isTextControl { return .init(.axTextControl, .weak) }

        let exposesWebContent = target.webArea != nil || target.role == "AXWebArea"
            || target.containedInRoles.contains("AXWebArea")

        if let bundleID, AppCatalog.isBrowser(bundleID: bundleID) {
            let isWebKitBrowser = AppCatalog.isWebKitBrowser(bundleID)
            if !(isWebKitBrowser && exposesWebContent) {
                if isFallbackFromAX { return .init(.axEmptyBrowserFallback, .weak) }
                if cursor == .unknown { return .init(.browserCursorUnknown, .weak) }
                if cursor == .pointingHand { return .init(.browserCursorPointingHand, .weak) }
            }
        }
        if let trigger, selectionGestureTriggers.contains(trigger), !exposesWebContent {
            switch trigger {
            case .dragEnd: return .init(.selectionGestureDragEnd, .weak)
            case .doubleClick: return .init(.selectionGestureDoubleClick, .weak)
            case .mouseUp: return .init(.selectionGestureMouseUp, .weak)
            default: break
            }
        }
        return nil
    }

    static let selectionGestureTriggers: [TriggerSource] = [.dragEnd, .doubleClick, .mouseUp]

    private func settledCopyEvidence(
        _ evidence: CopyEvidence,
        strategy: InternalStrategy,
        cursor: SelectionCursor,
        bundleID: String?,
        isFallbackFromAX: Bool,
        trace: SelectionTrace
    ) async -> CopyEvidence {
        guard evidence.strength == .weak,
              evidence.kind == .axTextControl || evidence.kind == .beamCursorTextControl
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
            trace.log(.debug, .gate, "copy evidence settled", fields: [
                "from": .evidence(evidence.kind),
                "to": .evidence(candidate.kind)
            ])
            return candidate
        }
        return evidence
    }

    private static func nonBlank(_ result: CapturedSelection?) -> CapturedSelection? {
        guard let result else { return nil }
        guard TextSanitizer.isSubstantial(result.text) else { return nil }
        return result
    }

    private static let rowSelectionRoles: Set<String> = [
        "AXTable", "AXOutline", "AXBrowser", "AXList", "AXRow", "AXCell", "AXColumn", "AXGrid", "AXCollection"
    ]

    private static let nonTextSelectionRoles: Set<String> = rowSelectionRoles.union(["AXImage"])

    private static func isNonTextSelectionContext(_ target: AXElementInspector.Target) -> Bool {
        if target.role == "AXImage" || target.role == "AXCollection" { return true }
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
