// LastActionResultStore.swift
// OpenClip
//
// In-memory store holding the most recent pasteable action output for the "Paste Last Result" hotkey.
// Never persisted to disk or UserDefaults.
import Foundation
import Core

@MainActor
public final class LastActionResultStore {
    public static let shared = LastActionResultStore()

    public private(set) var current: LastActionResult?

    public init(current: LastActionResult? = nil) {
        self.current = current
    }

    public func record(_ result: LastActionResult) {
        current = result
    }

    public func record(from actionResult: ActionResult) {
        guard let extracted = LastActionResult.extract(from: actionResult) else { return }
        current = extracted
    }

    public func reset() {
        current = nil
    }
}
