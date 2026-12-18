// BoundedAXRunner.swift
// OpenClip
//
// Shared bounded-concurrency permit gate, monotonic deadline watchdog, and AX messaging-timeout
// helpers for off-main-actor Accessibility probes.
import ApplicationServices
import CoreGraphics
import Foundation
import os

internal final class BoundedAXRunner: Sendable {
    private let queue: DispatchQueue
    private let inFlight = OSAllocatedUnfairLock(initialState: 0)
    private let defaultMaxConcurrent: Int

    init(
        label: String,
        qos: DispatchQoS = .userInitiated,
        maxConcurrent: Int = 4
    ) {
        self.queue = DispatchQueue(label: label, qos: qos, attributes: .concurrent)
        self.defaultMaxConcurrent = maxConcurrent
    }

    /// Runs `work` off the caller's executor under a bounded concurrency permit and monotonic deadline watchdog.
    /// Holds the permit until the worker exits so stalled AX targets cannot accumulate unbounded threads.
    func run<T: Sendable>(
        timeout: TimeInterval,
        maxConcurrent: Int? = nil,
        fallback: T,
        work: @escaping @Sendable (_ deadline: ContinuousClock.Instant) -> T
    ) async -> T {
        guard timeout > 0, !Task.isCancelled else { return fallback }
        let limit = maxConcurrent ?? defaultMaxConcurrent
        let acquired = inFlight.withLock { count -> Bool in
            guard count < limit else { return false }
            count += 1
            return true
        }
        guard acquired else { return fallback }

        let deadline = Self.deadline(after: timeout)
        let resume = OnceResume<T>()
        let watchdog = TaskBox()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
                watchdog.set(Task {
                    try? await Task.sleep(for: .seconds(timeout))
                    _ = resume.resume(continuation, with: fallback)
                })

                queue.async { [inFlight] in
                    defer { inFlight.withLock { $0 -= 1 } }
                    guard ContinuousClock.now < deadline else {
                        if resume.resume(continuation, with: fallback) { watchdog.cancel() }
                        return
                    }
                    let value = work(deadline)
                    let settled = ContinuousClock.now < deadline ? value : fallback
                    if resume.resume(continuation, with: settled) { watchdog.cancel() }
                }
            }
        } onCancel: {
            watchdog.cancel()
        }
        return Task.isCancelled ? fallback : result
    }

    static func deadline(after timeout: TimeInterval) -> ContinuousClock.Instant {
        let clamped = max(0, timeout)
        let whole = Int64(clamped)
        let atto = Int64((clamped - Double(whole)) * 1_000_000_000_000_000_000)
        return ContinuousClock.now.advanced(by: Duration(secondsComponent: whole, attosecondsComponent: atto))
    }

    static func remainingSeconds(until deadline: ContinuousClock.Instant) -> TimeInterval {
        let remaining = deadline - ContinuousClock.now
        return max(0, Double(remaining.components.seconds) + Double(remaining.components.attoseconds) / 1e18)
    }

    @discardableResult
    static func applyTimeout(to element: AXUIElement, deadline: ContinuousClock.Instant) -> Bool {
        let timeout = remainingSeconds(until: deadline)
        guard timeout > 0 else { return false }
        return AXUIElementSetMessagingTimeout(element, Float(timeout)) == .success
    }

    static func attribute(_ name: String, of element: AXUIElement, deadline: ContinuousClock.Instant) -> CFTypeRef? {
        guard applyTimeout(to: element, deadline: deadline) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func elementAttribute(_ name: String, of element: AXUIElement, deadline: ContinuousClock.Instant) -> AXUIElement? {
        guard let value = attribute(name, of: element, deadline: deadline),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func elementAt(point: CGPoint, deadline: ContinuousClock.Instant) -> AXUIElement? {
        // Never set a messaging timeout on the system-wide element: that changes the global
        // default for every AX element in this process. The caller's deadline race bounds this.
        guard ContinuousClock.now < deadline else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element) == .success else {
            return nil
        }
        return element
    }

    static func frame(of element: AXUIElement, deadline: ContinuousClock.Instant) -> CGRect? {
        guard let value = attribute("AXFrame", of: element, deadline: deadline),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &rect) else { return nil }
        return rect
    }

    static func isAttributeSettable(_ name: String, on element: AXUIElement, deadline: ContinuousClock.Instant) -> Bool? {
        guard applyTimeout(to: element, deadline: deadline) else { return nil }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success else { return nil }
        return settable.boolValue
    }
}

private final class OnceResume<T: Sendable>: @unchecked Sendable {
    private let resumed = OSAllocatedUnfairLock(initialState: false)

    func resume(_ continuation: CheckedContinuation<T, Never>, with value: T) -> Bool {
        let shouldResume = resumed.withLock { flag -> Bool in
            guard !flag else { return false }
            flag = true
            return true
        }
        if shouldResume {
            continuation.resume(returning: value)
        }
        return shouldResume
    }
}

private final class TaskBox: Sendable {
    private struct State {
        var task: Task<Void, Never>?
        var cancelled = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func set(_ newValue: Task<Void, Never>) {
        let shouldCancel = state.withLock { state -> Bool in
            if state.cancelled { return true }
            state.task = newValue
            return false
        }
        if shouldCancel { newValue.cancel() }
    }

    func cancel() {
        let existing = state.withLock { state -> Task<Void, Never>? in
            state.cancelled = true
            let t = state.task
            state.task = nil
            return t
        }
        existing?.cancel()
    }
}
