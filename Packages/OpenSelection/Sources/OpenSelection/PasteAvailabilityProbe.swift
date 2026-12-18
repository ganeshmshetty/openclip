// PasteAvailabilityProbe.swift
// OpenSelection
//
// Determines whether an application can paste by inspecting the Edit -> Paste
// menu item through Accessibility or consulting rule overrides.
internal import AppKit
internal import ApplicationServices
internal import Foundation
internal import os

internal struct PasteAvailabilityProbe: Sendable {
    typealias Lookup = @Sendable (_ pid: pid_t, _ deadline: ContinuousClock.Instant?) -> Bool?

    private static let sharedRunner = AXDeadlineRunner(label: "com.openselection.ax-paste-probe")

    private let lookup: Lookup
    private let runner: AXDeadlineRunner
    private let diagnostics: (any DiagnosticSink)?
    let timeout: TimeInterval
    let maxConcurrent: Int

    init(
        configuration: InternalConfiguration = .default,
        diagnostics: (any DiagnosticSink)? = nil
    ) {
        let timeoutVal = configuration.axReadTimeout
        self.lookup = { pid, deadline in
            PasteAvailabilityProbe.editPasteEnabled(pid: pid, deadline: deadline, timeout: timeoutVal)
        }
        self.timeout = configuration.pasteProbeTimeout
        self.maxConcurrent = configuration.pasteProbeMaxConcurrent
        self.runner = Self.sharedRunner
        self.diagnostics = diagnostics
    }

    init(
        lookup: @escaping @Sendable (pid_t) -> Bool?,
        timeout: TimeInterval = 0.2,
        maxConcurrent: Int = 4,
        diagnostics: (any DiagnosticSink)? = nil
    ) {
        self.lookup = { pid, _ in lookup(pid) }
        self.timeout = timeout
        self.maxConcurrent = maxConcurrent
        self.runner = Self.sharedRunner
        self.diagnostics = diagnostics
    }

    init(
        lookupWithDeadline lookup: @escaping Lookup,
        timeout: TimeInterval = 0.2,
        maxConcurrent: Int = 4,
        diagnostics: (any DiagnosticSink)? = nil
    ) {
        self.lookup = lookup
        self.timeout = timeout
        self.maxConcurrent = maxConcurrent
        self.runner = Self.sharedRunner
        self.diagnostics = diagnostics
    }

    @MainActor
    func canPaste(in app: NSRunningApplication?, allowsPaste: Bool? = nil) async -> Bool? {
        if let allowsPaste {
            return allowsPaste
        }
        guard let app, !app.isTerminated else { return nil }
        return await probePaste(pid: app.processIdentifier)
    }

    nonisolated func probePaste(pid: pid_t) async -> Bool? {
        let timeoutSeconds = self.timeout
        let lookup = self.lookup
        let diagnostics = self.diagnostics
        let probeTraceID = SelectionTrace.current?.id ?? SelectionTrace.nextID()
        SelectionTrace.emit(
            to: diagnostics,
            .debug,
            .pasteboard,
            "paste probe began",
            phase: .begin,
            stage: .pasteProbe,
            traceID: probeTraceID,
            fields: ["pid": .int(Int64(pid))]
        )
        defer {
            SelectionTrace.emit(
                to: diagnostics,
                .debug,
                .pasteboard,
                "paste probe ended",
                phase: .end,
                stage: .pasteProbe,
                traceID: probeTraceID,
                fields: ["pid": .int(Int64(pid))]
            )
        }
        return await runner.run(
            timeout: timeoutSeconds,
            maxConcurrent: maxConcurrent,
            fallback: nil,
            onTimeout: {
                SelectionTrace.emit(
                    to: diagnostics,
                    .warning,
                    .pasteboard,
                    "paste probe lookup deadline exceeded",
                    traceID: probeTraceID,
                    fields: [
                        "pid": .int(Int64(pid)),
                        "timeoutMicros": .micros(UInt32(timeoutSeconds * 1_000_000))
                    ]
                )
            },
            work: { deadline in
                lookup(pid, deadline)
            }
        )
    }

    private nonisolated static func editPasteEnabled(
        pid: pid_t,
        deadline: ContinuousClock.Instant? = nil,
        timeout: TimeInterval = 0.5
    ) -> Bool? {
        let appElement = AXUIElementCreateApplication(pid)
        guard let pasteItem = AXMenuNavigator.findMenuItem(
            .paste,
            in: appElement,
            requireEnabled: false,
            timeout: timeout,
            deadline: deadline
        ) else {
            return nil
        }
        return enabledState(of: pasteItem, timeout: timeout)
    }

    nonisolated static func isPaste(title: String?, cmdChar: String?, cmdCharModifiers: UInt?) -> Bool {
        AXMenuNavigator.matches(.paste, title: title, identifier: nil, cmdChar: cmdChar, cmdModifiers: cmdCharModifiers)
    }

    private nonisolated static func enabledState(of element: AXUIElement, timeout: TimeInterval) -> Bool? {
        AXUIElementSetMessagingTimeout(element, Float(timeout))
        var enabledRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledRef) == .success,
              let value = enabledRef as? Bool else { return nil }
        return value
    }
}
