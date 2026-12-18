// PrivacyCanaryTests.swift
// OpenSelectionTests
//
import ApplicationServices
import Foundation
@testable import OpenSelection
import OpenSelectionCore
import OpenSelectionDiagnostics
import XCTest

final class PrivacyCanaryTests: XCTestCase {

    func testCanaryZeroLeakGuarantee() async throws {
        let sink = RingBufferSink(capacity: 128, minimumLevel: .debug)

        let canary = "CANARY_SECRET_TOKEN_7f3a9b1c"
        let canaryBase64 = Data(canary.utf8).base64EncodedString()
        let canaryLength = canary.count

        let coordinator = SelectionRetrievalCoordinator(
            inspect: {
                AXElementInspector.Target(
                    focusedApp: nil,
                    focusedElement: nil,
                    role: "AXTextField",
                    subRole: nil,
                    parentRoles: [],
                    containedInRoles: [],
                    webArea: nil,
                    selectedText: canary,
                    selectedTextMarkerRange: nil,
                    value: canary,
                    selectedTextRange: nil,
                    bounds: CGRect(x: 10, y: 20, width: 200, height: 30)
                )
            },
            copyCapture: nil,
            diagnostics: sink
        )

        let trace = SelectionTrace.create(trigger: .programmatic, sink: sink)
        let response = await coordinator.retrieveResponse(
            for: TargetApp(bundleID: "com.apple.Notes", name: "Notes"),
            cursor: .beam,
            trace: trace,
            diagnostics: sink
        )

        XCTAssertNotNil(response.result)
        XCTAssertEqual(response.result?.text, canary)

        let events = sink.snapshot()
        let report = trace.buildReport()
        XCTAssertFalse(events.isEmpty)

        // 1. Serialize all events and report to JSON data and UTF-8 strings
        let encoder = JSONEncoder()
        let eventsData = try encoder.encode(events)
        let reportData = try encoder.encode(report)
        let eventsString = String(decoding: eventsData, as: UTF8.self)
        let reportString = String(decoding: reportData, as: UTF8.self)

        // 2. Assert zero leak of raw substring
        XCTAssertFalse(eventsString.contains(canary), "Diagnostic events leaked canary string!")
        XCTAssertFalse(reportString.contains(canary), "Cascade report leaked canary string!")

        // 3. Assert zero leak of base64
        XCTAssertFalse(eventsString.contains(canaryBase64), "Diagnostic events leaked canary base64!")
        XCTAssertFalse(reportString.contains(canaryBase64), "Cascade report leaked canary base64!")

        // 4. Assert zero leak of length
        for event in events {
            for (key, val) in event.fields {
                if case .int(let v) = val {
                    XCTAssertNotEqual(Int(v), canaryLength, "Field '\(key)' leaked canary length!")
                }
            }
        }

        // 5. Assert report presence reflects .nonEmpty without leaking text
        XCTAssertEqual(report.outcome, .selection(strategy: .axTextControl, presence: .nonEmpty))
    }

    func testSensitiveWrapperPreventsAccidentalSerialization() {
        let sensitive = Sensitive("confidential_password")
        XCTAssertEqual(sensitive.unwrap(), "confidential_password")
        XCTAssertFalse((sensitive as Any) is CustomStringConvertible)
        XCTAssertFalse((sensitive as Any) is CustomDebugStringConvertible)
        XCTAssertFalse((sensitive as Any) is any Encodable)
    }
}
