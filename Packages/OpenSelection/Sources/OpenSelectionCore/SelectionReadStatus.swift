// SelectionReadStatus.swift
// OpenSelectionCore
//
// Stable, content-free outcome codes for selection retrieval and its callers.
import Foundation

/// Stable, content-free outcome codes for selection retrieval and its callers.
public enum SelectionReadStatus: String, Sendable, Codable, Equatable {
    case selection, noSelection, targetChanged, timedOut, copyBlocked, cancelled
    case clipboardFallback, policyBlocked, busy, failed, tooLarge
}
