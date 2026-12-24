// DeadlineBoundingTests.swift
// OpenSelectionTests
//
// Regression tests for watchdog-deadline-bounded AX workers using monotonic
// ContinuousClock.Instant deadlines decoupled from SelectionTrace.
import XCTest
import ApplicationServices
import Foundation
import OpenSelectionCore
import os
@testable import OpenSelection

final class DeadlineBoundingTests: XCTestCase {

    /// Past the deadline no AX IPC may be issued at all: inspect returns an empty target
    /// immediately instead of walking the accessibility tree.
    func testExpiredDeadlineSkipsAXInspect() {
        let expired = ContinuousClock.now.advanced(by: .seconds(-1))
        let start = ContinuousClock.now
        let target = AXElementInspector.inspect(deadline: expired)
        let elapsed = start.duration(to: ContinuousClock.now)
        XCTAssertLessThan(elapsed, .seconds(1), "expired deadline must skip AX IPC")
        XCTAssertNil(target.focusedApp)
        XCTAssertNil(target.focusedElement)
        XCTAssertNil(target.role)
        XCTAssertNil(target.selectedText)
        XCTAssertNil(target.webArea)
    }

    /// A menu probe with an expired deadline reports `.timedOut` without touching AX.
    func testExpiredDeadlineTimesOutMenuProbe() {
        let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let outcome = AXMenuNavigator.probeMenuItem(
            .copy,
            in: app,
            matchingShortcutOnly: true,
            timeout: 0.5,
            deadline: ContinuousClock.now.advanced(by: .seconds(-1))
        )
        guard case .timedOut = outcome else {
            return XCTFail("expired deadline must time out without issuing AX, got \(outcome)")
        }
    }

    /// A menu search with an expired deadline returns nil without touching AX.
    func testExpiredDeadlineSkipsMenuSearch() {
        let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let found = AXMenuNavigator.findMenuItem(
            .copy,
            in: app,
            timeout: 0.5,
            deadline: ContinuousClock.now.advanced(by: .seconds(-1))
        )
        XCTAssertNil(found, "expired deadline must skip the menu walk")
    }

    /// The coordinator passes a fresh monotonic deadline per inspect attempt, completely
    /// decoupled from SelectionTrace (works identically with trace == nil).
    func testCoordinatorPassesInspectDeadlinePerAttempt() async {
        let seen = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
        var configuration = InternalConfiguration()
        configuration.axReadTimeout = 5
        let coordinator = SelectionRetrievalCoordinator(
            configuration: configuration,
            inspect: { deadline, _ in
                seen.withLock { $0 = deadline }
                return AXElementInspector.Target()
            }
        )
        _ = await coordinator.retrieveResponse(for: TargetApp(bundleID: "com.test.app"))
        let deadline = seen.withLock { $0 }
        let unwrapped = try? XCTUnwrap(deadline, "inspect attempt must receive a monotonic deadline")
        guard let unwrapped else { return }
        let remaining = AXDeadlineRunner.remainingSeconds(until: unwrapped)
        XCTAssertGreaterThan(remaining, 4.0, "attempt budget must start near axReadTimeout")
        XCTAssertLessThanOrEqual(remaining, 5.0)
    }

    private final class AsyncCounter: @unchecked Sendable {
        private struct State {
            var count = 0
            var waiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func signal() {
            let ready = state.withLock { s -> [CheckedContinuation<Void, Never>] in
                s.count += 1
                var resumed: [CheckedContinuation<Void, Never>] = []
                s.waiters.removeAll { waiter in
                    if s.count >= waiter.target {
                        resumed.append(waiter.continuation)
                        return true
                    }
                    return false
                }
                return resumed
            }
            for continuation in ready {
                continuation.resume()
            }
        }

        func wait(for target: Int = 1) async {
            await withCheckedContinuation { continuation in
                let shouldResume = state.withLock { s -> Bool in
                    if s.count >= target { return true }
                    s.waiters.append((target, continuation))
                    return false
                }
                if shouldResume {
                    continuation.resume()
                }
            }
        }
    }

    func testRunnerSaturationInvokesOnSaturatedWithoutOnTimeoutAndRecovers() async {
        let runner = AXDeadlineRunner(label: "com.openselection.tests.saturation", maxConcurrent: 1)
        let started = AsyncCounter()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }

        let parked = Task {
            await runner.run(timeout: 2.0, fallback: "fallback") { _ in
                started.signal()
                release.wait()
                return "done"
            }
        }
        await started.wait()

        let saturatedCount = OSAllocatedUnfairLock(initialState: 0)
        let timeoutCount = OSAllocatedUnfairLock(initialState: 0)
        let start = ContinuousClock.now
        let overflow = await runner.run(
            timeout: 2.0,
            fallback: "busy",
            onSaturated: { saturatedCount.withLock { $0 += 1 } },
            onTimeout: { timeoutCount.withLock { $0 += 1 } },
            work: { _ in
                XCTFail("saturated runner must not execute overflow work")
                return "unexpected"
            }
        )
        XCTAssertEqual(overflow, "busy")
        XCTAssertLessThan(start.duration(to: ContinuousClock.now), .milliseconds(300))
        XCTAssertEqual(saturatedCount.withLock { $0 }, 1)
        XCTAssertEqual(timeoutCount.withLock { $0 }, 0)

        release.signal()
        let parkedResult = await parked.value
        XCTAssertEqual(parkedResult, "done")

        let recovered = await runner.run(timeout: 1.0, fallback: "busy") { _ in "ok" }
        XCTAssertEqual(recovered, "ok")
    }

    func testRunnerTimeoutInvokesOnTimeoutOnceAndRetainsPermitUntilWorkerExits() async {
        let runner = AXDeadlineRunner(label: "com.openselection.tests.timeout", maxConcurrent: 1)
        let started = AsyncCounter()
        let release = DispatchSemaphore(value: 0)
        let finished = AsyncCounter()
        defer { release.signal() }

        let timeoutCount = OSAllocatedUnfairLock(initialState: 0)
        let saturatedCount = OSAllocatedUnfairLock(initialState: 0)
        let first = await runner.run(
            timeout: 0.04,
            fallback: "timedOut",
            onSaturated: { saturatedCount.withLock { $0 += 1 } },
            onTimeout: { timeoutCount.withLock { $0 += 1 } },
            work: { _ in
                started.signal()
                release.wait()
                finished.signal()
                return "late"
            }
        )
        XCTAssertEqual(first, "timedOut")
        await started.wait()
        XCTAssertEqual(timeoutCount.withLock { $0 }, 1)
        XCTAssertEqual(saturatedCount.withLock { $0 }, 0)

        let capped = await runner.run(
            timeout: 0.5,
            fallback: "busy",
            onSaturated: { saturatedCount.withLock { $0 += 1 } },
            onTimeout: { timeoutCount.withLock { $0 += 1 } },
            work: { _ in
                XCTFail("timed-out worker must hold permit until it exits")
                return "unexpected"
            }
        )
        XCTAssertEqual(capped, "busy")
        XCTAssertEqual(saturatedCount.withLock { $0 }, 1)
        XCTAssertEqual(timeoutCount.withLock { $0 }, 1)

        release.signal()
        await finished.wait()
        try? await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(timeoutCount.withLock { $0 }, 1)

        let recovered = await runner.run(timeout: 1.0, fallback: "busy") { _ in "ok" }
        XCTAssertEqual(recovered, "ok")
    }

    func testRunnerPreCancelledTaskSkipsWorkAndDoesNotLeakPermit() async {
        let runner = AXDeadlineRunner(label: "com.openselection.tests.cancel", maxConcurrent: 1)
        let workRan = OSAllocatedUnfairLock(initialState: false)
        let saturatedCount = OSAllocatedUnfairLock(initialState: 0)
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)

        let cancelledTask = Task {
            await withCheckedContinuation { continuation in
                gate.withLock { $0 = continuation }
            }
            return await runner.run(
                timeout: 1.0,
                fallback: "cancelled",
                onSaturated: { saturatedCount.withLock { $0 += 1 } },
                work: { _ in
                    workRan.withLock { $0 = true }
                    return "ran"
                }
            )
        }
        while gate.withLock({ $0 }) == nil {
            await Task.yield()
        }
        cancelledTask.cancel()
        gate.withLock { cont in
            cont?.resume()
            cont = nil
        }
        let cancelledResult = await cancelledTask.value
        XCTAssertEqual(cancelledResult, "cancelled")
        XCTAssertFalse(workRan.withLock { $0 })
        XCTAssertEqual(saturatedCount.withLock { $0 }, 0)

        let recovered = await runner.run(timeout: 1.0, fallback: "busy") { _ in "ok" }
        XCTAssertEqual(recovered, "ok")
    }

    func testCoordinatorRecordsBusyWhenSaturatedAndTimedOutOnWatchdogExpiry() async {
        let maxConcurrent = InternalConfiguration.default.axMaxConcurrentInspects
        let started = AsyncCounter()
        let release = DispatchSemaphore(value: 0)
        defer {
            for _ in 0..<maxConcurrent { release.signal() }
        }

        var longConfig = InternalConfiguration()
        longConfig.axReadTimeout = 2.0
        let blockingCoordinator = SelectionRetrievalCoordinator(
            configuration: longConfig,
            inspect: { _, _ in
                started.signal()
                release.wait()
                return AXElementInspector.Target(role: "AXTextField", selectedText: "parked")
            }
        )

        var parkedTasks: [Task<InternalReadResponse, Never>] = []
        for _ in 0..<maxConcurrent {
            parkedTasks.append(Task {
                await blockingCoordinator.retrieveResponse(for: TargetApp(bundleID: "com.test.app"))
            })
        }
        await started.wait(for: maxConcurrent)

        let busyResponse = await blockingCoordinator.retrieveResponse(for: TargetApp(bundleID: "com.test.app"))
        XCTAssertEqual(busyResponse.status, .busy)

        for _ in 0..<maxConcurrent { release.signal() }
        for task in parkedTasks { _ = await task.value }

        var shortConfig = InternalConfiguration()
        shortConfig.axReadTimeout = 0.04
        let timeoutRelease = DispatchSemaphore(value: 0)
        let timeoutFinished = AsyncCounter()
        defer { timeoutRelease.signal() }
        let timeoutCoordinator = SelectionRetrievalCoordinator(
            configuration: shortConfig,
            inspect: { _, _ in
                timeoutRelease.wait()
                timeoutFinished.signal()
                return AXElementInspector.Target(role: "AXTextField", selectedText: "late")
            }
        )

        let timedOutResponse = await timeoutCoordinator.retrieveResponse(for: TargetApp(bundleID: "com.test.app"))
        XCTAssertEqual(timedOutResponse.status, .timedOut)
        timeoutRelease.signal()
        await timeoutFinished.wait()
        try? await Task.sleep(for: .milliseconds(10))
    }
}
