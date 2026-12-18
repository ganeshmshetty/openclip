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
}
