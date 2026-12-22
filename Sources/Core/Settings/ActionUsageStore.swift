// ActionUsageStore.swift
// OpenClip
//
// Tracks how recently each action was used, MRU style (VS Code command-palette pattern):
// each `record` bumps a monotonically increasing counter per action ID, so a higher counter
// always means "used more recently". Persisted through `SettingsStore` so history survives
// launches. Search ranking consumes it only as a tie-break below match quality — a hot action
// can never outrank a better fuzzy match.
import Foundation

@MainActor
public final class ActionUsageStore {
    public static let shared = ActionUsageStore()

    private let settingsStore: SettingsStore
    private var cached: [String: Int]
    private var flushTask: Task<Void, Never>?
    private var hasPendingWrite = false
    private let debounceNanoseconds: UInt64

    public init(
        settingsStore: SettingsStore = DefaultSettingsStore.shared,
        debounceNanoseconds: UInt64 = 1_500_000_000
    ) {
        self.settingsStore = settingsStore
        self.cached = settingsStore.get(.actionUsageRecency)
        self.debounceNanoseconds = debounceNanoseconds
    }

    /// The current recency map: action ID → counter (higher = more recent). Empty when unused.
    public var recency: [String: Int] { cached }

    /// Records one use of `actionID`, bumping its counter above every other action's.
    public func record(_ actionID: String) {
        let highest = cached.values.max() ?? 0
        let (next, overflow) = highest.addingReportingOverflow(1)
        if overflow {
            // Persisted counter was at Int.max (e.g. corrupted/edited prefs) — a naive +1 would trap.
            // Reset the map with the recorded action at the lowest counter.
            cached = [actionID: 1]
        } else {
            cached[actionID] = next
        }
        scheduleFlush()
    }

    /// Persists any pending in-memory usage updates immediately.
    public func flush() {
        flushTask?.cancel()
        flushTask = nil
        guard hasPendingWrite else { return }
        hasPendingWrite = false
        settingsStore.set(.actionUsageRecency, value: cached)
    }

    /// Clears all usage history.
    public func reset() {
        flushTask?.cancel()
        flushTask = nil
        hasPendingWrite = false
        cached = [:]
        settingsStore.set(.actionUsageRecency, value: cached)
    }

    /// Test-isolation hook: cancels delayed writes and clears memory without touching preferences.
    internal func resetForTesting() {
        flushTask?.cancel()
        flushTask = nil
        hasPendingWrite = false
        cached = [:]
    }

    private func scheduleFlush() {
        hasPendingWrite = true
        flushTask?.cancel()
        let delay = debounceNanoseconds
        flushTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.flushTask = nil
            self.flush()
        }
    }
}
