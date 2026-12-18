// CapturePolicy.swift
// OpenSelectionCore
//
// Capability ceilings, per-app policies, and coarse capture sources.
internal import Foundation

public struct CaptureCapabilities: OptionSet, Sendable, Codable, Equatable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let accessibility = Self(rawValue: 1 << 0)
    public static let menuCopy      = Self(rawValue: 1 << 1)
    public static let keyboardCopy  = Self(rawValue: 1 << 2)
    public static let script        = Self(rawValue: 1 << 3)

    public static let all: Self = [.accessibility, .menuCopy, .keyboardCopy, .script]
    public static let nonIntrusive: Self = [.accessibility, .script]
}

/// Per-app capture constraints. Acts as the safety ceiling while internal engines
/// choose the exact mechanism and order.
public struct CapturePolicy: Sendable, Codable, Equatable {
    public var allowed: CaptureCapabilities
    public var preferCopy: Bool

    public init(allowed: CaptureCapabilities = .all, preferCopy: Bool = false) {
        self.allowed = allowed
        self.preferCopy = preferCopy
    }

    public static let automatic = CapturePolicy()
    public static let accessibilityOnly = CapturePolicy(allowed: .nonIntrusive)
}

/// Coarse mechanism class that succeeded. Fine-grained strategy steps live in `OpenSelectionDiagnostics`.
public enum CaptureSource: String, Sendable, Codable, Equatable {
    case accessibility
    case copy
    case script
}
