// CascadeReportTests.swift
// OpenSelectionTests
//
import ApplicationServices
import Foundation
import os
@testable import OpenSelection
import OpenSelectionCore
import OpenSelectionDiagnostics
import XCTest

final class CascadeReportTests: XCTestCase {

    func testCascadeReportAssemblyOnSuccess() async {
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
                    selectedText: "Hello world",
                    selectedTextMarkerRange: nil,
                    value: "Hello world",
                    selectedTextRange: nil,
                    bounds: CGRect(x: 100, y: 100, width: 200, height: 40)
                )
            },
            copyCapture: nil
        )

        let trace = SelectionTrace.create(trigger: .doubleClick)
        let response = await coordinator.retrieveResponse(
            for: TargetApp(bundleID: "com.apple.Safari", name: "Safari"),
            cursor: .beam,
            trace: trace
        )

        XCTAssertNotNil(response.result)
        let report = trace.buildReport()
        XCTAssertEqual(report.traceID, trace.id)
        XCTAssertEqual(report.trigger, .doubleClick)
        XCTAssertEqual(report.outcome, .selection(strategy: .axTextControl, presence: .nonEmpty))
        XCTAssertEqual(report.target?.bundleID, "com.apple.Safari")
        XCTAssertEqual(report.target?.framework, .webkit)
        XCTAssertEqual(report.target?.cursor, .iBeam)
        XCTAssertFalse(report.attempts.isEmpty)
        XCTAssertEqual(report.attempts[0].strategy, .axTextControl)
        XCTAssertEqual(report.attempts[0].outcome, .succeeded)
    }

    func testCascadeReportAssemblyOnExhaustion() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: {
                AXElementInspector.Target(
                    focusedApp: nil,
                    focusedElement: nil,
                    role: "AXButton",
                    subRole: nil,
                    parentRoles: [],
                    containedInRoles: [],
                    webArea: nil,
                    selectedText: nil,
                    selectedTextMarkerRange: nil,
                    value: nil,
                    selectedTextRange: nil,
                    bounds: nil
                )
            },
            copyCapture: { _ in nil }
        )

        let trace = SelectionTrace.create(trigger: .mouseUp)
        let response = await coordinator.retrieveResponse(
            for: TargetApp(bundleID: "com.test.Opaque", name: "Opaque"),
            cursor: .arrow,
            trace: trace
        )

        XCTAssertNil(response.result)
        let report = trace.buildReport()
        XCTAssertEqual(report.outcome, .none)
    }

    func testCascadeReportJSONCodableRoundtrip() throws {
        let report = CascadeReport(
            traceID: TraceID(rawValue: 99),
            trigger: .keyboardShortcut,
            target: TargetSnapshot(
                pid: 4242,
                bundleID: "com.apple.TextEdit",
                architecture: .arm64,
                isRosettaTranslated: false,
                framework: .native,
                cursor: .iBeam,
                windowBounds: CGRect(x: 10, y: 20, width: 300, height: 200)
            ),
            totalMicros: 1250,
            outcome: .selection(strategy: .axTextControl, presence: .nonEmpty),
            attempts: [
                StrategyAttempt(
                    strategy: .axTextControl,
                    outcome: .succeeded,
                    startOffsetMicros: 100,
                    durationMicros: 900,
                    axErrorCode: nil
                )
            ],
            dropped: 0,
            readStatus: .selection,
            metrics: ["axInspects": 1],
            clipboardRestored: nil
        )

        let data = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(CascadeReport.self, from: data)
        XCTAssertEqual(decoded, report)
        XCTAssertEqual(decoded.schemaVersion, 2)
    }

    func testCurrentSchemaVersionIsTwo() {
        XCTAssertEqual(CascadeReport.currentSchemaVersion, 2)
    }
}
