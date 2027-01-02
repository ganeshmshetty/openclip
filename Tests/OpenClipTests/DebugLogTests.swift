import XCTest
@testable import Core
@testable import OpenClip

private func makeLogEntry(_ n: Int, category: String = "test", level: DebugLogLevel = .info) -> DebugLogEntry {
    DebugLogEntry(id: 0, date: Date(timeIntervalSince1970: Double(n)), category: category, level: level, message: "m\(n)")
}

final class DebugLogBufferTests: XCTestCase {
    func testAppendsStayChronological() {
        let buffer = DebugLogBuffer(capacity: 10)
        buffer.append(makeLogEntry(1))
        buffer.append(makeLogEntry(2))
        buffer.append(makeLogEntry(3))
        XCTAssertEqual(buffer.snapshot().map(\.message), ["m1", "m2", "m3"])
    }

    func testCapacityEvictsOldest() {
        let buffer = DebugLogBuffer(capacity: 3)
        for n in 1...5 { buffer.append(makeLogEntry(n)) }
        XCTAssertEqual(buffer.snapshot().map(\.message), ["m3", "m4", "m5"])
        XCTAssertEqual(buffer.count, 3)
    }

    func testAppendAssignsStableSequentialIDs() {
        let buffer = DebugLogBuffer(capacity: 10)
        buffer.append(makeLogEntry(1))
        buffer.append(makeLogEntry(2))
        buffer.append(makeLogEntry(3))
        XCTAssertEqual(buffer.snapshot().map(\.id), [0, 1, 2])
    }

    func testClearEmpties() {
        let buffer = DebugLogBuffer(capacity: 10)
        buffer.append(makeLogEntry(1))
        buffer.clear()
        XCTAssertTrue(buffer.snapshot().isEmpty)
    }

    func testAppendContentsOf() {
        let buffer = DebugLogBuffer(capacity: 10)
        let batch = [DebugLogEntry(date: .distantPast, category: "t", level: .debug, message: "a"),
                     DebugLogEntry(date: .distantPast, category: "t", level: .debug, message: "b")]
        buffer.append(contentsOf: batch)
        XCTAssertEqual(buffer.snapshot().map(\.message), ["a", "b"])
    }

    func testConcurrentAppendsAreSafe() {
        let buffer = DebugLogBuffer(capacity: 10_000)
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "concurrent.buffer.test", attributes: .concurrent)
        for t in 0..<8 {
            queue.async(group: group) {
                for n in 0..<100 { buffer.append(makeLogEntry(t * 100 + n)) }
            }
        }
        group.wait()
        XCTAssertEqual(buffer.count, 800)
    }
}

final class DebugLogFilterTests: XCTestCase {
    func testEmptyFilterPassesAllEntriesNewestFirst() {
        let entries = [makeLogEntry(1, category: "a", level: .info), makeLogEntry(2, category: "b", level: .error)]
        let out = DebugLogFilter().apply(to: entries)
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out.map(\.message), ["m2", "m1"]) // newest first
    }

    func testFilterByCategory() {
        let entries = [
            makeLogEntry(1, category: "extensions", level: .info),
            makeLogEntry(2, category: "ai", level: .info),
            makeLogEntry(3, category: "extensions", level: .error),
        ]
        let out = DebugLogFilter(category: "extensions").apply(to: entries)
        XCTAssertEqual(out.count, 2)
        XCTAssertTrue(out.allSatisfy { $0.category == "extensions" })
    }

    func testFilterByLevel() {
        let entries = [
            makeLogEntry(1, category: "a", level: .info),
            makeLogEntry(2, category: "b", level: .error),
            makeLogEntry(3, category: "c", level: .error),
        ]
        let out = DebugLogFilter(level: .error).apply(to: entries)
        XCTAssertEqual(out.count, 2)
        XCTAssertTrue(out.allSatisfy { $0.level == .error })
    }

    func testNewestFirstOrdering() {
        let entries = [makeLogEntry(1, category: "a", level: .info),
                       makeLogEntry(2, category: "a", level: .info),
                       makeLogEntry(3, category: "a", level: .info)]
        let out = DebugLogFilter().apply(to: entries)
        XCTAssertEqual(out.map(\.message), ["m3", "m2", "m1"])
    }

    func testCountCap() {
        let entries = (1...10).map { makeLogEntry($0, category: "a", level: .info) }
        let out = DebugLogFilter(count: 3).apply(to: entries)
        XCTAssertEqual(out.map(\.message), ["m10", "m9", "m8"])
    }

    func testCountZeroMeansNoCap() {
        let entries = (1...10).map { makeLogEntry($0, category: "a", level: .info) }
        let out = DebugLogFilter(count: 0).apply(to: entries)
        XCTAssertEqual(out.count, 10)
    }
}

final class DebugLogStoreTests: XCTestCase {
    func testStoreCapturesEntriesViaBuffer() {
        let buffer = DebugLogBuffer(capacity: 100)
        let store = DebugLogStore(buffer: buffer)

        buffer.record(date: Date(timeIntervalSince1970: 1), category: "test", level: .notice, message: "m1")
        buffer.record(date: Date(timeIntervalSince1970: 2), category: "test", level: .notice, message: "m2")

        XCTAssertEqual(store.snapshot().map(\.message), ["m1", "m2"])
    }

    func testEntriesMatchingAppliesFilter() {
        let buffer = DebugLogBuffer(capacity: 100)
        let store = DebugLogStore(buffer: buffer)

        buffer.record(date: Date(timeIntervalSince1970: 1), category: "cat1", level: .notice, message: "m1")
        buffer.record(date: Date(timeIntervalSince1970: 2), category: "cat2", level: .error, message: "m2")

        let errorOnly = store.entries(matching: DebugLogFilter(level: .error))
        XCTAssertEqual(errorOnly.map(\.message), ["m2"])

        let cat1Only = store.entries(matching: DebugLogFilter(category: "cat1"))
        XCTAssertEqual(cat1Only.map(\.message), ["m1"])
    }

    func testClearEmptiesBuffer() {
        let buffer = DebugLogBuffer(capacity: 100)
        let store = DebugLogStore(buffer: buffer)

        buffer.record(date: Date(timeIntervalSince1970: 1), category: "test", level: .notice, message: "m1")
        XCTAssertEqual(store.snapshot().count, 1)

        store.clear()
        XCTAssertEqual(store.snapshot().count, 0)
    }
}
