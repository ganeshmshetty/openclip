// PasteAvailabilityProbeTests.swift
// OpenSelectionTests
import XCTest
import AppKit
@testable import OpenSelection

final class PasteAvailabilityProbeTests: XCTestCase {

    func testPasteMatchByNonEnglishTitle_WhenNoCommandEquivalent() {
        XCTAssertTrue(PasteAvailabilityProbe.isPaste(title: "Coller", cmdChar: nil, cmdCharModifiers: nil))
        XCTAssertTrue(PasteAvailabilityProbe.isPaste(title: "Einfügen", cmdChar: nil, cmdCharModifiers: nil))
        XCTAssertTrue(PasteAvailabilityProbe.isPaste(title: "Pegar", cmdChar: nil, cmdCharModifiers: nil))
        XCTAssertTrue(PasteAvailabilityProbe.isPaste(title: "уметни", cmdChar: nil, cmdCharModifiers: nil))
        XCTAssertTrue(PasteAvailabilityProbe.isPaste(title: "umetni", cmdChar: nil, cmdCharModifiers: nil))
    }

    func testPasteMatchByCJKTitle() {
        XCTAssertTrue(PasteAvailabilityProbe.isPaste(title: "粘贴", cmdChar: nil, cmdCharModifiers: nil))
        XCTAssertTrue(PasteAvailabilityProbe.isPaste(title: "붙여넣기", cmdChar: nil, cmdCharModifiers: nil))
    }

    func testPasteMatchByCommandEquivalent() {
        // Shift modifier should be rejected
        XCTAssertFalse(PasteAvailabilityProbe.isPaste(title: "포함", cmdChar: "V", cmdCharModifiers: UInt(AXMenuItemModifiers.shift.rawValue)))
        // Plain Command+V matches
        XCTAssertTrue(PasteAvailabilityProbe.isPaste(title: nil, cmdChar: "V", cmdCharModifiers: 0))
        XCTAssertTrue(PasteAvailabilityProbe.isPaste(title: nil, cmdChar: "v", cmdCharModifiers: 0))
    }

    func testNonPasteItemsAreRejected() {
        XCTAssertFalse(PasteAvailabilityProbe.isPaste(title: "Copier", cmdChar: nil, cmdCharModifiers: nil))
        XCTAssertFalse(PasteAvailabilityProbe.isPaste(title: "Copy", cmdChar: nil, cmdCharModifiers: nil))
        XCTAssertFalse(PasteAvailabilityProbe.isPaste(title: nil, cmdChar: nil, cmdCharModifiers: nil))
        XCTAssertFalse(PasteAvailabilityProbe.isPaste(title: "Cut", cmdChar: "X", cmdCharModifiers: UInt(AXMenuItemModifiers.control.rawValue)))
    }

    @MainActor
    func testCanPasteHonorsPolicyDenyPaste() async {
        let probe = PasteAvailabilityProbe(lookup: { _ in true })
        let policy = SelectionPolicy(denyPaste: true)
        let canPaste = await probe.canPaste(in: NSRunningApplication.current, policy: policy)
        XCTAssertEqual(canPaste, false)
    }

    @MainActor
    func testCanPasteReturnsLookupResult() async {
        let probe = PasteAvailabilityProbe(lookup: { _ in true })
        let canPaste = await probe.canPaste(in: NSRunningApplication.current, policy: .default)
        XCTAssertEqual(canPaste, true)
    }

    func testProbePasteRespectsDeadlineWatchdog() async {
        let probe = PasteAvailabilityProbe(
            lookupWithDeadline: { _, deadline in
                Thread.sleep(forTimeInterval: 0.1)
                return true
            },
            timeout: 0.02
        )
        let result = await probe.probePaste(pid: 12345)
        XCTAssertNil(result, "Exceeded deadline must yield nil")
    }

    func testNonCommandModifierTokenIsRejected() {
        XCTAssertFalse(PasteAvailabilityProbe.isPaste(
            title: nil, cmdChar: "V", cmdCharModifiers: UInt(AXMenuItemModifiers.noCommand.rawValue)))
    }

    func testDeadlineAwareLookupReceivesDeadline() async {
        let deadlineReceived = expectation(description: "deadline received by lookup")
        let probe = PasteAvailabilityProbe(
            lookupWithDeadline: { pid, deadline in
                XCTAssertEqual(pid, 42)
                XCTAssertNotNil(deadline)
                if let deadline {
                    XCTAssertGreaterThan(deadline, Date())
                }
                deadlineReceived.fulfill()
                return true
            },
            timeout: 0.5
        )
        let result = await probe.probePaste(pid: 42)
        XCTAssertEqual(result, true)
        await fulfillment(of: [deadlineReceived], timeout: 1.0)
    }
}

/// A blocked lookup must not stop later probes.
final class PasteAvailabilityProbeGateTests: XCTestCase {

    private static let shortTimeout: TimeInterval = 0.1

    func testHungLookupReportsUnknownAtDeadlineWithoutWaitingForWorker() async {
        let unblock = DispatchSemaphore(value: 0)
        defer { unblock.signal() }
        let probe = PasteAvailabilityProbe(
            lookup: { _ in unblock.wait(); return true },
            timeout: Self.shortTimeout
        )

        let start = Date()
        let result = await probe.probePaste(pid: 1)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertNil(result, "watchdog must report unknown while the lookup is still blocked")
        XCTAssertGreaterThanOrEqual(elapsed, Self.shortTimeout - 0.02)
        XCTAssertLessThan(elapsed, 1.0, "the caller must resume at the deadline, not when the worker returns")
    }

    func testFreshProbeRunsWhileAbandonedWorkerIsStillParked() async {
        let unblock = DispatchSemaphore(value: 0)
        defer { unblock.signal() }
        let hungProbe = PasteAvailabilityProbe(
            lookup: { _ in unblock.wait(); return true },
            timeout: Self.shortTimeout
        )
        let hung = await hungProbe.probePaste(pid: 1)
        XCTAssertNil(hung)

        let freshProbe = PasteAvailabilityProbe(lookup: { _ in true }, timeout: 1.0)
        let start = Date()
        let fresh = await freshProbe.probePaste(pid: 2)
        XCTAssertEqual(fresh, true, "a fresh probe must get a real answer, not unknown")
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.3,
                          "a fresh probe must not queue behind the abandoned worker")
    }

    func testSaturatedGateRecoversOnlyAfterWorkersExit() async {
        let limit = SelectionConfiguration.default.pasteProbeMaxConcurrent
        let started = expectation(description: "cap-filling lookups started")
        started.expectedFulfillmentCount = limit
        started.assertForOverFulfill = true
        let unblock = DispatchSemaphore(value: 0)
        defer { for _ in 0..<limit { unblock.signal() } }

        let hungProbe = PasteAvailabilityProbe(
            lookup: { _ in
                started.fulfill()
                unblock.wait()
                return true
            },
            timeout: 0.5,
            maxConcurrent: limit
        )

        var parked: [Task<Bool?, Never>] = []
        for _ in 0..<limit {
            parked.append(Task { await hungProbe.probePaste(pid: 1) })
        }
        await fulfillment(of: [started], timeout: 2.0)

        let overflowProbe = PasteAvailabilityProbe(
            lookup: { _ in XCTFail("a saturated gate must not start another lookup"); return true },
            timeout: Self.shortTimeout,
            maxConcurrent: limit
        )
        let overflowStart = Date()
        let overflow = await overflowProbe.probePaste(pid: 1)
        XCTAssertNil(overflow, "saturated gate must report unknown")
        XCTAssertLessThan(Date().timeIntervalSince(overflowStart), 0.3, "overflow must fail fast, not queue")

        for task in parked {
            let parkedResult = await task.value
            XCTAssertNil(parkedResult, "parked probes must report unknown at the deadline")
        }
        try? await Task.sleep(nanoseconds: 100_000_000)

        let cappedProbe = PasteAvailabilityProbe(
            lookup: { _ in XCTFail("Hung workers still own permits"); return true },
            timeout: 1,
            maxConcurrent: limit
        )
        let capped = await cappedProbe.probePaste(pid: 1)
        XCTAssertNil(capped)
        for _ in 0..<limit { unblock.signal() }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let freshProbe = PasteAvailabilityProbe(lookup: { _ in false }, timeout: 1.0, maxConcurrent: limit)
        let freshStart = Date()
        let fresh = await freshProbe.probePaste(pid: 1)
        XCTAssertEqual(fresh, false, "permits must be free after workers exit")
        XCTAssertLessThan(Date().timeIntervalSince(freshStart), 0.3,
                          "a fresh probe must not wait behind abandoned workers")
    }

    func testCompletedLookupsReleasePermitsAndPropagateResults() async {
        let answers: [Bool?] = [true, false, nil, true, false, nil]
        XCTAssertGreaterThan(answers.count, SelectionConfiguration.default.pasteProbeMaxConcurrent)
        for expected in answers {
            let probe = PasteAvailabilityProbe(lookup: { _ in expected }, timeout: 1.0)
            let start = Date()
            let result = await probe.probePaste(pid: 1)
            XCTAssertEqual(result, expected)
            XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "a fast lookup must not wait for the watchdog")
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}
