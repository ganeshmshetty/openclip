// OpenClipDiagnosticsSink.swift
// OpenClip
//
// Routes OpenSelection diagnostics into OpenClip's logging pipeline and an optional ring buffer.
import Foundation
import enum Core.Log
import struct Core.LogMessage
import OpenSelection
import OpenSelectionDiagnostics

/// Routes OpenSelection diagnostics into OpenClip's logging.
public struct OpenClipDiagnosticsSink: DiagnosticSink {
    public let minimumLevel: LogLevel
    public let ringBuffer: RingBufferSink?

    public init(minimumLevel: LogLevel = .debug, ringBuffer: RingBufferSink? = nil) {
        self.minimumLevel = minimumLevel
        self.ringBuffer = ringBuffer
    }

    public func record(_ event: DiagnosticEvent) {
        ringBuffer?.record(event)
        guard event.level >= minimumLevel else { return }

        let formattedFields = event.fields
            .map { "\($0.key)=\(Self.format($0.value, key: $0.key))" }
            .sorted()
            .joined(separator: " ")
        let line = formattedFields.isEmpty
            ? "[\(event.traceID)] [\(event.category.rawValue)] \(event.message)"
            : "[\(event.traceID)] [\(event.category.rawValue)] \(event.message) [\(formattedFields)]"
        let logMessage = Core.LogMessage(stringValue: line)

        switch event.level {
        case .debug:
            Core.Log.selection.log(level: .debug, logMessage)
        case .info:
            Core.Log.selection.log(level: .info, logMessage)
        case .warning:
            Core.Log.selection.log(level: .warning, logMessage)
        case .error:
            Core.Log.selection.log(level: .error, logMessage)
        case .fault:
            Core.Log.selection.log(level: .fault, logMessage)
        }
    }

    private static let publicMetadataTokenKeys: Set<String> = ["slowTypes", "ownerBundleID"]

    internal static func format(_ value: FieldValue, key: String) -> String {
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
        case .stage(let v):
            return v.rawValue
        case .cursor(let v):
            return v.rawValue
        case .trigger(let v):
            return v.rawValue
        case .captureSource(let v):
            return v.rawValue
        case .blockReason(let v):
            return v.rawValue
        case .failureReason(let v):
            return v.rawValue
        case .menuState(let v):
            return v.rawValue
        case .evidence(let v):
            return v.rawValue
        case .fallback(let v):
            return v.rawValue
        case .sentinel(let v):
            return v.rawValue
        case .staticToken(let v):
            return v.description
        case .privateToken(let v):
            return publicMetadataTokenKeys.contains(key) ? v : "<private>"
        }
    }
}
