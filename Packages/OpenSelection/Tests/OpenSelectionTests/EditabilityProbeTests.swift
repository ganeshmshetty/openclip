// EditabilityProbeTests.swift
// OpenSelectionTests
import XCTest
@testable import OpenSelection

final class EditabilityProbeTests: XCTestCase {
    func testProbeReturnsLookupResult() async {
        let probe = EditabilityProbe(lookup: { _, _ in true })
        let result = await probe.probe()
        XCTAssertEqual(result, true)
    }

    func testProbeReturnsNilWhenFocusedElementIsUnavailable() async {
        let probe = EditabilityProbe(lookup: { _, _ in nil })
        let result = await probe.probe()
        XCTAssertNil(result)
    }

    func testProbeRespectsDeadlineWatchdog() async {
        let probe = EditabilityProbe(
            lookup: { _, _ in
                Thread.sleep(forTimeInterval: 0.1)
                return true
            },
            timeout: 0.02
        )
        let result = await probe.probe()
        XCTAssertNil(result, "a lookup past the deadline must not answer")
    }

    func testPointEditabilityClassification() {
        XCTAssertTrue(EditabilityProbe.isEditable(
            hitIsEditableControl: true,
            focusedIsEditableControl: false,
            focusedFrame: nil,
            pressAXPoint: .zero
        ))
        let frame = CGRect(x: 100, y: 100, width: 200, height: 30)
        XCTAssertTrue(EditabilityProbe.isEditable(
            hitIsEditableControl: false,
            focusedIsEditableControl: true,
            focusedFrame: frame,
            pressAXPoint: CGPoint(x: 92, y: 115)
        ))
        XCTAssertFalse(EditabilityProbe.isEditable(
            hitIsEditableControl: false,
            focusedIsEditableControl: true,
            focusedFrame: frame,
            pressAXPoint: CGPoint(x: 10, y: 10)
        ))
    }

    func testEditableControlChecksSettabilityAndNonStandardRoles() {
        XCTAssertTrue(EditabilityProbe.isEditableControl(
            role: "AXTextField", isValueSettable: true, isSelectedTextSettable: false
        ))
        XCTAssertTrue(EditabilityProbe.isEditableControl(
            role: "AXTextArea", isValueSettable: nil, isSelectedTextSettable: nil
        ))
        XCTAssertFalse(EditabilityProbe.isEditableControl(
            role: "AXTextField", isValueSettable: false, isSelectedTextSettable: false
        ))
        XCTAssertTrue(EditabilityProbe.isEditableControl(
            role: "AXGroup", isValueSettable: false, isSelectedTextSettable: true
        ))
        XCTAssertFalse(EditabilityProbe.isEditableControl(
            role: "AXGroup", isValueSettable: nil, isSelectedTextSettable: false
        ))
    }

    @MainActor
    func testPointLookupRespectsDeadlineAndCancellation() async {
        let unblock = DispatchSemaphore(value: 0)
        let started = expectation(description: "point lookup started")
        let finished = expectation(description: "point lookup finished")
        let point = CGPoint(x: 120, y: 240)
        let probe = EditabilityProbe(timeout: 0.1) { pid, axPoint, deadline in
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
        let request = Task { await probe.isEditable(at: point, pid: 99991) }
        await fulfillment(of: [started], timeout: 1)
        let timedOut = await request.value
        XCTAssertFalse(timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        unblock.signal()
        await fulfillment(of: [finished], timeout: 1)

        for editable in [false, true] {
            let quick = EditabilityProbe(timeout: 1) { _, _, _ in editable }
            let quickResult = await quick.isEditable(at: .zero, pid: 99991)
            XCTAssertEqual(quickResult, editable)
        }
    }

    func testCancelledLookupCannotAuthorizeClipboardFallback() async {
        let unblock = DispatchSemaphore(value: 0)
        let started = expectation(description: "lookup started")
        let probe = EditabilityProbe(timeout: 1) { _, _, _ in
            started.fulfill()
            _ = unblock.wait(timeout: .now() + 2)
            return true
        }
        defer { unblock.signal() }
        let request = Task { await probe.isEditable(at: .zero, pid: 99991) }
        await fulfillment(of: [started], timeout: 1)
        request.cancel()
        unblock.signal()

        let result = await request.value
        XCTAssertFalse(result)
    }
}
