import AppKit
import ApplicationServices
import OpenSelectionCore
import XCTest
@testable import OpenSelection

final class SelectionReadResponseTests: XCTestCase {
    func testEmptyNativeReadIsDistinctFromCopyBlocked() async {
        let reader = SelectionRetrievalCoordinator(inspect: {
            AXElementInspector.Target(role: "AXTextField", selectedText: "")
        })
        let native = await reader.retrieveResponse(
            options: InternalReadOptions(copyFallback: .disabled)
        )
        XCTAssertNil(native.result)
        XCTAssertEqual(native.status, .copyBlocked)
        let response = await reader.retrieveResponse(
            for: TargetApp(bundleID: "com.apple.TextEdit"),
            rule: AppRules.builtIn.rule(for: TargetApp(bundleID: "com.apple.TextEdit")),
            options: InternalReadOptions(copyFallback: .disabled)
        )
        XCTAssertEqual(response.status, .noSelection)
    }

    func testDisabledPolicyIsExplainedWithoutInspecting() async {
        let reader = SelectionRetrievalCoordinator(inspect: {
            XCTFail("Disabled read must not inspect"); return AXElementInspector.Target()
        })
        let response = await reader.retrieveResponse(rule: AppRule(isDisabled: true))
        XCTAssertEqual(response.status, .policyBlocked)
    }

    func testInspectionTimeoutHasStableReason() async {
        let reader = SelectionRetrievalCoordinator(
            configuration: InternalConfiguration(axReadTimeout: 0.01),
            inspect: { Thread.sleep(forTimeInterval: 0.08); return AXElementInspector.Target() }
        )
        let response = await reader.retrieveResponse()
        XCTAssertNil(response.result)
        XCTAssertEqual(response.status, .timedOut)
    }

    func testCancellationBeforeReadIsExplained() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await SelectionRetrievalCoordinator().retrieveResponse()
        }
        let response = await task.value
        XCTAssertEqual(response.status, .cancelled)
    }

    func testCopyFailureSurvivesCompatibilityBoundary() async {
        let reader = SelectionRetrievalCoordinator(
            inspect: { AXElementInspector.Target() },
            detailedCopyCapture: { _ in .init(status: .copyBlocked) }
        )
        let response = await reader.retrieveResponse(
            options: InternalReadOptions(requireCopyEvidence: false)
        )
        XCTAssertEqual(response.status, .copyBlocked)
        XCTAssertNil(response.result)
    }

    func testChangedInspectedProcessIsExplained() async {
        let reader = SelectionRetrievalCoordinator(inspect: {
            AXElementInspector.Target(focusedApp: AXUIElementCreateApplication(getpid()))
        })
        let response = await reader.retrieveResponse(for: TargetApp(pid: getpid() + 1))
        XCTAssertEqual(response.status, .targetChanged)
    }

    @MainActor
    func testCaptureSummaryRecordsActualRestorationAndTiming() async {
        let board = NSPasteboard(name: .init(UUID().uuidString))
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let trace = SelectionTrace.create(trigger: .dragEnd)
        let response = await SelectionTrace.$current.withValue(trace) {
            await PasteboardCopyEngine(isCopyAuthorized: { true }).captureResponse(pasteboard: board) {
                board.clearContents()
                board.setString("selection", forType: .string)
            }
        }
        XCTAssertEqual(response.status, .selection)
        XCTAssertEqual(board.string(forType: .string), "original")
        XCTAssertEqual(trace.clipboardRestored, true)
        XCTAssertNotNil(trace.metricsSnapshot["copyCaptureMicros"])
        let blockedTrace = SelectionTrace.create(trigger: .dragEnd)
        _ = await SelectionTrace.$current.withValue(blockedTrace) {
            await PasteboardCopyEngine(isCopyAuthorized: { false }).captureResponse(pasteboard: board) {}
        }
        XCTAssertNil(blockedTrace.clipboardRestored)
    }

    @MainActor
    func testCopyTimeoutAndAuthorizationDenialAreDistinct() async {
        let board = NSPasteboard(name: .init(UUID().uuidString))
        defer { board.releaseGlobally() }
        let blocked = await PasteboardCopyEngine(isCopyAuthorized: { false })
            .captureResponse(pasteboard: board, timeout: 0.01) { XCTFail("Must not post") }
        XCTAssertEqual(blocked.status, .overlayActive)
        let timeout = await PasteboardCopyEngine(isCopyAuthorized: { true })
            .captureResponse(pasteboard: board, timeout: 0.01) {}
        XCTAssertEqual(timeout.status, .timedOut)
    }

    @MainActor
    func testUserCopyWhileCapturePendingPreservesUserClipboardAndReason() async {
        let board = NSPasteboard(name: .init(UUID().uuidString))
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        var physicalCopy = false
        var engine = PasteboardCopyEngine(isCopyAuthorized: { true })
        engine.userCopyObserved = { physicalCopy }
        let response = await engine.captureResponse(pasteboard: board, timeout: 0.05) {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000)
                physicalCopy = true
                board.clearContents()
                board.setString("user copy", forType: .string)
            }
        }
        XCTAssertEqual(response.status, .copyBlocked)
        XCTAssertNil(response.result)
        XCTAssertEqual(board.string(forType: .string), "user copy")
    }

    @MainActor
    func testSwitchDuringMenuReadDoesNotPostCopy() async {
        var pid: pid_t? = 123
        let board = NSPasteboard(name: .init(UUID().uuidString))
        defer { board.releaseGlobally() }
        let response = await AutomaticCopyCapture.captureResponse(
            request: CopyRequest(trigger: { XCTFail("Stale target must not receive copy") },
                                 evidence: CopyEvidence(.test, .weak)),
            pasteboard: board, frontmostPID: { pid },
            menuState: { _ in pid = 456; return .enabled },
            overlayPresent: { false }
        )
        XCTAssertEqual(response.status, .targetChanged)
    }
}
