// OSLogSink.swift
// OpenSelectionDiagnostics
//
// Built-in sink forwarding structured events to Apple Unified Logging (os.Logger).
internal import Foundation
public import OpenSelection
internal import os

/// Diagnostics sink streaming structured events to cached `os.Logger` instances per category.
public struct OSLogSink: DiagnosticSink, Sendable {
    public let minimumLevel: LogLevel
    public let subsystem: String
    private let loggers: [LogCategory: Logger]

    public init(subsystem: String = "com.openselection", minimumLevel: LogLevel = .debug) {
        self.subsystem = subsystem
        self.minimumLevel = minimumLevel
        var cached: [LogCategory: Logger] = [:]
        cached.reserveCapacity(LogCategory.allCases.count)
        for category in LogCategory.allCases {
            cached[category] = Logger(subsystem: subsystem, category: category.rawValue)
        }
        self.loggers = cached
    }

    public func record(_ event: DiagnosticEvent) {
        guard event.level >= minimumLevel, let logger = loggers[event.category] else { return }

        var publicParts: [String] = []
        var privateParts: [String] = []
        for key in event.fields.keys.sorted() {
            guard let value = event.fields[key] else { continue }
            switch value {
            case .privateToken(let token):
                privateParts.append("\(key)=\(token)")
            default:
                publicParts.append("\(key)=\(Self.formatPublic(value))")
            }
        }

        let publicFields = publicParts.joined(separator: " ")
        let privateFields = privateParts.joined(separator: " ")

        let publicLine = publicFields.isEmpty
            ? "[\(event.traceID)] \(event.message)"
            : "[\(event.traceID)] \(event.message) [\(publicFields)]"

        if privateFields.isEmpty {
            switch event.level {
            case .debug:
                logger.debug("\(publicLine, privacy: .public)")
            case .info:
                logger.info("\(publicLine, privacy: .public)")
            case .warning:
                logger.warning("\(publicLine, privacy: .public)")
            case .error:
                logger.error("\(publicLine, privacy: .public)")
            case .fault:
                logger.fault("\(publicLine, privacy: .public)")
            }
        } else {
            switch event.level {
            case .debug:
                logger.debug("\(publicLine, privacy: .public) [\(privateFields, privacy: .private)]")
            case .info:
                logger.info("\(publicLine, privacy: .public) [\(privateFields, privacy: .private)]")
            case .warning:
                logger.warning("\(publicLine, privacy: .public) [\(privateFields, privacy: .private)]")
            case .error:
                logger.error("\(publicLine, privacy: .public) [\(privateFields, privacy: .private)]")
            case .fault:
                logger.fault("\(publicLine, privacy: .public) [\(privateFields, privacy: .private)]")
            }
        }
    }

    private static func formatPublic(_ value: FieldValue) -> String {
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
        case .captureMode(let v):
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
        case .privateToken:
            return "<redacted>"
        }
    }
}
