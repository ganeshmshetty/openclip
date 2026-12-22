import CoreGraphics
import os
import XCTest
@testable import OpenClip

final class VisionTextRecognizerTests: XCTestCase {
    private final class RecognitionProbe: @unchecked Sendable {
        struct State {
            var calls = 0
            var warmUpStarted = false
            var warmUpCancelled = false
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        var calls: Int { state.withLock { $0.calls } }
        var warmUpStarted: Bool { state.withLock { $0.warmUpStarted } }
        var warmUpCancelled: Bool { state.withLock { $0.warmUpCancelled } }

        func beginCall() -> Int {
            state.withLock { state in
                state.calls += 1
                if state.calls == 1 { state.warmUpStarted = true }
                return state.calls
            }
        }

        func markWarmUpCancelled() {
            state.withLock { $0.warmUpCancelled = true }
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
                    probe.markWarmUpCancelled()
                    throw error
                }
                return "warm-up"
            }
            return "real"
        })

        recognizer.warmUpIfStale()
        await waitUntil { probe.warmUpStarted }
        XCTAssertTrue(probe.warmUpStarted)
        XCTAssertTrue(recognizer.isWarmUpRunning)
        XCTAssertTrue(recognizer.hasActiveWarmUp)

        let text = try await recognizer.recognize(image)
        XCTAssertEqual(text, "real")
        await waitUntil { probe.warmUpCancelled }

        XCTAssertTrue(probe.warmUpCancelled)
        XCTAssertEqual(probe.calls, 2)
        XCTAssertNotNil(recognizer.lastWarmUpDate)
        XCTAssertFalse(recognizer.isWarmUpRunning)
        XCTAssertFalse(recognizer.hasActiveWarmUp)
    }

    func testCancelWarmUpResetsStateWithoutRecordingLastWarmUp() async throws {
        let image = try testImage()
        let probe = RecognitionProbe()
        let recognizer = VisionTextRecognizer(warmUpImage: image, recognize: { _ in
            _ = probe.beginCall()
            do {
                try await Task.sleep(nanoseconds: 60_000_000_000)
            } catch {
                probe.markWarmUpCancelled()
                throw error
            }
            return "warm-up"
        })

        recognizer.warmUpIfStale()
        await waitUntil { probe.warmUpStarted }
        XCTAssertTrue(probe.warmUpStarted)

        recognizer.cancelWarmUp()
        await waitUntil { probe.warmUpCancelled }

        XCTAssertTrue(probe.warmUpCancelled)
        XCTAssertNil(recognizer.lastWarmUpDate)
        XCTAssertFalse(recognizer.isWarmUpRunning)
        XCTAssertFalse(recognizer.hasActiveWarmUp)
    }
}
