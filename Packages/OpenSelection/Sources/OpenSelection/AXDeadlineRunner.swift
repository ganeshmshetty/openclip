// AXDeadlineRunner.swift
// OpenSelection
//
// Shared bounded-concurrency permit gate, monotonic deadline watchdog, and AX messaging-timeout
// helpers for off-main-actor Accessibility probes.
internal import ApplicationServices
internal import CoreGraphics
internal import Foundation
internal import os

internal final class AXDeadlineRunner: Sendable {
    private let queue: DispatchQueue
    private let inFlight = OSAllocatedUnfairLock(initialState: 0)
    private let defaultMaxConcurrent: Int

    init(
        label: String,
        qos: DispatchQoS = .userInitiated,
        maxConcurrent: Int = InternalConfiguration.default.axMaxConcurrentInspects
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
        onSaturated: (@Sendable () -> Void)? = nil,
        onTimeout: (@Sendable () -> Void)? = nil,
        work: @escaping @Sendable (_ deadline: ContinuousClock.Instant) -> T
    ) async -> T {
        guard timeout > 0, !Task.isCancelled else { return fallback }
        let limit = maxConcurrent ?? defaultMaxConcurrent
        let acquired = inFlight.withLock { count -> Bool in
            guard count < limit else { return false }
            count += 1
            return true
        }
        guard acquired else {
            onSaturated?()
            return fallback
        }

        let deadline = Self.deadline(after: timeout)
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            let resume = OnceResume<T>()
            let watchdog = TaskBox()
            watchdog.set(Task {
                try? await Task.sleep(for: .seconds(timeout))
                resume.resume(continuation, with: fallback) {
                    onTimeout?()
                }
            })

            queue.async { [inFlight] in
                defer { inFlight.withLock { $0 -= 1 } }
                guard ContinuousClock.now < deadline else {
                    if resume.resume(continuation, with: fallback, beforeResume: { onTimeout?() }) {
                        watchdog.cancel()
                    }
                    return
                }
                let value = work(deadline)
                let timedOut = ContinuousClock.now >= deadline
                let settled = timedOut ? fallback : value
                if resume.resume(continuation, with: settled, beforeResume: {
                    if timedOut { onTimeout?() }
                }) {
                    watchdog.cancel()
                }
            }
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

    static func applyTimeout(to element: AXUIElement, deadline: ContinuousClock.Instant) -> Bool {
        applyTimeout(to: element, timeout: remainingSeconds(until: deadline))
    }

    @discardableResult
    static func applyTimeout(to element: AXUIElement, timeout: TimeInterval) -> Bool {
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
}
