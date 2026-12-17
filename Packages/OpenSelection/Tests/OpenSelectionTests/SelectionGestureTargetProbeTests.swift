import XCTest
@testable import OpenSelection

final class SelectionGestureTargetProbeTests: XCTestCase {
    func testRolePathClassification() {
        XCTAssertFalse(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXTextField", "AXToolbar", "AXWindow"]))
        XCTAssertFalse(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXStaticText", "AXWebArea", "AXWindow"]))
        XCTAssertFalse(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXWindow"]))
        XCTAssertFalse(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXWindow", "AXToolbar"]))
        XCTAssertTrue(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXGroup", "AXToolbar", "AXWindow"]))
        XCTAssertTrue(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXGroup", "AXUnknown"], subroles: [nil, "AXTitleBar"]))
    }

    @MainActor
    func testBlockedLookupReturnsFalseAtDeadlineWithoutWaitingForWorker() async {
        let unblock = DispatchSemaphore(value: 0)
        let started = expectation(description: "lookup started off main thread")
        let finished = expectation(description: "worker exits")
        let point = CGPoint(x: 120, y: 240)
        let probe = SelectionGestureTargetProbe(timeout: 0.1) { pid, axPoint, deadline in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertEqual(pid, 99991)
            XCTAssertEqual(axPoint, point)
            XCTAssertGreaterThan(deadline.timeIntervalSinceNow, 0)
            started.fulfill()
            _ = unblock.wait(timeout: .now() + 2)
            finished.fulfill()
            return true
        }
        defer { unblock.signal() }
        let start = Date()
        let request = Task { await probe.isWindowChrome(at: point, pid: 99991) }
        await fulfillment(of: [started], timeout: 1)
        let result = await request.value
        XCTAssertFalse(result)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        unblock.signal()
        await fulfillment(of: [finished], timeout: 1)
    }

    func testQuickLookupAndCancelledLookup() async {
        let probe = SelectionGestureTargetProbe(timeout: 1) { _, _, _ in true }
        let matched = await probe.isWindowChrome(at: .zero, pid: 99991)
        let invalid = await probe.isWindowChrome(at: .zero, pid: 0)
        XCTAssertTrue(matched)
        XCTAssertFalse(invalid)

        let unblock = DispatchSemaphore(value: 0)
        let started = expectation(description: "started")
        let slow = SelectionGestureTargetProbe(timeout: 1) { _, _, _ in
            started.fulfill()
            _ = unblock.wait(timeout: .now() + 2)
            return true
        }
        defer { unblock.signal() }
        let task = Task { await slow.isWindowChrome(at: .zero, pid: 99991) }
        await fulfillment(of: [started], timeout: 1)
        task.cancel()
        unblock.signal()
        let cancelled = await task.value
        XCTAssertFalse(cancelled)
    }
}
