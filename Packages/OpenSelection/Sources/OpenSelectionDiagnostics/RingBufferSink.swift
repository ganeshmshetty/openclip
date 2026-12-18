// RingBufferSink.swift
// OpenSelectionDiagnostics
//
// Bounded in-memory diagnostic sink for host "Export Diagnostics" actions and tests.
internal import Foundation
public import OpenSelection
internal import os

/// Thread-safe bounded ring buffer storing recent `DiagnosticEvent`s in memory.
public final class RingBufferSink: DiagnosticSink, Sendable {
    private struct State: Sendable {
        var buffer: [DiagnosticEvent] = []
        var writeIndex: Int = 0
        var droppedCount: UInt64 = 0
    }

    public let capacity: Int
    public let minimumLevel: LogLevel
    private let state: OSAllocatedUnfairLock<State>

    public init(capacity: Int = 256, minimumLevel: LogLevel = .debug) {
        self.capacity = max(0, capacity)
        self.minimumLevel = minimumLevel
        var initialState = State()
        if self.capacity > 0 {
            initialState.buffer.reserveCapacity(self.capacity)
        }
        self.state = OSAllocatedUnfairLock(initialState: initialState)
    }

    public func record(_ event: DiagnosticEvent) {
        guard event.level >= minimumLevel else { return }
        state.withLock { s in
            guard capacity > 0 else {
                s.droppedCount += 1
                return
            }
            if s.buffer.count < capacity {
                s.buffer.append(event)
            } else {
                s.buffer[s.writeIndex] = event
                s.writeIndex = (s.writeIndex + 1) % capacity
                s.droppedCount += 1
            }
        }
    }

    /// Returns buffered events in chronological order (oldest first).
    public func snapshot() -> [DiagnosticEvent] {
        state.withLock { s in
            guard s.buffer.count == capacity, capacity > 0 else {
                return s.buffer
            }
            if s.writeIndex == 0 {
                return s.buffer
            }
            return Array(s.buffer[s.writeIndex...]) + Array(s.buffer[..<s.writeIndex])
        }
    }

    /// Total number of events dropped due to buffer capacity overflow.
    public var droppedEventCount: UInt64 {
        state.withLock { $0.droppedCount }
    }

    /// Removes all buffered events and resets the dropped counter.
    public func clear() {
        state.withLock { s in
            s.buffer.removeAll(keepingCapacity: true)
            s.writeIndex = 0
            s.droppedCount = 0
        }
    }
}
