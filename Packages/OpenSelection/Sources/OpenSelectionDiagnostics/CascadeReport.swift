// CascadeReport.swift
// OpenSelectionDiagnostics
//
// Structured reporting of the multi-tier selection retrieval cascade.
public import CoreGraphics
internal import Foundation
public import OpenSelection
internal import OpenSelectionCore

/// Fine-grained retrieval strategy identifier used in diagnostic reports and preflights.
public enum SelectionStrategy: String, Codable, Sendable, CaseIterable {
    case axTextControl = "ax-text-control"
    case axWebArea = "ax-web-area"
    case browserScript = "browser-script"
    case menuCopy = "menu-copy"
    case keyboardCopy = "keyboard-copy"
    case officeScript = "office-script"
}

/// Stable, content-free outcome codes recorded on cascade diagnostic reports.
public enum SelectionReadStatus: String, Sendable, Codable, Equatable {
    case selection, noSelection, targetChanged, timedOut, copyBlocked, cancelled
    case clipboardFallback, policyBlocked, busy, failed, tooLarge
}

/// Coarse indicator of system CPU architecture.
public enum TargetArchitecture: String, Sendable, Codable, Equatable {
    case arm64
    case x86_64
    case unknown
}

/// Fingerprint of the target application's UI framework.
public enum FrameworkFingerprint: String, Sendable, Codable, Equatable {
    case native
    case webkit
    case chromium
    case gecko
    case electron
    case qt
    case flutter
    case office
    case terminal
    case catalyst
    case java
    case unknown
}

/// Coarse cursor classification for report snapshots.
public enum CursorKind: String, Sendable, Codable, Equatable {
    case iBeam
    case arrow
    case pointingHand
    case other
}

/// Snapshot of the target application without any window titles or user data.
public struct TargetSnapshot: Sendable, Codable, Equatable {
    public let pid: Int32
    public let bundleID: String?
    public let architecture: TargetArchitecture
    public let isRosettaTranslated: Bool
    public let framework: FrameworkFingerprint
    public let cursor: CursorKind?
    public let windowBounds: CGRect?

    public init(
        pid: Int32,
        bundleID: String? = nil,
        architecture: TargetArchitecture = .arm64,
        isRosettaTranslated: Bool = false,
        framework: FrameworkFingerprint = .unknown,
        cursor: CursorKind? = nil,
        windowBounds: CGRect? = nil
    ) {
        self.pid = pid
        self.bundleID = bundleID
        self.architecture = architecture
        self.isRosettaTranslated = isRosettaTranslated
        self.framework = framework
        self.cursor = cursor
        self.windowBounds = windowBounds
    }
}

/// Final outcome of a selection retrieval operation.
public enum FinalOutcome: Sendable, Codable, Equatable {
    case selection(strategy: SelectionStrategy, presence: TextPresence)
    case none
    case cancelled
}

/// Specific reason why a retrieval strategy was skipped before execution.
public enum SkipReason: String, Sendable, Codable, Equatable {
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

/// Specific reason why an executed strategy produced no text.
public enum EmptyReason: String, Sendable, Codable, Equatable {
    case noSelection
    case rangeZero
    case valueNil
    case pasteboardUnchanged
    case whitespaceOnly
}

/// Specific reason why an executed strategy failed.
public enum StrategyFailureReason: String, Sendable, Codable, Equatable {
    case axError
    case scriptError
    case eventPostFailed
    case permissionDenied
    case timeout
}

/// Outcome of an individual strategy attempt in the cascade.
public enum StrategyOutcome: Sendable, Codable, Equatable {
    case succeeded
    case skipped(SkipReason)
    case timedOut
    case empty(EmptyReason)
    case failed(StrategyFailureReason)
    case cancelled
}

/// Summary of an individual strategy execution within the cascade.
public struct StrategyAttempt: Sendable, Codable, Equatable {
    public let strategy: SelectionStrategy
    public let outcome: StrategyOutcome
    public let startOffsetMicros: UInt32
    public let durationMicros: UInt32
    public let axErrorCode: AXErrorCode?

    public init(
        strategy: SelectionStrategy,
        outcome: StrategyOutcome,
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

/// Comprehensive diagnostics report for a single selection retrieval run.
public struct CascadeReport: Sendable, Codable, Equatable {
    public static let currentSchemaVersion = 2

    public let schemaVersion: Int
    public let traceID: TraceID
    public let trigger: TriggerSource
    public let target: TargetSnapshot?
    public let totalMicros: UInt32
    public let outcome: FinalOutcome
    public let attempts: [StrategyAttempt]
    public let dropped: Int
    public let readStatus: SelectionReadStatus?
    public let metrics: [String: UInt64]?
    public let clipboardRestored: Bool?

    public init(
        schemaVersion: Int = CascadeReport.currentSchemaVersion,
        traceID: TraceID,
        trigger: TriggerSource,
        target: TargetSnapshot? = nil,
        totalMicros: UInt32,
        outcome: FinalOutcome,
        attempts: [StrategyAttempt] = [],
        dropped: Int = 0,
        readStatus: SelectionReadStatus? = nil,
        metrics: [String: UInt64]? = nil,
        clipboardRestored: Bool? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.traceID = traceID
        self.trigger = trigger
        self.target = target
        self.totalMicros = totalMicros
        self.outcome = outcome
        self.attempts = attempts
        self.dropped = dropped
        self.readStatus = readStatus
        self.metrics = metrics
        self.clipboardRestored = clipboardRestored
    }
}

package extension SelectionTrace {
    func buildReport(outcome explicitOutcome: FinalOutcome? = nil) -> CascadeReport {
        CascadeReport(trace: self, outcome: explicitOutcome)
    }
}

package extension CascadeReport {
    init(trace: SelectionTrace, outcome explicitOutcome: FinalOutcome? = nil) {
        let attempts = trace.attemptsSnapshot.map(StrategyAttempt.init(record:))
        let target = trace.targetRecord.map(TargetSnapshot.init(record:))
        let status = SelectionReadStatus(internalStatus: trace.readStatus)

        let resolvedOutcome: FinalOutcome
        if let explicitOutcome {
            resolvedOutcome = explicitOutcome
        } else if status == .cancelled {
            resolvedOutcome = .cancelled
        } else if case .selected(let selection) = trace.outcome,
                  let winning = attempts.last(where: { $0.outcome == .succeeded }) {
            let presence: TextPresence = selection.text.isEmpty ? .empty : .nonEmpty
            resolvedOutcome = .selection(strategy: winning.strategy, presence: presence)
        } else if let winning = attempts.last(where: { $0.outcome == .succeeded }),
                  status == .selection {
            resolvedOutcome = .selection(strategy: winning.strategy, presence: .nonEmpty)
        } else {
            resolvedOutcome = .none
        }

        let metrics = trace.metricsSnapshot
        self.init(
            traceID: trace.id,
            trigger: trace.trigger,
            target: target,
            totalMicros: UInt32(min(UInt64(UInt32.max), trace.elapsedMicros)),
            outcome: resolvedOutcome,
            attempts: attempts,
            dropped: 0,
            readStatus: status,
            metrics: metrics.isEmpty ? nil : metrics,
            clipboardRestored: trace.clipboardRestored
        )
    }
}

private extension SelectionStrategy {
    init(internalStrategy: InternalStrategy) {
        switch internalStrategy {
        case .axTextControl: self = .axTextControl
        case .axWebArea: self = .axWebArea
        case .browserScript: self = .browserScript
        case .menuCopy: self = .menuCopy
        case .keyboardCopy: self = .keyboardCopy
        case .officeScript: self = .officeScript
        }
    }
}

private extension SelectionReadStatus {
    init(internalStatus: InternalReadStatus) {
        switch internalStatus {
        case .selection: self = .selection
        case .noSelection: self = .noSelection
        case .targetChanged: self = .targetChanged
        case .timedOut: self = .timedOut
        case .copyBlocked: self = .copyBlocked
        case .cancelled: self = .cancelled
        case .clipboardFallback: self = .clipboardFallback
        case .policyBlocked: self = .policyBlocked
        case .busy: self = .busy
        case .failed: self = .failed
        case .tooLarge: self = .tooLarge
        case .overlayActive, .pasteboardDenied, .slowPasteboard, .copyEvidenceMissing:
            self = .copyBlocked
        }
    }
}

private extension StrategyAttempt {
    init(record: SelectionTrace.AttemptRecord) {
        self.init(
            strategy: SelectionStrategy(internalStrategy: record.strategy),
            outcome: StrategyOutcome(record: record.outcome),
            startOffsetMicros: record.startOffsetMicros,
            durationMicros: record.durationMicros,
            axErrorCode: record.axErrorCode
        )
    }
}

private extension StrategyOutcome {
    init(record: SelectionTrace.AttemptOutcome) {
        switch record {
        case .succeeded:
            self = .succeeded
        case .skipped(let reason):
            self = .skipped(SkipReason(record: reason))
        case .timedOut:
            self = .timedOut
        case .empty(let reason):
            self = .empty(EmptyReason(record: reason))
        case .failed(let reason):
            self = .failed(StrategyFailureReason(record: reason))
        case .cancelled:
            self = .cancelled
        }
    }
}

private extension SkipReason {
    init(record: SelectionTrace.SkipReason) {
        switch record {
        case .cursorMismatch: self = .cursorMismatch
        case .noTextEvidence: self = .noTextEvidence
        case .notApplicableRole: self = .notApplicableRole
        case .secureField: self = .secureField
        case .menuItemDisabled: self = .menuItemDisabled
        case .menuItemMissing: self = .menuItemMissing
        case .deadlineExhausted: self = .deadlineExhausted
        case .blockedByPolicy: self = .blockedByPolicy
        case .foreignOverlayPresent: self = .foreignOverlayPresent
        case .windowMovedOrResized: self = .windowMovedOrResized
        case .earlierStrategyAuthoritative: self = .earlierStrategyAuthoritative
        }
    }
}

private extension EmptyReason {
    init(record: SelectionTrace.EmptyReason) {
        switch record {
        case .noSelection: self = .noSelection
        case .rangeZero: self = .rangeZero
        case .valueNil: self = .valueNil
        case .pasteboardUnchanged: self = .pasteboardUnchanged
        case .whitespaceOnly: self = .whitespaceOnly
        }
    }
}

private extension StrategyFailureReason {
    init(record: SelectionTrace.StrategyFailureReason) {
        switch record {
        case .axError: self = .axError
        case .scriptError: self = .scriptError
        case .eventPostFailed: self = .eventPostFailed
        case .permissionDenied: self = .permissionDenied
        case .timeout: self = .timeout
        }
    }
}

private extension TargetSnapshot {
    init(record: SelectionTrace.TargetRecord) {
        let arch: TargetArchitecture
        #if arch(arm64)
        arch = record.isRosettaTranslated ? .x86_64 : .arm64
        #elseif arch(x86_64)
        arch = .x86_64
        #else
        arch = .unknown
        #endif

        self.init(
            pid: record.pid,
            bundleID: record.bundleID,
            architecture: arch,
            isRosettaTranslated: record.isRosettaTranslated,
            framework: SelectionInspector.frameworkFingerprint(for: record.bundleID),
            cursor: record.cursor.map { SelectionInspector.cursorKind(from: $0) },
            windowBounds: record.windowBounds
        )
    }
}
