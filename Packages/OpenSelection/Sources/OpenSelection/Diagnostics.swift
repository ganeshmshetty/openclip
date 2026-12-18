// Diagnostics.swift
// OpenSelection
//
// Per-instance diagnostic sink protocol, compile-time-private event types,
// closed field vocabulary, and AX error categorization.
internal import Foundation
public import OpenSelectionCore
package import ApplicationServices

/// Per-instance sink receiving structured, content-free diagnostic events.
public protocol DiagnosticSink: Sendable {
    func record(_ event: DiagnosticEvent)
}

/// Severity levels for structured diagnostics (no `.trace` level).
public enum LogLevel: UInt8, Sendable, Comparable, Codable, CaseIterable {
    case debug = 1
    case info = 2
    case warning = 3
    case error = 4
    case fault = 5

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Functional categories within OpenSelection.
public enum LogCategory: String, Sendable, Codable, CaseIterable {
    case monitor
    case ax
    case gate
    case cascade
    case pasteboard
    case enrichment
    case inspector
}

/// Whether a diagnostic event marks a point-in-time log or an interval span boundary.
public enum DiagnosticPhase: String, Sendable, Codable, CaseIterable {
    case point
    case begin
    case end
}

/// Cascade stages emitted as structured events and Instruments signpost intervals.
public enum CascadeStage: String, Sendable, Codable, CaseIterable {
    case axText = "ax-text"
    case axWeb = "ax-web"
    case officeScript = "office-script"
    case menuCopy = "menu-copy"
    case keyboardCopy = "keyboard-copy"
    case pasteboardRestore = "pasteboard-restore"
    case pasteProbe = "paste-probe"

    public var signpostName: StaticString {
        switch self {
        case .axText: "ax-text"
        case .axWeb: "ax-web"
        case .officeScript: "office-script"
        case .menuCopy: "menu-copy"
        case .keyboardCopy: "keyboard-copy"
        case .pasteboardRestore: "pasteboard-restore"
        case .pasteProbe: "paste-probe"
        }
    }
}

/// Unique identifier correlating events across a single selection operation.
public struct TraceID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    public var description: String {
        "Trace#\(rawValue)"
    }
}

/// Literal-only message preventing dynamic user text or clipboard content from
/// ever being interpolated into log messages at compile time.
public struct LogMessage: ExpressibleByStringLiteral, Sendable, CustomStringConvertible {
    public let text: StaticString

    public init(stringLiteral value: StaticString) {
        self.text = value
    }

    public var description: String {
        "\(text)"
    }
}

/// Compile-time literal token wrapper for static diagnostic keys/labels.
public struct StaticToken: ExpressibleByStringLiteral, Sendable, Equatable, Hashable, CustomStringConvertible {
    public let rawValue: StaticString

    public init(stringLiteral value: StaticString) {
        self.rawValue = value
    }

    public var description: String {
        "\(rawValue)"
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        "\(lhs.rawValue)" == "\(rhs.rawValue)"
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine("\(rawValue)")
    }
}

/// Coarse indicator of text presence, avoiding exposure of string lengths or content.
public enum TextPresence: String, Sendable, Codable, Equatable {
    case absent
    case empty
    case nonEmpty
}

/// Structured categorization of accessibility subsystem errors.
public enum AXErrorCode: String, Sendable, Codable, Equatable, CaseIterable {
    case apiDisabled
    case invalidUIElement
    case cannotComplete
    case attributeUnsupported
    case actionUnsupported
    case notImplemented
    case noValue
    case parameterizedAttributeUnsupported
    case notificationUnsupported
    case illegalArgument
    case other

    package init(axError: AXError) {
        switch axError {
        case .apiDisabled:
            self = .apiDisabled
        case .invalidUIElement:
            self = .invalidUIElement
        case .cannotComplete:
            self = .cannotComplete
        case .attributeUnsupported:
            self = .attributeUnsupported
        case .actionUnsupported:
            self = .actionUnsupported
        case .notImplemented:
            self = .notImplemented
        case .noValue:
            self = .noValue
        case .parameterizedAttributeUnsupported:
            self = .parameterizedAttributeUnsupported
        case .notificationUnsupported:
            self = .notificationUnsupported
        case .illegalArgument:
            self = .illegalArgument
        default:
            self = .other
        }
    }

    public enum LikelyCause: String, Sendable, Codable, Equatable {
        case permissionDenied
        case ipcTimeoutOrBusy
        case unsupportedByTarget
        case staleElement
        case unknown
    }

    public var likelyCause: LikelyCause {
        switch self {
        case .apiDisabled:
            return .permissionDenied
        case .cannotComplete:
            return .ipcTimeoutOrBusy
        case .invalidUIElement:
            return .staleElement
        case .attributeUnsupported, .notImplemented, .parameterizedAttributeUnsupported, .actionUnsupported:
            return .unsupportedByTarget
        default:
            return .unknown
        }
    }
}

/// Closed vocabulary for the origin trigger that initiated selection retrieval.
public enum TriggerSource: String, Sendable, Codable, Equatable, CaseIterable {
    case mouseUp
    case doubleClick
    case dragEnd
    case keyboardShortcut
    case programmatic
    case mouseHold
    case explicit

    private enum LegacyCodingKeys: String, CodingKey {
        case raw
    }

    public init(from decoder: Decoder) throws {
        if let container = try? decoder.singleValueContainer(),
           let raw = try? container.decode(String.self) {
            guard let value = Self(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Unknown TriggerSource: \(raw)"
                )
            }
            self = value
            return
        }
        let keyed = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let raw = try keyed.decode(String.self, forKey: .raw)
        guard let value = Self(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                forKey: .raw,
                in: keyed,
                debugDescription: "Unknown legacy TriggerSource: \(raw)"
            )
        }
        self = value
    }
}

/// Closed menu probe state representation for diagnostic fields.
public enum MenuStateField: String, Sendable, Codable, Equatable {
    case enabled
    case disabled
    case unknownTimeout
    case unknownNoMenuBar
    case unknownNoCopyItem
    case unknownUnreadable
}

/// Closed vocabulary for copy evidence reasons.
public enum EvidenceKind: String, Sendable, Codable, Equatable {
    case axSelectedText = "ax-selected-text"
    case axMarkerText = "ax-marker-text"
    case axSelectedTextRange = "ax-selected-text-range"
    case beamCursorTextControl = "beam-cursor+text-control"
    case beamCursor = "beam-cursor"
    case axTextControl = "ax-text-control"
    case axEmptyBrowserFallback = "ax-empty-browser-fallback"
    case browserCursorUnknown = "browser-cursor:unknown"
    case browserCursorPointingHand = "browser-cursor:pointingHand"
    case selectionGestureDragEnd = "selection-gesture:dragEnd"
    case selectionGestureDoubleClick = "selection-gesture:doubleClick"
    case selectionGestureMouseUp = "selection-gesture:mouseUp"
    case waivedAXBlindSurface = "waived-ax-blind-surface"
    case richEnrichment = "rich-enrichment"
    case explicit = "explicit"
    case unspecified = "unspecified"
    case test = "test"
}

/// Closed vocabulary for strategy fallback reasons.
public enum FallbackReasonField: String, Sendable, Codable, Equatable {
    case noSelection
    case rangeZero
    case valueNil
    case pasteboardUnchanged
    case whitespaceOnly
    case timedOut
    case failed
    case skipped
    case cancelled
    case richEnrichment
}

/// Closed cursor classification for diagnostic fields.
public enum CursorField: String, Sendable, Codable, Equatable {
    case beam, arrow, pointingHand, other, unknown
}

package extension SelectionCursor {
    var fieldValue: CursorField {
        switch self {
        case .beam: .beam
        case .arrow: .arrow
        case .pointingHand: .pointingHand
        case .other: .other
        case .unknown: .unknown
        }
    }
}

/// Closed sentinel values for missing diagnostic identifiers.
public enum SentinelField: String, Sendable, Codable, Equatable {
    case unavailable
    case unknown
    case none
}

/// Closed value vocabulary for structured diagnostic fields.
public enum FieldValue: Sendable, Equatable, Encodable {
    case int(Int64)
    case bool(Bool)
    case micros(UInt32)
    case presence(TextPresence)
    case ax(AXErrorCode)
    case stage(CascadeStage)
    case cursor(CursorField)
    case trigger(TriggerSource)
    case captureSource(CaptureSource)
    case blockReason(BlockReason)
    case failureReason(FailureReason)
    case menuState(MenuStateField)
    case evidence(EvidenceKind)
    case fallback(FallbackReasonField)
    case sentinel(SentinelField)
    case staticToken(StaticToken)
    case privateToken(String)

    private enum CodingKeys: String, CodingKey {
        case type, value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .int(let v):
            try container.encode("int", forKey: .type)
            try container.encode(v, forKey: .value)
        case .bool(let v):
            try container.encode("bool", forKey: .type)
            try container.encode(v, forKey: .value)
        case .micros(let v):
            try container.encode("micros", forKey: .type)
            try container.encode(v, forKey: .value)
        case .presence(let v):
            try container.encode("presence", forKey: .type)
            try container.encode(v, forKey: .value)
        case .ax(let v):
            try container.encode("ax", forKey: .type)
            try container.encode(v, forKey: .value)
        case .stage(let v):
            try container.encode("stage", forKey: .type)
            try container.encode(v, forKey: .value)
        case .cursor(let v):
            try container.encode("cursor", forKey: .type)
            try container.encode(v, forKey: .value)
        case .trigger(let v):
            try container.encode("trigger", forKey: .type)
            try container.encode(v, forKey: .value)
        case .captureSource(let v):
            try container.encode("captureSource", forKey: .type)
            try container.encode(v, forKey: .value)
        case .blockReason(let v):
            try container.encode("blockReason", forKey: .type)
            try container.encode(v, forKey: .value)
        case .failureReason(let v):
            try container.encode("failureReason", forKey: .type)
            try container.encode(v, forKey: .value)
        case .menuState(let v):
            try container.encode("menuState", forKey: .type)
            try container.encode(v, forKey: .value)
        case .evidence(let v):
            try container.encode("evidence", forKey: .type)
            try container.encode(v, forKey: .value)
        case .fallback(let v):
            try container.encode("fallback", forKey: .type)
            try container.encode(v, forKey: .value)
        case .sentinel(let v):
            try container.encode("sentinel", forKey: .type)
            try container.encode(v, forKey: .value)
        case .staticToken(let v):
            try container.encode("staticToken", forKey: .type)
            try container.encode(v.description, forKey: .value)
        case .privateToken(let v):
            try container.encode("privateToken", forKey: .type)
            try container.encode(v, forKey: .value)
        }
    }
}

/// Structured, content-free diagnostic event emitted during selection operations.
public struct DiagnosticEvent: Sendable, Encodable {
    public let traceID: TraceID
    public let level: LogLevel
    public let category: LogCategory
    public let phase: DiagnosticPhase
    public let stage: CascadeStage?
    public let message: String
    public let fields: [String: FieldValue]
    public let offsetMicros: UInt64

    package init(
        traceID: TraceID,
        level: LogLevel,
        category: LogCategory,
        phase: DiagnosticPhase = .point,
        stage: CascadeStage? = nil,
        message: LogMessage,
        fields: [String: FieldValue] = [:],
        offsetMicros: UInt64 = 0
    ) {
        self.traceID = traceID
        self.level = level
        self.category = category
        self.phase = phase
        self.stage = stage
        self.message = message.description
        self.fields = fields
        self.offsetMicros = offsetMicros
    }
}

/// Result of an accessibility operation preserving underlying error codes.
package enum AXReadResult<T>: @unchecked Sendable {
    case value(T)
    case failure(AXErrorCode)

    package var valueOrNil: T? {
        switch self {
        case .value(let val):
            return val
        case .failure:
            return nil
        }
    }
}
