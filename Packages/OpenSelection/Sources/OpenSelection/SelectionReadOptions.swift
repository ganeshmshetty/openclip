// SelectionReadOptions.swift
// OpenSelection
//
// Options controlling how a selection retrieval request executes.
import Foundation

public enum CopyFallbackMode: Sendable, Equatable {
    /// Never post a synthetic copy; use Accessibility or script strategies only.
    case disabled
    /// Post a synthetic copy when permitted by evidence and overlay gates.
    case automatic
    /// Explicit user trigger allowing copy fallback under caller authorization.
    case explicit
}

public struct SelectionReadOptions: Sendable, Equatable {
    public var trigger: TriggerSource
    public var isSelectAll: Bool
    public var copyFallback: CopyFallbackMode
    public var requireCopyEvidence: Bool

    public init(
        trigger: TriggerSource = .programmatic,
        isSelectAll: Bool = false,
        copyFallback: CopyFallbackMode = .automatic,
        requireCopyEvidence: Bool = true
    ) {
        self.trigger = trigger
        self.isSelectAll = isSelectAll
        self.copyFallback = copyFallback
        self.requireCopyEvidence = requireCopyEvidence
    }

    public var allowCopyFallback: Bool {
        copyFallback != .disabled
    }

    public static let `default` = SelectionReadOptions()
}

public extension TriggerSource {
    static let mouseHold = TriggerSource(raw: "mouseHold")
}
