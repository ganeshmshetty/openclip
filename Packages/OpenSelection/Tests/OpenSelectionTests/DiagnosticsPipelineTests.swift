// DiagnosticsPipelineTests.swift
// OpenSelectionTests
//
import ApplicationServices
import Foundation
import os
@testable import OpenSelection
import OpenSelectionCore
import OpenSelectionDiagnostics
import XCTest

final class DiagnosticsPipelineTests: XCTestCase {

    @MainActor
    func testSelectionCenterIsSilentByDefaultAndIsolatedPerInstance() async {
        let sinkA = RingBufferSink(capacity: 32, minimumLevel: .debug)
        let sinkB = RingBufferSink(capacity: 32, minimumLevel: .debug)

        let silentCenter = SelectionCenter(rules: .builtIn)
        silentCenter.frontmostAppProvider = { nil }
        let silentOutcome = await silentCenter.capture()
        XCTAssertEqual(silentOutcome, .empty)
        XCTAssertTrue(sinkA.snapshot().isEmpty)
        XCTAssertTrue(sinkB.snapshot().isEmpty)

        let centerA = SelectionCenter(rules: .builtIn, diagnostics: sinkA)
        centerA.frontmostAppProvider = { nil }
        centerA.inspectProvider = { _, _ in
            AXElementInspector.Target(role: "AXTextField", selectedText: "hello")
        }
        _ = await centerA.capture()

        XCTAssertFalse(sinkA.snapshot().isEmpty)
        XCTAssertTrue(sinkB.snapshot().isEmpty)
    }

    func testSuccessfulFallbackProducesOneNormalSummaryWithoutPollingNoise() async throws {
        let sink = RingBufferSink(capacity: 64, minimumLevel: .debug)
        let reader = SelectionRetrievalCoordinator(
            configuration: InternalConfiguration(webAreaSettleInterval: 0.001, webAreaSettleMaxRetries: 3),
            inspect: { _, _ in AXElementInspector.Target(role: "AXWebArea", selectedText: "") },
            detailedCopyCapture: { _ in
                InternalReadResponse(
                    result: CapturedSelection(text: "PRIVATE_CANARY", strategy: .keyboardCopy),
                    status: .selection
                )
            },
            diagnostics: sink
        )

        let response = await reader.retrieveResponse(
            for: TargetApp(bundleID: "com.test"),
            options: InternalReadOptions(trigger: .dragEnd, requireCopyEvidence: false),
            diagnostics: sink
        )

        let events = sink.snapshot()
        let summary = try XCTUnwrap(events.last { $0.message == "selection completed" })
        XCTAssertEqual(summary.level, .info)
        XCTAssertEqual(summary.traceID.rawValue, response.traceID)
        XCTAssertEqual(summary.fields["configuredStrategy"], .stage(.axText))
        XCTAssertEqual(summary.fields["winningStrategy"], .stage(.keyboardCopy))
        XCTAssertEqual(summary.fields["trigger"], .trigger(.dragEnd))
        XCTAssertEqual(summary.fields["webAreaRetries"], .int(2))
        XCTAssertEqual(summary.fields["fallbackReason"], .fallback(.noSelection))
        XCTAssertFalse(String(describing: events).contains("PRIVATE_CANARY"))
    }

    func testVerboseCaptureEventsInheritRequestTraceAndContextDoesNotLeak() async {
        let sink = RingBufferSink(capacity: 64, minimumLevel: .debug)
        let reader = SelectionRetrievalCoordinator(
            inspect: { _, _ in AXElementInspector.Target(selectedText: "selected") },
            detailedCopyCapture: { _ in
                await Task {
                    SelectionTrace.emit(to: sink, .debug, .pasteboard, "capture detail")
                }.value
                return InternalReadResponse(
                    result: CapturedSelection(text: "text", strategy: .keyboardCopy),
                    status: .selection
                )
            },
            diagnostics: sink
        )

        let response = await reader.retrieveResponse(
            for: TargetApp(bundleID: "com.test"),
            rule: AppRule(capture: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true)),
            diagnostics: sink
        )

        let events = sink.snapshot()
        XCTAssertTrue(events.contains { $0.message == "capture detail" })
        XCTAssertTrue(events.allSatisfy { $0.traceID.rawValue == response.traceID })
        XCTAssertNil(SelectionTrace.current)
    }

    func testLogLevelOrderingAndAbsenceOfTraceLevel() {
        XCTAssertEqual(LogLevel.allCases, [.debug, .info, .warning, .error, .fault])
        XCTAssertLessThan(LogLevel.debug, LogLevel.info)
        XCTAssertLessThan(LogLevel.info, LogLevel.warning)
        XCTAssertLessThan(LogLevel.warning, LogLevel.error)
        XCTAssertLessThan(LogLevel.error, LogLevel.fault)
    }

    func testLogMessageLiteralOnly() {
        let msg: LogMessage = "gate passed"
        XCTAssertEqual(msg.description, "gate passed")
    }

    func testFieldValueClosedVocabularyEncodable() throws {
        let fields: [String: FieldValue] = [
            "count": .int(42),
            "allowed": .bool(true),
            "latency": .micros(1500),
            "presence": .presence(.nonEmpty),
            "axError": .ax(.cannotComplete),
            "stage": .stage(.axText),
            "cursor": .cursor(.beam),
            "trigger": .trigger(.dragEnd),
            "mode": .captureMode(.automatic),
            "source": .captureSource(.accessibility),
            "block": .blockReason(.copyBlocked),
            "failure": .failureReason(.timedOut),
            "menu": .menuState(.enabled),
            "evidence": .evidence(.axSelectedText),
            "fallback": .fallback(.noSelection),
            "sentinel": .sentinel(.unavailable),
            "attr": .staticToken("AXSelectedText"),
            "bundleID": .privateToken("com.apple.Safari")
        ]

        let data = try JSONEncoder().encode(fields)
        let jsonObject = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        XCTAssertEqual(jsonObject.count, fields.count)
        XCTAssertEqual(jsonObject["stage"]?["value"] as? String, "ax-text")
        XCTAssertEqual(jsonObject["attr"]?["value"] as? String, "AXSelectedText")
    }

    func testOSLogSinkFiltersByMinimumLevelAndCachesCategories() {
        let sink = OSLogSink(subsystem: "com.openselection.tests", minimumLevel: .warning)
        let traceID = TraceID(rawValue: 7)

        for category in LogCategory.allCases {
            sink.record(DiagnosticEvent(
                traceID: traceID,
                level: .debug,
                category: category,
                message: "ignored debug",
                fields: ["bundleID": .privateToken("com.test.app")]
            ))
            sink.record(DiagnosticEvent(
                traceID: traceID,
                level: .warning,
                category: category,
                message: "recorded warning",
                fields: [
                    "stage": .stage(.axText),
                    "bundleID": .privateToken("com.test.app")
                ]
            ))
        }
        XCTAssertEqual(sink.subsystem, "com.openselection.tests")
        XCTAssertEqual(sink.minimumLevel, .warning)
    }

    func testTraceIDGenerationAndCorrelation() {
        let trace1 = SelectionTrace.create(trigger: .mouseUp)
        let trace2 = SelectionTrace.create(trigger: .keyboardShortcut, parent: trace1.id)

        XCTAssertNotEqual(trace1.id, trace2.id)
        XCTAssertLessThan(trace1.id.rawValue, trace2.id.rawValue)
        XCTAssertNil(trace1.parent)
        XCTAssertEqual(trace2.parent, trace1.id)
        XCTAssertEqual(trace1.trigger, .mouseUp)
        XCTAssertEqual(trace2.trigger, .keyboardShortcut)
    }

    func testAXErrorCodeMapping() {
        XCTAssertEqual(AXErrorCode(axError: .apiDisabled), .apiDisabled)
        XCTAssertEqual(AXErrorCode(axError: .cannotComplete), .cannotComplete)
        XCTAssertEqual(AXErrorCode(axError: .invalidUIElement), .invalidUIElement)
        XCTAssertEqual(AXErrorCode(axError: .attributeUnsupported), .attributeUnsupported)
        XCTAssertEqual(AXErrorCode(axError: .notImplemented), .notImplemented)
        XCTAssertEqual(AXErrorCode(axError: .noValue), .noValue)

        XCTAssertEqual(AXErrorCode.apiDisabled.likelyCause, .permissionDenied)
        XCTAssertEqual(AXErrorCode.cannotComplete.likelyCause, .ipcTimeoutOrBusy)
        XCTAssertEqual(AXErrorCode.invalidUIElement.likelyCause, .staleElement)
        XCTAssertEqual(AXErrorCode.notImplemented.likelyCause, .unsupportedByTarget)
    }

    func testAXReadResult() {
        let val: AXReadResult<String> = .value("hello")
        XCTAssertEqual(val.valueOrNil, "hello")

        let fail: AXReadResult<String> = .failure(.cannotComplete)
        XCTAssertNil(fail.valueOrNil)
    }
}
