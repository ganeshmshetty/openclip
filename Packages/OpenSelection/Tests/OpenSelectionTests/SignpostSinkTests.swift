// SignpostSinkTests.swift
// OpenSelectionTests
//
import Foundation
@testable import OpenSelection
import OpenSelectionCore
@testable import OpenSelectionDiagnostics
import XCTest

final class SignpostSinkTests: XCTestCase {

    func testSignpostSinkHandlesStageIntervalsAndPointEventsWithoutLeakingState() {
        let sink = SignpostSink(minimumLevel: .debug)
        let trace = SelectionTrace.create(trigger: .keyboardShortcut, sink: sink)

        for stage in CascadeStage.allCases {
            trace.beginStage(stage)
            trace.log(.info, .cascade, "Testing signpost event", fields: ["stage": .stage(stage)])
            trace.endStage(stage)
        }

        XCTAssertEqual(sink.activeIntervalCount, 0)
    }

    func testSignpostSinkHandlesUnmatchedEndSafely() {
        let sink = SignpostSink(minimumLevel: .debug)
        let trace = SelectionTrace.create(trigger: .programmatic, sink: sink)

        trace.endStage(.pasteProbe)
        trace.log(.debug, .pasteboard, "Unmatched end handled safely")

        XCTAssertEqual(sink.activeIntervalCount, 0)
    }
}
