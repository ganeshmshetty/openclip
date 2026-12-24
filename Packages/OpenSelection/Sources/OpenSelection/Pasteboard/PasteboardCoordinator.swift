// PasteboardCoordinator.swift
// OpenSelection
//
// Per-SelectionCenter owner for all temporary clipboard operations across background selection
// capture and action delivery. Coordinates ownership, enforces operation priority, preserves
// baseline snapshots across overlapping operations, and invalidates stale restorations.
internal import AppKit
internal import Foundation
internal import os

@MainActor
internal final class PasteboardSession: Sendable {
    let id = UUID()
    fileprivate(set) var didRestore = false
    let priority: PasteboardPriority
    let pasteboard: NSPasteboard

    private let cancelledLock = OSAllocatedUnfairLock(initialState: false)
    var isCancelled: Bool {
        cancelledLock.withLock { $0 }
    }

    private let copyPostedLock = OSAllocatedUnfairLock(initialState: false)
    var isCopyPosted: Bool {
        copyPostedLock.withLock { $0 }
    }

    private let onRestore: @Sendable (PasteboardSession, Int?) -> Void
    private let onCommitPermanent: @Sendable (PasteboardSession) -> Void

    fileprivate init(
        priority: PasteboardPriority,
        pasteboard: NSPasteboard,
        onRestore: @escaping @Sendable (PasteboardSession, Int?) -> Void,
        onCommitPermanent: @escaping @Sendable (PasteboardSession) -> Void
    ) {
        self.priority = priority
        self.pasteboard = pasteboard
        self.onRestore = onRestore
        self.onCommitPermanent = onCommitPermanent
    }

    fileprivate func markCancelled() {
        cancelledLock.withLock { $0 = true }
    }

    fileprivate func markCopyPosted() {
        copyPostedLock.withLock { $0 = true }
    }

    func restoreImmediately(expectedChangeCount: Int? = nil) {
        guard !isCancelled else { return }
        onRestore(self, expectedChangeCount)
    }

    func commitPermanent() {
        guard !isCancelled else { return }
        onCommitPermanent(self)
    }
}

@MainActor
internal final class PasteboardCoordinator: Sendable {
    private struct ActiveState {
        let session: PasteboardSession
        let baselineSnapshot: PasteboardSnapshot
        let initialChangeCount: Int
        var ownedChangeCount: Int?
        var pendingRestoreTask: Task<Void, Never>?
        var isExclusive = false
    }

    private struct CachedBaseline {
        let changeCount: Int
        let snapshot: PasteboardSnapshot
    }

    /// Shared per-pasteboard-name ownership registry so separate `SelectionCenter` instances
    /// targeting the same `NSPasteboard` serialize sessions and preserve baselines safely.
    @MainActor
    private final class ArbitrationStore {
        static let shared = ArbitrationStore()
        var states: [NSPasteboard.Name: ActiveState] = [:]
        var cachedBaselines: [NSPasteboard.Name: CachedBaseline] = [:]
        var waiters: [NSPasteboard.Name: [UUID: CheckedContinuation<Void, Never>]] = [:]
        var waitingUserActions: [NSPasteboard.Name: Int] = [:]
    }

    private static let maxCachedSnapshotBytes = 32 * 1024 * 1024

    private let store = ArbitrationStore.shared
    private let diagnostics: (any DiagnosticSink)?
    private let transientMarkers: Bool
    private(set) var snapshotCaptureCount = 0

    init(diagnostics: (any DiagnosticSink)? = nil, transientMarkers: Bool = true) {
        self.diagnostics = diagnostics
        self.transientMarkers = transientMarkers
    }

    func acquireSession(
        priority: PasteboardPriority,
        pasteboard: NSPasteboard = .general
    ) async throws -> PasteboardSession {
        let name = pasteboard.name
        if priority == .userAction { store.waitingUserActions[name, default: 0] += 1 }
        defer {
            if priority == .userAction { store.waitingUserActions[name, default: 0] -= 1 }
        }
        while true {
            try Task.checkCancellation()
            if let session = beginSession(priority: priority, pasteboard: pasteboard) {
                store.states[name]?.isExclusive = true
                return session
            }
            await waitForRelease(on: name)
        }
    }

    func yieldForInFlightOperations(on pasteboard: NSPasteboard = .general) async {
        while store.states[pasteboard.name]?.isExclusive == true, !Task.isCancelled {
            await waitForRelease(on: pasteboard.name)
        }
    }

    func hasExclusiveBackgroundCapture(on pasteboard: NSPasteboard = .general) -> Bool {
        let name = pasteboard.name
        guard store.waitingUserActions[name, default: 0] == 0,
              let state = store.states[name] else { return false }
        return state.isExclusive && state.session.priority == .backgroundCapture
    }

    /// Waits for an in-flight exclusive background capture to finish without preempting it,
    /// returning `nil` if cancelled, timed out, or superseded by a user action.
    func waitForBackgroundCaptureSlot(
        on pasteboard: NSPasteboard = .general,
        deadline: ContinuousClock.Instant
    ) async -> PasteboardSession? {
        let name = pasteboard.name
        while !Task.isCancelled && ContinuousClock.now < deadline {
            if let session = beginSession(priority: .backgroundCapture, pasteboard: pasteboard) {
                return session
            }
            guard hasExclusiveBackgroundCapture(on: pasteboard) else { return nil }
            let remaining = deadline - ContinuousClock.now
            guard remaining > .zero else { return nil }
            let waiter = Task { @MainActor [weak self] in
                guard let self, self.hasExclusiveBackgroundCapture(on: pasteboard) else { return }
                await self.waitForRelease(on: name)
            }
            let timeoutTask = Task { @MainActor in
                try? await Task.sleep(for: remaining)
                waiter.cancel()
            }
            await withTaskCancellationHandler {
                await waiter.value
            } onCancel: {
                waiter.cancel()
                timeoutTask.cancel()
            }
            timeoutTask.cancel()
        }
        return nil
    }

    private func waitForRelease(on name: NSPasteboard.Name) async {
        let id = UUID()
        let store = self.store
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(); return }
                store.waiters[name, default: [:]][id] = continuation
            }
        } onCancel: {
            Task { @MainActor in
                store.waiters[name]?.removeValue(forKey: id)?.resume()
            }
        }
    }

    private func wakeWaiters(on name: NSPasteboard.Name) {
        let pending = store.waiters.removeValue(forKey: name) ?? [:]
        for continuation in pending.values { continuation.resume() }
    }

    @discardableResult
    func beginSession(
        priority: PasteboardPriority,
        pasteboard: NSPasteboard = .general
    ) -> PasteboardSession? {
        let name = pasteboard.name
        if priority == .backgroundCapture, store.waitingUserActions[name, default: 0] > 0 { return nil }
        let baseline: PasteboardSnapshot
        if let existing = store.states[name] {
            guard !existing.isExclusive, priority >= existing.session.priority else { return nil }
            let expected = existing.ownedChangeCount ?? existing.initialChangeCount
            baseline = pasteboard.changeCount == expected
                ? existing.baselineSnapshot : captureOrReuseBaseline(for: pasteboard)
            existing.session.markCancelled()
            existing.pendingRestoreTask?.cancel()
        } else {
            baseline = captureOrReuseBaseline(for: pasteboard)
        }
        let session = PasteboardSession(
            priority: priority,
            pasteboard: pasteboard,
            onRestore: { [weak self] session, expected in
                MainActor.assumeIsolated { self?.handleRestore(for: session, expectedChangeCount: expected) }
            },
            onCommitPermanent: { [weak self] session in
                MainActor.assumeIsolated { self?.finish(session) }
            }
        )
        store.states[name] = ActiveState(session: session, baselineSnapshot: baseline,
                                         initialChangeCount: pasteboard.changeCount)
        return session
    }

    func recordOwnedWrite(changeCount: Int, for session: PasteboardSession) {
        guard isSessionActive(for: session) else { return }
        store.states[session.pasteboard.name]?.ownedChangeCount = changeCount
    }

    func markDirty(for session: PasteboardSession, changeCount: Int? = nil) {
        recordOwnedWrite(changeCount: changeCount ?? session.pasteboard.changeCount, for: session)
    }

    func markCopyPosted(for session: PasteboardSession, task: Task<Void, Never>? = nil) {
        guard isSessionActive(for: session) else { return }
        session.markCopyPosted()
        store.states[session.pasteboard.name]?.isExclusive = true
    }

    func markCaptureFinished(for session: PasteboardSession) {
        // Restoration/commit releases ownership; do not unlock before that happens.
    }

    func markDelivering(for session: PasteboardSession, task: Task<Void, Never>? = nil) {
        guard isSessionActive(for: session) else { return }
        store.states[session.pasteboard.name]?.isExclusive = true
    }

    func markDeliveryFinished(for session: PasteboardSession) {
        // The caller restores or commits synchronously after its delivery window.
    }

    func scheduleRestore(for session: PasteboardSession, delay: TimeInterval,
                         expectedChangeCount: Int? = nil) {
        guard isSessionActive(for: session) else { return }
        store.states[session.pasteboard.name]?.pendingRestoreTask?.cancel()
        if delay <= 0 { handleRestore(for: session, expectedChangeCount: expectedChangeCount); return }
        store.states[session.pasteboard.name]?.pendingRestoreTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.handleRestore(for: session, expectedChangeCount: expectedChangeCount)
        }
    }

    func cancelAndClear(pasteboard: NSPasteboard = .general) {
        store.cachedBaselines[pasteboard.name] = nil
        guard let state = store.states[pasteboard.name], !state.isExclusive else { return }
        state.session.markCancelled()
        state.pendingRestoreTask?.cancel()
        store.states[pasteboard.name] = nil
        wakeWaiters(on: pasteboard.name)
    }

    func isSessionActive(for session: PasteboardSession) -> Bool {
        store.states[session.pasteboard.name]?.session.id == session.id && !session.isCancelled
    }

    private func captureOrReuseBaseline(for pasteboard: NSPasteboard) -> PasteboardSnapshot {
        let name = pasteboard.name
        let currentCount = pasteboard.changeCount
        if let cached = store.cachedBaselines[name], cached.changeCount == currentCount {
            SelectionTrace.emit(
                to: diagnostics,
                .debug,
                .pasteboard,
                "pasteboard snapshot cache hit",
                fields: ["changeCount": .int(Int64(currentCount))]
            )
            return cached.snapshot
        }
        snapshotCaptureCount += 1
        let snapshot = PasteboardSnapshot.capture(pasteboard, diagnostics: diagnostics)
        if snapshot.estimatedByteCount <= Self.maxCachedSnapshotBytes {
            store.cachedBaselines[name] = CachedBaseline(changeCount: currentCount, snapshot: snapshot)
        } else {
            store.cachedBaselines[name] = nil
        }
        return snapshot
    }

    private func handleRestore(for session: PasteboardSession, expectedChangeCount: Int?) {
        let name = session.pasteboard.name
        guard let state = store.states[name], isSessionActive(for: session) else { return }
        let expected = expectedChangeCount ?? state.ownedChangeCount ?? state.initialChangeCount
        if state.ownedChangeCount != nil, session.pasteboard.changeCount == expected {
            SelectionTrace.emit(
                to: diagnostics,
                .debug,
                .pasteboard,
                "pasteboard restore began",
                phase: .begin,
                stage: .pasteboardRestore
            )
            state.baselineSnapshot.restore(to: session.pasteboard, transientMarkers: transientMarkers)
            session.didRestore = true
            SelectionTrace.emit(
                to: diagnostics,
                .debug,
                .pasteboard,
                "pasteboard restore ended",
                phase: .end,
                stage: .pasteboardRestore
            )
            if state.baselineSnapshot.estimatedByteCount <= Self.maxCachedSnapshotBytes {
                store.cachedBaselines[name] = CachedBaseline(
                    changeCount: session.pasteboard.changeCount,
                    snapshot: state.baselineSnapshot
                )
            } else {
                store.cachedBaselines[name] = nil
            }
        } else {
            store.cachedBaselines[name] = nil
        }
        finish(session)
    }

    private func finish(_ session: PasteboardSession) {
        guard isSessionActive(for: session) else { return }
        store.states[session.pasteboard.name]?.pendingRestoreTask?.cancel()
        store.states[session.pasteboard.name] = nil
        wakeWaiters(on: session.pasteboard.name)
    }
}
