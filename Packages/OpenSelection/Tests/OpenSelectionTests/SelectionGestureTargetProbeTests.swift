import ApplicationServices
import XCTest
@testable import OpenSelection

final class SelectionGestureTargetProbeTests: XCTestCase {
    private struct PathResult {
        let isChrome: Bool
        let attributes: [String]

        var subroleQueries: Int {
            attributes.filter { $0 == kAXSubroleAttribute }.count
        }
    }

    private func walk(
        roles: [String],
        subroles: [String?] = []
    ) -> PathResult {
        var attributes: [String] = []
        let isChrome = SelectionGestureTargetProbe.walkWindowChrome(
            from: 0,
            deadline: ContinuousClock.now.advanced(by: .seconds(5)),
            attribute: { name, index in
                attributes.append(name)
                if name == kAXRoleAttribute {
                    return roles.indices.contains(index) ? roles[index] : nil
                }
                if name == kAXSubroleAttribute,
                   subroles.indices.contains(index),
                   let subrole = subroles[index] {
                    return subrole
                }
                return nil
            },
            parent: { index in
                index + 1 < roles.count ? index + 1 : nil
            }
        )
        return PathResult(isChrome: isChrome, attributes: attributes)
    }

    func testTerminalRolesShortCircuitBeforeReadingSubrole() {
        let nonChromeRoles = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXWebArea", "AXWindow"]
        let chromeRoles = ["AXToolbar", "AXTitleBar"]
        for role in nonChromeRoles + chromeRoles {
            let result = walk(roles: [role])
            XCTAssertEqual(result.isChrome, chromeRoles.contains(role), role)
            XCTAssertEqual(result.subroleQueries, 0, "\(role) must not read \(kAXSubroleAttribute)")
            XCTAssertFalse(result.attributes.contains(kAXSubroleAttribute))
        }
    }

    func testTerminalRoleStopsAncestorWalkWithoutSubroleRead() {
        let result = walk(roles: ["AXGroup", "AXTextArea"])
        XCTAssertFalse(result.isChrome)
        XCTAssertEqual(result.subroleQueries, 1, "Only the non-terminal AXGroup may read subrole")
    }

    func testNonTerminalRoleDetectsTitleBarSubrole() {
        let result = walk(roles: ["AXGroup"], subroles: ["AXTitleBar"])
        XCTAssertTrue(result.isChrome)
        XCTAssertEqual(result.subroleQueries, 1)
        XCTAssertTrue(result.attributes.contains(kAXSubroleAttribute))
    }

    func testRolePathClassification() {
        XCTAssertFalse(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXTextField", "AXToolbar", "AXWindow"]))
        XCTAssertFalse(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXStaticText", "AXWebArea", "AXWindow"]))
        XCTAssertFalse(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXStaticText", "AXGroup", "AXWindow"]))
        XCTAssertFalse(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXGroup", "AXWindow"]))
        XCTAssertTrue(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXGroup", "AXToolbar", "AXWindow"]))
        XCTAssertTrue(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXButton", "AXTitleBar", "AXWindow"]))
        XCTAssertFalse(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXUnknown", "AXUnknown"]))
        XCTAssertFalse(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXGroup"], subroles: ["AXUnknown"]))
        XCTAssertTrue(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXGroup", "AXUnknown"], subroles: [nil, "AXTitleBar"]))
    }

    func testBareWindowHitIsNotChrome() {
        XCTAssertFalse(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXWindow"]))
        XCTAssertFalse(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXWindow"], subroles: ["AXStandardWindow"]))
        XCTAssertFalse(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXWindow", "AXApplication"]))
        XCTAssertFalse(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXWindow", "AXToolbar"]),
                       "Roles past the window boundary belong to other windows and must not be read")
        XCTAssertTrue(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXToolbar", "AXWindow"]))
        XCTAssertTrue(SelectionGestureTargetProbe.isWindowChrome(ancestorRoles: ["AXButton", "AXWindow"], subroles: ["AXTitleBar", nil]))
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
            XCTAssertGreaterThan(deadline, ContinuousClock.now)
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
        for chrome in [false, true] {
            let probe = SelectionGestureTargetProbe(timeout: 1) { _, _, _ in chrome }
            let matched = await probe.isWindowChrome(at: .zero, pid: 99991)
            let invalid = await probe.isWindowChrome(at: .zero, pid: 0)
            XCTAssertEqual(matched, chrome)
            XCTAssertFalse(invalid)
        }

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
