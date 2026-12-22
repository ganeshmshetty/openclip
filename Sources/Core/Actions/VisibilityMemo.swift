// VisibilityMemo.swift
// OpenClip
//
// Presentation-scoped cache for expensive visibility answers. One memo is shared by the bar,
// palette, and prewarm paths for a single popup session; it is never reused across selections.
import Foundation

/// Presentation-scoped cache for expensive visibility answers. Shared by the bar, palette, and
/// prewarm for one popup session; never reused across selections.
public final class VisibilityMemo: @unchecked Sendable {
    /// A typed key for expensive intermediate values computed during one presentation.
    public struct Slot<Value: Sendable>: Sendable {
        fileprivate let key: String
        public init(_ key: String) { self.key = key }
    }

    private let lock = NSLock()
    private var actionResults: [String: Bool] = [:]
    private var cachedValues: [String: Any] = [:]

    public init() {}

    /// Returns the cached answer for an action in this presentation, if one exists.
    public func result(for actionID: String) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return actionResults[actionID]
    }

    /// Stores one final visibility answer for this presentation.
    public func store(_ result: Bool, for actionID: String) {
        lock.lock()
        actionResults[actionID] = result
        lock.unlock()
    }

    /// Returns a cached intermediate value, preserving stored `nil` misses as `.some(.none)`.
    public func cached<Value: Sendable>(_ slot: Slot<Value>) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        guard let stored = cachedValues[slot.key] else { return nil }
        return stored as? Value
    }

    /// Stores a presentation-scoped intermediate value, including `nil` misses.
    public func store<Value: Sendable>(_ value: Value, in slot: Slot<Value>) {
        lock.lock()
        cachedValues[slot.key] = value as Any
        lock.unlock()
    }
}
