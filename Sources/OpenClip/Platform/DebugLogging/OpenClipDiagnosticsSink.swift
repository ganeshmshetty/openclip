// OpenClipDiagnosticsSink.swift
// OpenClip
//
// Routes OpenSelection diagnostics into OpenClip's logging pipeline.
import Foundation
import Core
import OpenSelection

/// Routes OpenSelection diagnostics into OpenClip's logging.
public struct OpenClipDiagnosticsSink: OpenSelectionDiagnosticsSink {
    public let minimumLevel: OpenSelection.LogLevel

    public init(minimumLevel: OpenSelection.LogLevel = .debug) {
        self.minimumLevel = minimumLevel
    }

    public func record(_ event: DiagnosticEvent) {
        let coreLevel: Core.LogLevel
        switch event.level {
        case .trace, .debug:
            coreLevel = .debug
        case .info:
            coreLevel = .info
        case .warning:
            coreLevel = .warning
        case .error:
            coreLevel = .error
        case .fault:
            coreLevel = .fault
        }

        let formattedFields = event.fields.map { "\($0.key)=\(Self.format($0.value))" }.sorted().joined(separator: " ")
        let line = formattedFields.isEmpty
            ? "[\(event.traceID)] [\(event.category.rawValue)] \(event.message)"
            : "[\(event.traceID)] [\(event.category.rawValue)] \(event.message) [\(formattedFields)]"

        Log.selection.log(level: coreLevel, Core.LogMessage(stringValue: line))
    }

    public func finish(_ report: CascadeReport) {
        // Only the correlated completion event logs at normal level.
    }

    private static func format(_ value: OpenSelection.FieldValue) -> String {
        switch value {
        case .int(let v):
            return "\(v)"
        case .bool(let v):
            return v ? "true" : "false"
        case .micros(let v):
            return "\(v)µs"
        case .presence(let v):
            return v.rawValue
        case .ax(let v):
            return v.rawValue
        case .token(let v):
            return v
        }
    }
}
