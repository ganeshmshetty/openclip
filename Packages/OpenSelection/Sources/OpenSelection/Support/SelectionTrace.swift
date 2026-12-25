// SelectionTrace.swift
// OpenSelection
//
// Observe-only request-scoped trace emitting correlated events to a per-instance DiagnosticSink.
// Carries zero deadlines, budgets, or control-flow state.
package import CoreGraphics
internal import Foundation
package import OpenSelectionCore
internal import os

package final class SelectionTrace: Sendable {
    @TaskLocal package static var current: SelectionTrace?

    private static let idCounter = OSAllocatedUnfairLock<UInt64>(initialState: 1)

    package enum SkipReason: String, Sendable, Codable, Equatable {
        case cursorMismatch
        case noTextEvidence
        case notApplicableRole
        case secureField
        case menuItemDisabled
        case menuItemMissing
        case deadlineExhausted
        case blockedByPolicy
        case foreignOverlayPresent
        case windowMovedOrResized
        case earlierStrategyAuthoritative
    }

    package enum EmptyReason: String, Sendable, Codable, Equatable {
        case noSelection
        case rangeZero
        case valueNil
        case pasteboardUnchanged
        case whitespaceOnly
    }

    package enum StrategyFailureReason: String, Sendable, Codable, Equatable {
        case axError
        case scriptError
        case eventPostFailed
        case permissionDenied
        case timeout
    }

    package enum AttemptOutcome: Sendable, Codable, Equatable {
        case succeeded
        case skipped(SkipReason)
        case timedOut
        case empty(EmptyReason)
        case failed(StrategyFailureReason)
        case cancelled
    }

    package struct AttemptRecord: Sendable, Equatable {
        package let strategy: InternalStrategy
        package let outcome: AttemptOutcome
        package let startOffsetMicros: UInt32
        package let durationMicros: UInt32
        package let axErrorCode: AXErrorCode?

        package init(
            strategy: InternalStrategy,
            outcome: AttemptOutcome,
            startOffsetMicros: UInt32,
            durationMicros: UInt32,
            axErrorCode: AXErrorCode? = nil
        ) {
            self.strategy = strategy
            self.outcome = outcome
            self.startOffsetMicros = startOffsetMicros
            self.durationMicros = durationMicros
            self.axErrorCode = axErrorCode
        }
    }

    package struct TargetRecord: Sendable, Equatable {
        package let pid: Int32
        package let bundleID: String?
        package let isRosettaTranslated: Bool
        package let cursor: SelectionCursor?
        package let windowBounds: CGRect?

        package init(
            pid: Int32,
            bundleID: String? = nil,
            isRosettaTranslated: Bool = false,
            cursor: SelectionCursor? = nil,
            windowBounds: CGRect? = nil
        ) {
            self.pid = pid
            self.bundleID = bundleID
            self.isRosettaTranslated = isRosettaTranslated
            self.cursor = cursor
            self.windowBounds = windowBounds
        }
    }

    package let id: TraceID
    package let parent: TraceID?
    package let trigger: TriggerSource
    private let sink: (any DiagnosticSink)?
    private let startInstant: ContinuousClock.Instant

    private let recordedAttempts = OSAllocatedUnfairLock<[AttemptRecord]>(initialState: [])
    private let recordedTarget = OSAllocatedUnfairLock<TargetRecord?>(initialState: nil)
    private let readStatusState = OSAllocatedUnfairLock<InternalReadStatus>(initialState: .noSelection)
    private let finalOutcomeState = OSAllocatedUnfairLock<CaptureOutcome?>(initialState: nil)
    private let metricsState = OSAllocatedUnfairLock<[String: UInt64]>(initialState: [:])
    private let restoredState = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    package init(
        id: TraceID,
        parent: TraceID? = nil,
        trigger: TriggerSource = .programmatic,
        sink: (any DiagnosticSink)? = nil
    ) {
        self.id = id
        self.parent = parent
        self.trigger = trigger
        self.sink = sink
        self.startInstant = ContinuousClock.now
    }

    package static func nextID() -> TraceID {
        let next = idCounter.withLock { count in
            let id = count
            count += 1
            return id
        }
        return TraceID(rawValue: next)
    }

    package static func create(
        trigger: TriggerSource = .programmatic,
        parent: TraceID? = nil,
        sink: (any DiagnosticSink)? = nil
    ) -> SelectionTrace {
        SelectionTrace(id: nextID(), parent: parent, trigger: trigger, sink: sink)
    }

    package var elapsedMicros: UInt64 {
        let elapsed = ContinuousClock.now - startInstant
        let sec = max(0, elapsed.components.seconds)
        let atto = max(0, elapsed.components.attoseconds)
        return UInt64(sec) * 1_000_000 + UInt64(atto / 1_000_000_000_000)
    }

    package func log(
        _ level: LogLevel,
        _ category: LogCategory,
        _ message: LogMessage,
        phase: DiagnosticPhase = .point,
        stage: CascadeStage? = nil,
        fields: [String: FieldValue] = [:]
    ) {
        guard let sink else { return }
        let event = DiagnosticEvent(
            traceID: id,
            level: level,
            category: category,
            phase: phase,
            stage: stage,
            message: message,
            fields: fields,
            offsetMicros: elapsedMicros
        )
        sink.record(event)
    }

    package func beginStage(
        _ stage: CascadeStage,
        category: LogCategory = .cascade,
        message: LogMessage = "stage began"
    ) {
        log(.debug, category, message, phase: .begin, stage: stage)
    }

    package func endStage(
        _ stage: CascadeStage,
        category: LogCategory = .cascade,
        message: LogMessage = "stage ended"
    ) {
        log(.debug, category, message, phase: .end, stage: stage)
    }

    package static func emit(
        to sink: (any DiagnosticSink)?,
        _ level: LogLevel,
        _ category: LogCategory,
        _ message: LogMessage,
        phase: DiagnosticPhase = .point,
        stage: CascadeStage? = nil,
        traceID: TraceID? = nil,
        fields: [String: FieldValue] = [:]
    ) {
        if let active = Self.current, traceID == nil {
            active.log(level, category, message, phase: phase, stage: stage, fields: fields)
            return
        }
        guard let sink else { return }
        sink.record(DiagnosticEvent(
            traceID: traceID ?? TraceID(rawValue: 0),
            level: level,
            category: category,
            phase: phase,
            stage: stage,
            message: message,
            fields: fields,
            offsetMicros: 0
        ))
    }

    package func recordAttempt(_ attempt: AttemptRecord) {
        recordedAttempts.withLock { $0.append(attempt) }
    }

    package func recordTarget(_ target: TargetRecord) {
        recordedTarget.withLock { $0 = target }
    }

    package var attemptsSnapshot: [AttemptRecord] {
        recordedAttempts.withLock { $0 }
    }

    package var targetRecord: TargetRecord? {
        recordedTarget.withLock { $0 }
    }

    package var readStatus: InternalReadStatus {
        readStatusState.withLock { $0 }
    }

    package func recordReadStatus(_ status: InternalReadStatus) {
        readStatusState.withLock { $0 = status }
    }

    package var outcome: CaptureOutcome? {
        finalOutcomeState.withLock { $0 }
    }

    package func recordOutcome(_ outcome: CaptureOutcome) {
        finalOutcomeState.withLock { $0 = outcome }
    }

    package var metricsSnapshot: [String: UInt64] {
        metricsState.withLock { $0 }
    }

    package func addMetric(_ key: String, _ value: UInt64 = 1) {
        metricsState.withLock { $0[key, default: 0] += value }
    }

    package var clipboardRestored: Bool? {
        restoredState.withLock { $0 }
    }

    package func recordClipboardRestored(_ value: Bool) {
        restoredState.withLock { $0 = value }
    }

    package func complete(
        status: InternalReadStatus,
        configured: CascadeStage?,
        winner: CascadeStage?,
        bundleID: String? = nil
    ) {
        guard sink != nil else { return }
        let resolvedBundle = recordedTarget.withLock({ $0?.bundleID }) ?? bundleID
        var fields: [String: FieldValue] = [
            "bundleID": resolvedBundle.map(FieldValue.privateToken) ?? .sentinel(.unknown),
            "outcome": .staticToken(Self.statusToken(status)),
            "trigger": .trigger(trigger),
            "elapsedMicros": .micros(UInt32(clamping: elapsedMicros))
        ]
        if let configured {
            fields["configuredStrategy"] = .stage(configured)
        }
        if let winner {
            fields["winningStrategy"] = .stage(winner)
        } else {
            fields["winningStrategy"] = .sentinel(.none)
        }
        for (key, value) in metricsState.withLock({ $0 }) {
            fields[key] = .int(Int64(clamping: value))
        }
        if let value = restoredState.withLock({ $0 }) {
            fields["clipboardRestored"] = .bool(value)
        }
        let attempts = recordedAttempts.withLock { $0 }
        fields["attempts"] = .int(Int64(attempts.count))
        if let first = attempts.first, attempts.count > 1 {
            let reason: DiagnosticEvent.FallbackReason
            switch first.outcome {
            case .empty(let value):
                switch value {
                case .noSelection: reason = .noSelection
                case .rangeZero: reason = .rangeZero
                case .valueNil: reason = .valueNil
                case .pasteboardUnchanged: reason = .pasteboardUnchanged
                case .whitespaceOnly: reason = .whitespaceOnly
                }
            case .timedOut: reason = .timedOut
            case .failed: reason = .failed
            case .skipped: reason = .skipped
            case .cancelled: reason = .cancelled
            case .succeeded: reason = .richEnrichment
            }
            fields["fallbackReason"] = .fallback(reason)
        }
        let level: LogLevel = status == .selection ? .info
            : (status == .timedOut || status == .failed || status == .targetChanged ? .warning : .debug)
        log(level, .cascade, "selection completed", fields: fields)
    }

    internal static func statusToken(_ status: InternalReadStatus) -> DiagnosticEvent.StaticToken {
        switch status {
        case .selection: "selection"
        case .noSelection: "noSelection"
        case .targetChanged: "targetChanged"
        case .timedOut: "timedOut"
        case .copyBlocked: "copyBlocked"
        case .cancelled: "cancelled"
        case .clipboardFallback: "clipboardFallback"
        case .policyBlocked: "policyBlocked"
        case .busy: "busy"
        case .failed: "failed"
        case .tooLarge: "tooLarge"
        case .overlayActive: "overlayActive"
        case .pasteboardDenied: "pasteboardDenied"
        case .slowPasteboard: "slowPasteboard"
        case .copyEvidenceMissing: "copyEvidenceMissing"
        }
    }
}
