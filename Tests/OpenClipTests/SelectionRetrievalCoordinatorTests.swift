import XCTest
import ApplicationServices
import CoreGraphics
import OpenSelection
import os
@testable import Core
@testable import OpenClip

final class SelectionRetrievalCoordinatorTests: XCTestCase {

    private static func textFieldTarget(
        selectedText: String? = nil,
        role: String = "AXTextField",
        bounds: CGRect? = nil
    ) -> AXElementInspector.Target {
        AXElementInspector.Target(
            focusedApp: nil,
            focusedElement: nil,
            role: role,
            subRole: nil,
            parentRoles: [],
            containedInRoles: [],
            webArea: nil,
            selectedText: selectedText,
            selectedTextMarkerRange: nil,
            value: nil,
            selectedTextRange: nil,
            bounds: bounds
        )
    }

    func testCopyEvidencePolicyReachesDetailedCaptureThroughOpenClipBridge() async {
        final class RequestRecorder: @unchecked Sendable {
            var request: CopyRequest?
        }

        let recorder = RequestRecorder()
        let coordinator = SelectionRetrievalCoordinator(
            configuration: SelectionConfiguration(evidenceSettleMaxRetries: 0),
            inspect: { _ in Self.textFieldTarget(selectedText: nil, role: "AXTextField") },
            detailedCopyCapture: { request in
                recorder.request = request
                return SelectionReadResponse(
                    result: SelectionResult(text: "captured text"),
                    status: .selection
                )
            }
        )

        let response = await coordinator.retrieveResponse(
            for: AppIdentity(bundleIdentifier: "com.sublimetext.3"),
            policy: AppPolicyContext(retrievalMode: .keyboardCopy).selectionPolicy,
            cursor: .unknown
        )

        XCTAssertEqual(response.result?.text, "captured text")
        XCTAssertEqual(recorder.request?.evidence.reason, "ax-text-control")
        XCTAssertEqual(recorder.request?.evidence.strength, .weak)
        XCTAssertTrue(recorder.request?.requiresEnabledCopyMenu == true,
                      "Evidence-required retrieval must ask the detailed capture to validate weak evidence against the enabled Copy menu")
    }

    func testOpenClipDiagnosticsSinkRecordsCompletionWithoutDuplicatingReports() async {
        final class TestLogSink: LogSink, @unchecked Sendable {
            let messages = OSAllocatedUnfairLock<[String]>(initialState: [])
            func record(date: Date, category: String, level: Core.LogLevel, message: String) {
                if category == "selection" {
                    messages.withLock { $0.append(message) }
                }
            }
        }

        let previousSinks = Log.currentSinks()
        let testSink = TestLogSink()
        Log.addSink(testSink)
        defer {
            Log.restoreSinks(previousSinks)
            DiagnosticsHub.shared.reset()
        }

        let diagnosticsSink = OpenClipDiagnosticsSink(minimumLevel: .trace)
        DiagnosticsHub.shared.reset()
        DiagnosticsHub.shared.install(diagnosticsSink)
        DiagnosticsHub.shared.setReportMode(.always)

        let trace = SelectionTrace.create(trigger: .mouseUp)
        trace.log(.info, .cascade, "Testing diagnostic event", fields: ["testKey": .token("testValue")])

        trace.complete(status: .selection, configured: .axTextControl, winner: .axTextControl)
        let report = trace.buildReport(outcome: .selection(strategy: .axTextControl, presence: .nonEmpty))
        DiagnosticsHub.shared.emitReport(report)

        await DiagnosticsHub.shared.flush()

        let msgs = testSink.messages.withLock { $0 }.filter { $0.contains("[\(trace.id)]") }

        XCTAssertTrue(msgs.contains { $0.contains("Testing diagnostic event") && $0.contains("testKey=testValue") })
        XCTAssertEqual(msgs.filter { $0.contains("selection completed") }.count, 1)
        XCTAssertTrue(msgs.contains { $0.contains("outcome=selection") && $0.contains("winningStrategy=ax-text-control") })
        XCTAssertFalse(msgs.contains { $0.contains("[CascadeReport]") })
        XCTAssertEqual(msgs.count, 2)
    }
}
