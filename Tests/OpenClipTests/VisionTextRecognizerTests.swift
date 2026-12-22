import CoreGraphics
import os
import XCTest
@testable import OpenClip

final class VisionTextRecognizerTests: XCTestCase {
    private final class RecognitionProbe: @unchecked Sendable {
        struct State {
            var calls = 0
            var firstStarted = false
            var secondStarted = false
            var firstCancelled = false
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        var calls: Int { state.withLock { $0.calls } }
        var firstStarted: Bool { state.withLock { $0.firstStarted } }
        var secondStarted: Bool { state.withLock { $0.secondStarted } }
        var firstCancelled: Bool { state.withLock { $0.firstCancelled } }

        func beginCall() -> Int {
            state.withLock { state in
                state.calls += 1
                if state.calls == 1 { state.firstStarted = true }
                if state.calls == 2 { state.secondStarted = true }
                return state.calls
            }
        }

        func markFirstCancelled() {
            state.withLock { $0.firstCancelled = true }
        }
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        private var opened = false

        func wait() async {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock {
                    if opened { return true }
                    self.continuation = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }

        func open() {
            let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
                opened = true
                let continuation = self.continuation
                self.continuation = nil
                return continuation
            }
            continuation?.resume()
        }
    }

    private func testImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 8,
            height: 8,
            bitsPerComponent: 8,
            bytesPerRow: 8 * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try XCTUnwrap(context.makeImage())
    }

    private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func testRealRecognitionUpdatesLastWarmUp() async throws {
        let image = try testImage()
        let recognizer = VisionTextRecognizer(warmUpImage: image, recognize: { _ in "recognized" })
        XCTAssertNil(recognizer.lastWarmUpDate)

        let text = try await recognizer.recognize(image)

        XCTAssertEqual(text, "recognized")
        let lastWarmUp = try XCTUnwrap(recognizer.lastWarmUpDate)
        XCTAssertLessThan(abs(lastWarmUp.timeIntervalSinceNow), 2)
        XCTAssertFalse(recognizer.isWarmUpRunning)
        XCTAssertFalse(recognizer.hasActiveWarmUp)
        XCTAssertFalse(recognizer.isRecognizing)
    }

    func testRealRecognitionCancelsInFlightWarmUp() async throws {
        let image = try testImage()
        let probe = RecognitionProbe()
        let recognizer = VisionTextRecognizer(warmUpImage: image, recognize: { _ in
            let call = probe.beginCall()
            if call == 1 {
                do {
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                } catch {
                    probe.markFirstCancelled()
                    throw error
                }
                return "warm-up"
            }
            return "real"
        })

        recognizer.warmUpIfStale()
        await waitUntil { probe.firstStarted }
        XCTAssertTrue(probe.firstStarted)
        XCTAssertTrue(recognizer.isWarmUpRunning)
        XCTAssertTrue(recognizer.hasActiveWarmUp)

        let text = try await recognizer.recognize(image)
        XCTAssertEqual(text, "real")
        await waitUntil { probe.firstCancelled }

        XCTAssertTrue(probe.firstCancelled)
        XCTAssertEqual(probe.calls, 2)
        XCTAssertNotNil(recognizer.lastWarmUpDate)
        XCTAssertFalse(recognizer.isWarmUpRunning)
        XCTAssertFalse(recognizer.hasActiveWarmUp)
    }

    func testWarmUpIsSkippedWhileRealRecognitionIsActive() async throws {
        let image = try testImage()
        let probe = RecognitionProbe()
        let gate = Gate()
        let recognizer = VisionTextRecognizer(warmUpImage: image, recognize: { _ in
            let call = probe.beginCall()
            if call == 1 {
                await gate.wait()
                return "real"
            }
            return "warm-up"
        })

        let recognition = Task { try await recognizer.recognize(image) }
        await waitUntil { probe.firstStarted }
        XCTAssertTrue(recognizer.isRecognizing)

        recognizer.warmUpIfStale()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(probe.calls, 1)
        XCTAssertFalse(recognizer.isWarmUpRunning)
        XCTAssertFalse(recognizer.hasActiveWarmUp)

        gate.open()
        let text = try await recognition.value
        XCTAssertEqual(text, "real")
        XCTAssertFalse(recognizer.isRecognizing)
        XCTAssertNotNil(recognizer.lastWarmUpDate)
    }

    func testCancelWarmUpResetsStateWithoutRecordingLastWarmUp() async throws {
        let image = try testImage()
        let probe = RecognitionProbe()
        let recognizer = VisionTextRecognizer(warmUpImage: image, recognize: { _ in
            _ = probe.beginCall()
            do {
                try await Task.sleep(nanoseconds: 60_000_000_000)
            } catch {
                probe.markFirstCancelled()
                throw error
            }
            return "warm-up"
        })

        recognizer.warmUpIfStale()
        await waitUntil { probe.firstStarted }
        XCTAssertTrue(probe.firstStarted)

        recognizer.cancelWarmUp()
        await waitUntil { probe.firstCancelled }

        XCTAssertTrue(probe.firstCancelled)
        XCTAssertNil(recognizer.lastWarmUpDate)
        XCTAssertFalse(recognizer.isWarmUpRunning)
        XCTAssertFalse(recognizer.hasActiveWarmUp)
    }

    func testStaleWarmUpCompletionDoesNotClearNewerWarmUp() async throws {
        let image = try testImage()
        let probe = RecognitionProbe()
        let firstGate = Gate()
        let secondGate = Gate()
        let recognizer = VisionTextRecognizer(warmUpImage: image, recognize: { _ in
            let call = probe.beginCall()
            if call == 1 {
                do {
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                } catch {
                    probe.markFirstCancelled()
                    await firstGate.wait()
                    throw error
                }
                return "first"
            }
            await secondGate.wait()
            return "second"
        })

        recognizer.warmUpIfStale()
        await waitUntil { probe.firstStarted }
        recognizer.cancelWarmUp()
        await waitUntil { probe.firstCancelled }

        recognizer.warmUpIfStale()
        await waitUntil { probe.secondStarted }
        XCTAssertTrue(probe.secondStarted)
        XCTAssertTrue(recognizer.isWarmUpRunning)
        XCTAssertTrue(recognizer.hasActiveWarmUp)

        firstGate.open()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(recognizer.isWarmUpRunning)
        XCTAssertTrue(recognizer.hasActiveWarmUp)
        XCTAssertNil(recognizer.lastWarmUpDate)

        secondGate.open()
        await waitUntil { recognizer.lastWarmUpDate != nil && !recognizer.isWarmUpRunning }
        XCTAssertNotNil(recognizer.lastWarmUpDate)
        XCTAssertFalse(recognizer.isWarmUpRunning)
        XCTAssertFalse(recognizer.hasActiveWarmUp)
    }
}
