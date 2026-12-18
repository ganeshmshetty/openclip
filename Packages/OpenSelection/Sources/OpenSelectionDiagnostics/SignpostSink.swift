// SignpostSink.swift
// OpenSelectionDiagnostics
//
// Diagnostics sink emitting Instruments intervals and points of interest via OSSignposter.
internal import Foundation
public import OpenSelection
internal import os

/// Diagnostics sink emitting Instruments intervals and events via `OSSignposter`.
public final class SignpostSink: DiagnosticSink, Sendable {
    private struct IntervalKey: Hashable, Sendable {
        let traceID: UInt64
        let stage: CascadeStage
    }

    private struct IntervalEntry: @unchecked Sendable {
        let state: OSSignpostIntervalState
    }

    public let minimumLevel: LogLevel
    private let signposter: OSSignposter
    private let activeIntervals = OSAllocatedUnfairLock<[IntervalKey: [IntervalEntry]]>(initialState: [:])

    public init(
        subsystem: String = "com.openselection",
        category: String = "retrieval",
        minimumLevel: LogLevel = .debug
    ) {
        self.signposter = OSSignposter(subsystem: subsystem, category: category)
        self.minimumLevel = minimumLevel
    }

    public func record(_ event: DiagnosticEvent) {
        guard event.level >= minimumLevel, signposter.isEnabled else { return }
        let signpostID = OSSignpostID(event.traceID.rawValue)

        switch event.phase {
        case .begin:
            guard let stage = event.stage else {
                emitPointEvent(event, id: signpostID)
                return
            }
            let key = IntervalKey(traceID: event.traceID.rawValue, stage: stage)
            let state = signposter.beginInterval(
                stage.signpostName,
                id: signpostID,
                "[\(event.traceID.rawValue, privacy: .public)] \(stage.rawValue, privacy: .public)"
            )
            activeIntervals.withLock { $0[key, default: []].append(IntervalEntry(state: state)) }

        case .end:
            guard let stage = event.stage else {
                emitPointEvent(event, id: signpostID)
                return
            }
            let key = IntervalKey(traceID: event.traceID.rawValue, stage: stage)
            let entry: IntervalEntry? = activeIntervals.withLock { map in
                guard var stack = map[key], !stack.isEmpty else { return nil }
                let popped = stack.removeFirst()
                if stack.isEmpty {
                    map.removeValue(forKey: key)
                } else {
                    map[key] = stack
                }
                return popped
            }
            if let entry {
                signposter.endInterval(
                    stage.signpostName,
                    entry.state,
                    "[\(event.traceID.rawValue, privacy: .public)] \(stage.rawValue, privacy: .public)"
                )
            }

        case .point:
            emitPointEvent(event, id: signpostID)
        }
    }

    private func emitPointEvent(_ event: DiagnosticEvent, id: OSSignpostID) {
        signposter.emitEvent(
            "DiagnosticEvent",
            id: id,
            "[\(event.traceID.rawValue, privacy: .public)] \(event.category.rawValue, privacy: .public): \(event.message, privacy: .public)"
        )
    }

    internal var activeIntervalCount: Int {
        activeIntervals.withLock { $0.values.reduce(0) { $0 + $1.count } }
    }
}
