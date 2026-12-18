// CaptureOutcome.swift
// OpenSelectionCore
//
// Mutually exclusive selection capture outcomes, block/failure reasons, and gesture descriptions.
public import Foundation

public enum CaptureOutcome: Sendable, Equatable {
    case selected(Selection)
    case empty
    case blocked(BlockReason)
    case failed(FailureReason)
}

public enum BlockReason: String, Sendable, Equatable, Codable {
    case ruleDisabled
    case excludedApp
    case overlayActive
    case pasteboardDenied
    case slowPasteboard
    case copyEvidenceMissing
    case copyBlocked
}

public enum FailureReason: String, Sendable, Equatable, Codable {
    case targetChanged
    case timedOut
    case busy
    case cancelled
    case tooLarge
    case internalError
}

public enum Gesture: Sendable, Equatable {
    case drag
    case multiClick(count: Int)
    case hold
    case keyboard(isSelectAll: Bool)
    case programmatic
}

public enum GestureOption: Hashable, Sendable {
    case drag
    case multiClick
    case hold(duration: TimeInterval)
    case keyboard
}
