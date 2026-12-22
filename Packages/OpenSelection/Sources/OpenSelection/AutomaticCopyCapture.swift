// AutomaticCopyCapture.swift
// OpenSelection
//
// Per-PID Edit -> Copy menu state probe and automatic copy-fallback gatekeeper.
internal import AppKit
internal import ApplicationServices
internal import os

internal enum CopyMenuState: Sendable, Equatable {
    case enabled, disabled
    case unknown(Reason)
    enum Reason: String, Sendable { case timeout, noMenuBar, noCopyItem, unreadable }

    var fieldValue: MenuStateField {
        switch self {
        case .enabled: .enabled
        case .disabled: .disabled
        case .unknown(.timeout): .unknownTimeout
        case .unknown(.noMenuBar): .unknownNoMenuBar
        case .unknown(.noCopyItem): .unknownNoCopyItem
        case .unknown(.unreadable): .unknownUnreadable
        }
    }
}

private struct AXBox: @unchecked Sendable { let element: AXUIElement }

@MainActor
internal final class CopyMenuProbe {
    private var cached: [pid_t: AXBox] = [:]
    private var inFlight: [pid_t: Task<CopyMenuState, Never>] = [:]
    private let queue = DispatchQueue(
        label: "com.openselection.copy-menu-probe",
        qos: .userInitiated,
        attributes: .concurrent
    )
    nonisolated(unsafe) private var terminationObserver: (any NSObjectProtocol)?

    private let readEnabled: @Sendable (AXUIElement, TimeInterval) -> EnabledRead
    private let discover: @Sendable (pid_t, TimeInterval, ContinuousClock.Instant) -> MenuProbeOutcome

    init(
        maxConcurrent: Int = 4,
        readEnabled: @escaping @Sendable (AXUIElement, TimeInterval) -> EnabledRead = {
            AXMenuNavigator.readEnabled(of: $0, timeout: $1)
        },
        discover: @escaping @Sendable (pid_t, TimeInterval, ContinuousClock.Instant) -> MenuProbeOutcome = {
            AXMenuNavigator.probeMenuItem(
                .copy,
                in: AXUIElementCreateApplication($0),
                matchingShortcutOnly: true,
                timeout: $1,
                deadline: $2
            )
        }
    ) {
        self.maxConcurrent = maxConcurrent
        self.readEnabled = readEnabled
        self.discover = discover
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            MainActor.assumeIsolated {
                if let pid {
                    self?.forget(pid)
                }
            }
        }
    }

    deinit {
        if let observer = terminationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    func forget(_ pid: pid_t) { cached[pid] = nil }

    func settledState(for pid: pid_t, timeout: TimeInterval, settle: TimeInterval = 0.25) async -> CopyMenuState {
        let end = AXDeadlineRunner.deadline(after: settle)
        var s = await state(for: pid, timeout: timeout)
        while s == .disabled, ContinuousClock.now < end, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 40_000_000)
            s = await state(for: pid, timeout: timeout)
        }
        return s
    }

    func state(for pid: pid_t, timeout: TimeInterval) async -> CopyMenuState {
        if let running = inFlight[pid] { return await running.value }
        let task = Task { [self] in
            defer { inFlight[pid] = nil }
            return await resolve(pid, timeout)
        }
        inFlight[pid] = task
        return await task.value
    }

    private func resolve(_ pid: pid_t, _ timeout: TimeInterval) async -> CopyMenuState {
        if let box = cached[pid] {
            let readEnabled = self.readEnabled
            let read = await run(hardLimit: timeout * 2, fallback: EnabledRead.failed) {
                readEnabled(box.element, timeout)
            }
            switch read {
            case .value(true): return .enabled
            case .value(false):
                cached[pid] = nil
            case .failed: return .unknown(.timeout)
            case .invalidElement: cached[pid] = nil
            }
        }
        let budget = timeout
        let deadline = AXDeadlineRunner.deadline(after: budget)
        let discover = self.discover
        let outcome = await run(hardLimit: budget + 0.05, fallback: MenuProbeOutcome.timedOut) {
            discover(pid, timeout, deadline)
        }
        switch outcome {
        case .found(let el, let enabled):
            cached[pid] = AXBox(element: el)
            switch enabled {
            case true?: return .enabled
            case false?: return .disabled
            case nil: return .unknown(.unreadable)
            }
        case .notFound: return .unknown(.noCopyItem)
        case .noMenuBar: return .unknown(.noMenuBar)
        case .timedOut: return .unknown(.timeout)
        }
    }

    private actor ConcurrencyGate {
        private var inFlight = 0
        func tryAcquire(limit: Int) -> Bool {
            guard inFlight < limit else { return false }
            inFlight += 1
            return true
        }
        func release() { inFlight -= 1 }
    }
    private let gate = ConcurrencyGate()
    var maxConcurrent: Int

    func run<T: Sendable>(
        hardLimit: TimeInterval,
        fallback: T,
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        guard await gate.tryAcquire(limit: maxConcurrent) else {
            return fallback
        }
        return await withCheckedContinuation { c in
            let resume = OnceResume<T>()
            let watchdog = TaskBox()
            watchdog.set(Task {
                try? await Task.sleep(nanoseconds: UInt64(hardLimit * 1_000_000_000))
                resume.resume(c, with: fallback)
            })
            queue.async {
                let result = work()
                Task {
                    await self.gate.release()
                    if resume.resume(c, with: result) { watchdog.cancel() }
                }
            }
        }
    }
}

@MainActor
internal enum AutomaticCopyCapture {
    static func capture(
        configuration: InternalConfiguration = .default,
        coordinator: PasteboardCoordinator = PasteboardCoordinator(),
        menuProbe: CopyMenuProbe = CopyMenuProbe(),
        request: CopyRequest,
        diagnostics: (any DiagnosticSink)? = nil
    ) async -> CapturedSelection? {
        await captureResponse(
            configuration: configuration,
            coordinator: coordinator,
            menuProbe: menuProbe,
            request: request,
            diagnostics: diagnostics
        ).result
    }

    static func captureResponse(
        configuration: InternalConfiguration = .default,
        coordinator: PasteboardCoordinator = PasteboardCoordinator(),
        menuProbe: CopyMenuProbe = CopyMenuProbe(),
        request: CopyRequest,
        diagnostics: (any DiagnosticSink)? = nil
    ) async -> InternalReadResponse {
        await captureResponse(
            configuration: configuration,
            coordinator: coordinator,
            request: request,
            pasteboard: configuration.pasteboard,
            frontmostPID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            menuState: { await menuProbe.settledState(for: $0, timeout: min(0.15, configuration.axReadTimeout)) },
            overlayPresent: { CopyTriggerGate.isForeignOverlayPresent(at: NSEvent.mouseLocation, diagnostics: diagnostics) },
            diagnostics: diagnostics
        )
    }

    static func capture(
        configuration: InternalConfiguration = .default,
        coordinator: PasteboardCoordinator = PasteboardCoordinator(),
        request: CopyRequest,
        pasteboard: NSPasteboard,
        frontmostPID: @escaping @MainActor () -> pid_t?,
        menuState: @MainActor (pid_t) async -> CopyMenuState,
        overlayPresent: @escaping @MainActor () -> Bool,
        diagnostics: (any DiagnosticSink)? = nil
    ) async -> CapturedSelection? {
        await captureResponse(
            configuration: configuration,
            coordinator: coordinator,
            request: request,
            pasteboard: pasteboard,
            frontmostPID: frontmostPID,
            menuState: menuState,
            overlayPresent: overlayPresent,
            diagnostics: diagnostics
        ).result
    }

    static func captureResponse(
        configuration: InternalConfiguration = .default,
        coordinator: PasteboardCoordinator = PasteboardCoordinator(),
        request: CopyRequest,
        pasteboard: NSPasteboard,
        frontmostPID: @escaping @MainActor () -> pid_t?,
        menuState: @MainActor (pid_t) async -> CopyMenuState,
        overlayPresent: @escaping @MainActor () -> Bool,
        targetStillActive: (@MainActor () async -> Bool)? = nil,
        safetyDecision: PasteboardCopySafety.CaptureDecision? = nil,
        safetyDecisionProvider: (@MainActor () -> PasteboardCopySafety.CaptureDecision)? = nil,
        diagnostics: (any DiagnosticSink)? = nil
    ) async -> InternalReadResponse {
        if Task.isCancelled { return InternalReadResponse(status: .cancelled) }
        guard let pid = frontmostPID() else { return InternalReadResponse(status: .targetChanged) }

        if request.evidence.strength == .weak {
            let phaseStart = SelectionTrace.current?.elapsedMicros ?? 0
            let state = await menuState(pid)
            if let trace = SelectionTrace.current { trace.addMetric("copyMenuMicros", trace.elapsedMicros - phaseStart) }
            SelectionTrace.emit(
                to: diagnostics,
                .debug,
                .pasteboard,
                "automatic copy evaluating menu",
                fields: [
                    "pid": .int(Int64(pid)),
                    "menuState": .menuState(state.fieldValue),
                    "evidence": .evidence(request.evidence.kind)
                ]
            )
            if request.requiresEnabledCopyMenu {
                if case .unknown(let reason) = state, reason == .noCopyItem {
                    SelectionTrace.emit(
                        to: diagnostics,
                        .debug,
                        .pasteboard,
                        "copy menu has no Copy item, proceeding under weak evidence",
                        fields: [
                            "pid": .int(Int64(pid)),
                            "evidence": .evidence(request.evidence.kind)
                        ]
                    )
                } else {
                    guard state == .enabled else {
                        SelectionTrace.emit(
                            to: diagnostics,
                            .debug,
                            .pasteboard,
                            "automatic copy skipped without enabled Copy command",
                            fields: [
                                "pid": .int(Int64(pid)),
                                "menuState": .menuState(state.fieldValue),
                                "evidence": .evidence(request.evidence.kind)
                            ]
                        )
                        return InternalReadResponse(status: .copyBlocked)
                    }
                }
            } else if state == .disabled {
                SelectionTrace.emit(
                    to: diagnostics,
                    .debug,
                    .pasteboard,
                    "automatic copy skipped, copy disabled under weak evidence",
                    fields: [
                        "pid": .int(Int64(pid)),
                        "menuState": .menuState(state.fieldValue)
                    ]
                )
                return InternalReadResponse(status: .copyBlocked)
            }
            if !request.requiresEnabledCopyMenu, case .unknown(let reason) = state {
                SelectionTrace.emit(
                    to: diagnostics,
                    .debug,
                    .pasteboard,
                    "copy menu state unknown, proceeding under weak evidence",
                    fields: [
                        "pid": .int(Int64(pid)),
                        "reason": .staticToken(Self.reasonToken(reason))
                    ]
                )
            }
        } else {
            SelectionTrace.emit(
                to: diagnostics,
                .debug,
                .pasteboard,
                "automatic copy proceeding with strong evidence",
                fields: [
                    "pid": .int(Int64(pid)),
                    "evidence": .evidence(request.evidence.kind)
                ]
            )
        }
        if Task.isCancelled { return InternalReadResponse(status: .cancelled) }
        if let targetStillActive, !(await targetStillActive()) {
            return InternalReadResponse(status: .targetChanged)
        }
        guard frontmostPID() == pid else { return InternalReadResponse(status: .targetChanged) }

        let engine = PasteboardCopyEngine(
            configuration: configuration,
            coordinator: coordinator,
            authorizationFailure: {
                if Task.isCancelled { return .cancelled }
                if frontmostPID() != pid { return .targetChanged }
                return overlayPresent() ? .overlayActive : nil
            },
            isCopyAuthorized: {
                !Task.isCancelled && frontmostPID() == pid && !overlayPresent()
            },
            safetyDecision: safetyDecision,
            safetyDecisionProvider: safetyDecisionProvider,
            diagnostics: diagnostics
        )
        return await engine.captureResponse(pasteboard: pasteboard) {
            guard !Task.isCancelled, frontmostPID() == pid else { return }
            request.trigger()
        }
    }

    private static func reasonToken(_ reason: CopyMenuState.Reason) -> StaticToken {
        switch reason {
        case .timeout: "timeout"
        case .noMenuBar: "noMenuBar"
        case .noCopyItem: "noCopyItem"
        case .unreadable: "unreadable"
        }
    }
}
