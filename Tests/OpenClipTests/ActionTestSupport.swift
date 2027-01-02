import Foundation
import Core
@testable import OpenClip

/// Minimal Sendable action stub shared across test files.
struct TestStubAction: Action, Sendable {
    let id: String
    let title: String
    var icon: ActionIcon
    var chrome: ActionChrome

    init(
        id: String,
        title: String,
        icon: ActionIcon = .symbol("star"),
        chrome: ActionChrome = ActionChrome(badge: .none, rowStyle: .standard, popupBehavior: .perform, source: .builtin)
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.chrome = chrome
    }

    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .none }
}

@MainActor
final class ManualMorphClock {
    struct Entry {
        let id: Int
        var isCancelled = false
        let duration: Duration?
        let action: @MainActor () -> Void
    }

    private var nextID = 0
    private(set) var nextTurnQueue: [Entry] = []
    private(set) var delayedQueue: [Entry] = []

    var pendingNextTurnCount: Int { nextTurnQueue.filter { !$0.isCancelled }.count }
    var pendingDelayedCount: Int { delayedQueue.filter { !$0.isCancelled }.count }
    var totalScheduledDelayedCount: Int { delayedQueue.count }

    func makeClock() -> FloatingBarMorphClock {
        FloatingBarMorphClock(
            nextTurn: { [weak self] action in
                guard let self else { return FloatingBarMorphCancellable {} }
                let id = self.nextID
                self.nextID += 1
                self.nextTurnQueue.append(Entry(id: id, duration: nil, action: action))
                return FloatingBarMorphCancellable { [weak self] in
                    self?.cancelNextTurn(id: id)
                }
            },
            after: { [weak self] duration, action in
                guard let self else { return FloatingBarMorphCancellable {} }
                let id = self.nextID
                self.nextID += 1
                self.delayedQueue.append(Entry(id: id, duration: duration, action: action))
                return FloatingBarMorphCancellable { [weak self] in
                    self?.cancelDelayed(id: id)
                }
            }
        )
    }

    private func cancelNextTurn(id: Int) {
        if let idx = nextTurnQueue.firstIndex(where: { $0.id == id }) {
            nextTurnQueue[idx].isCancelled = true
        }
    }

    private func cancelDelayed(id: Int) {
        if let idx = delayedQueue.firstIndex(where: { $0.id == id }) {
            delayedQueue[idx].isCancelled = true
        }
    }

    func flushNextTurns() {
        let snapshot = nextTurnQueue
        nextTurnQueue.removeAll()
        for entry in snapshot where !entry.isCancelled {
            entry.action()
        }
    }

    func flushDelayed() {
        let snapshot = delayedQueue
        delayedQueue.removeAll()
        for entry in snapshot where !entry.isCancelled {
            entry.action()
        }
    }

    /// Runs every queued callback even if cancelled, to verify generation guards independently.
    func forceFireAllIgnoringCancellation() {
        let turns = nextTurnQueue
        nextTurnQueue.removeAll()
        for entry in turns { entry.action() }
        let delayed = delayedQueue
        delayedQueue.removeAll()
        for entry in delayed { entry.action() }
    }
}
