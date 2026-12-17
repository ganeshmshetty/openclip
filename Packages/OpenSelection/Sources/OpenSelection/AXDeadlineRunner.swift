// AXDeadlineRunner.swift
// OpenSelection
//
// Shared bounded-concurrency permit gate, deadline watchdog, and AX messaging-timeout helpers
// for off-main-actor Accessibility probes.
import ApplicationServices
import CoreGraphics
import Foundation
import os

internal final class AXDeadlineRunner: Sendable {
    private let queue: DispatchQueue
    private let inFlight = OSAllocatedUnfairLock(initialState: 0)
    private let defaultMaxConcurrent: Int

    init(
        label: String,
        qos: DispatchQoS = .userInitiated,
        maxConcurrent: Int = SelectionConfiguration.default.axMaxConcurrentInspects
    ) {
        self.queue = DispatchQueue(label: label, qos: qos, attributes: .concurrent)
        self.defaultMaxConcurrent = maxConcurrent
    }

    /// Runs `work` off the caller's executor under a bounded concurrency permit and deadline watchdog.
    /// Holds the permit until the worker exits so stalled AX targets cannot accumulate unbounded threads.
    func run<T: Sendable>(
        timeout: TimeInterval,
        maxConcurrent: Int? = nil,
        fallback: T,
        onTimeout: (@Sendable () -> Void)? = nil,
        work: @escaping @Sendable (_ deadline: Date) -> T
    ) async -> T {
        guard timeout > 0, !Task.isCancelled else { return fallback }
        let limit = maxConcurrent ?? defaultMaxConcurrent
        let acquired = inFlight.withLock { count -> Bool in
            guard count < limit else { return false }
            count += 1
            return true
        }
        guard acquired else { return fallback }

        let deadline = Date().addingTimeInterval(timeout)
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            let resume = OnceResume<T>()
            let watchdog = TaskBox()
            watchdog.set(Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if resume.resume(continuation, with: fallback) {
                    onTimeout?()
                }
            })

            queue.async { [inFlight] in
                defer { inFlight.withLock { $0 -= 1 } }
                guard Date() < deadline else {
                    if resume.resume(continuation, with: fallback) { watchdog.cancel() }
                    return
                }
                let value = work(deadline)
                let settled = Date() < deadline ? value : fallback
                if resume.resume(continuation, with: settled) { watchdog.cancel() }
            }
        }
        return Task.isCancelled ? fallback : result
    }

    static func applyTimeout(to element: AXUIElement, deadline: Date) -> Bool {
        applyTimeout(to: element, timeout: deadline.timeIntervalSinceNow)
    }

    @discardableResult
    static func applyTimeout(to element: AXUIElement, timeout: TimeInterval) -> Bool {
        guard timeout > 0 else { return false }
        return AXUIElementSetMessagingTimeout(element, Float(timeout)) == .success
    }

    static func attribute(_ name: String, of element: AXUIElement, deadline: Date) -> CFTypeRef? {
        guard applyTimeout(to: element, deadline: deadline) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func elementAttribute(_ name: String, of element: AXUIElement, deadline: Date) -> AXUIElement? {
        guard let value = attribute(name, of: element, deadline: deadline),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        // swiftlint:disable:next force_cast
        return (value as! AXUIElement)
    }

    static func elementAt(point: CGPoint, deadline: Date) -> AXUIElement? {
        // Never set a messaging timeout on the system-wide element: that changes the global
        // default for every AX element in this process. The caller's deadline race bounds this.
        guard deadline.timeIntervalSinceNow > 0 else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element) == .success else {
            return nil
        }
        return element
    }

    static func frame(of element: AXUIElement, deadline: Date) -> CGRect? {
        guard let value = attribute("AXFrame", of: element, deadline: deadline),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        // swiftlint:disable:next force_cast
        guard AXValueGetValue(value as! AXValue, .cgRect, &rect) else { return nil }
        return rect
    }
}
