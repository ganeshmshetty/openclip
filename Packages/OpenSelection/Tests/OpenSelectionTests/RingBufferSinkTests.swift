// RingBufferSinkTests.swift
// OpenSelectionTests
//
import Foundation
@testable import OpenSelection
import OpenSelectionDiagnostics
import XCTest

final class RingBufferSinkTests: XCTestCase {

    private func makeEvent(id: UInt64, level: LogLevel = .info) -> DiagnosticEvent {
        DiagnosticEvent(
            traceID: TraceID(rawValue: id),
            level: level,
            category: .cascade,
            message: "ring event",
            fields: ["seq": .int(Int64(id))],
            offsetMicros: id
        )
    }

    func testAppendWithinCapacityPreservesOrder() {
        let sink = RingBufferSink(capacity: 4, minimumLevel: .debug)
        sink.record(makeEvent(id: 1))
        sink.record(makeEvent(id: 2))
        sink.record(makeEvent(id: 3))

        let snap = sink.snapshot()
        XCTAssertEqual(snap.map(\.traceID.rawValue), [1, 2, 3])
        XCTAssertEqual(sink.droppedEventCount, 0)
    }

    func testOverflowEvictsOldestAndCountsDrops() {
        let sink = RingBufferSink(capacity: 3, minimumLevel: .debug)
        for i in 1...7 {
            sink.record(makeEvent(id: UInt64(i)))
        }

        let snap = sink.snapshot()
        XCTAssertEqual(snap.map(\.traceID.rawValue), [5, 6, 7])
        XCTAssertEqual(sink.droppedEventCount, 4)
    }

    func testMinimumLevelFilteringDoesNotAffectRingOrDropCount() {
        let sink = RingBufferSink(capacity: 2, minimumLevel: .warning)
        sink.record(makeEvent(id: 1, level: .debug))
        sink.record(makeEvent(id: 2, level: .info))
        sink.record(makeEvent(id: 3, level: .warning))
        sink.record(makeEvent(id: 4, level: .error))

        let snap = sink.snapshot()
        XCTAssertEqual(snap.map(\.traceID.rawValue), [3, 4])
        XCTAssertEqual(sink.droppedEventCount, 0)
    }

    func testZeroCapacityDropsAllEventsWithoutStoring() {
        let sink = RingBufferSink(capacity: 0, minimumLevel: .debug)
        sink.record(makeEvent(id: 1))
        sink.record(makeEvent(id: 2))

        XCTAssertTrue(sink.snapshot().isEmpty)
        XCTAssertEqual(sink.droppedEventCount, 2)
    }

    func testClearResetsSnapshotAndDroppedCount() {
        let sink = RingBufferSink(capacity: 2, minimumLevel: .debug)
        sink.record(makeEvent(id: 1))
        sink.record(makeEvent(id: 2))
        sink.record(makeEvent(id: 3))
        XCTAssertEqual(sink.droppedEventCount, 1)

        sink.clear()
        XCTAssertTrue(sink.snapshot().isEmpty)
        XCTAssertEqual(sink.droppedEventCount, 0)
    }

    func testConcurrentRecordingIsThreadSafe() async {
        let sink = RingBufferSink(capacity: 32, minimumLevel: .debug)
        let total = 500

        await withTaskGroup(of: Void.self) { group in
            for i in 1...total {
                group.addTask {
                    sink.record(DiagnosticEvent(
                        traceID: TraceID(rawValue: UInt64(i)),
                        level: .info,
                        category: .cascade,
                        message: "concurrent",
                        fields: ["seq": .int(Int64(i))]
                    ))
                }
            }
        }

        let snap = sink.snapshot()
        XCTAssertEqual(snap.count, 32)
        XCTAssertEqual(sink.droppedEventCount, UInt64(total - 32))
    }
}
