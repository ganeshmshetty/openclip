import XCTest
import Darwin
@testable import OpenClip

final class CLIProviderTests: XCTestCase {
    func testCaptureCommandNormalOutputAndExitCode() {
        let started = Date()
        let result = CLIProvider.captureCommand(
            executable: "/bin/sh",
            arguments: ["-c", "printf 'hello stdout'; printf 'hello stderr' >&2"],
            timeout: 2,
            environment: .inherit
        )
        XCTAssertFalse(result.timedOut)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout, "hello stdout")
        XCTAssertEqual(result.stderr, "hello stderr")
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0)
    }

    func testCaptureCommandTimeoutWithTrappedSIGTERMAndLingeringChildReturnsPromptly() {
        let started = Date()
        let result = CLIProvider.captureCommand(
            executable: "/bin/sh",
            arguments: ["-c", #"trap "" TERM; (sleep 10) & echo started; sleep 10"#],
            timeout: 0.5,
            environment: .inherit
        )
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertTrue(result.timedOut)
        XCTAssertEqual(result.exitCode, 1)
        XCTAssertLessThan(elapsed, 2.5, "timeout must not block on a lingering child holding the pipes open")
    }

    func testCaptureCommandLaunchFailureReturnsCleanly() {
        let started = Date()
        let result = CLIProvider.captureCommand(
            executable: "/nonexistent/openclip-missing-cli",
            arguments: [],
            timeout: 2,
            environment: .inherit
        )
        XCTAssertNotEqual(result.exitCode, 0)
        XCTAssertFalse(result.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0)
    }

    func testRunStreamingProcessFinishesWithinGraceWithBackgroundChildHoldingPipes() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-cli-stream-grace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let childPIDFile = tempDir.appendingPathComponent("child.pid")
        let script = "sleep 6 & child=$!; echo $child > '\(childPIDFile.path)'; printf 'Hello\\nfinal partial'"
        let invocation = CLIProvider.ProcessInvocation(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script],
            environment: ProcessInfo.processInfo.environment,
            stdinText: nil,
            output: .plainText
        )

        let started = Date()
        var lines: [String] = []
        do {
            let stream = AsyncThrowingStream<String, Error> { continuation in
                let producer = Task {
                    do {
                        try await CLIProvider.runStreamingProcess(invocation: invocation, continuation: continuation)
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in producer.cancel() }
            }
            for try await line in stream {
                lines.append(line)
            }
        } catch {
            XCTFail("stream failed: \(error)")
        }
        let elapsed = Date().timeIntervalSince(started)
        if let pidText = try? String(contentsOf: childPIDFile, encoding: .utf8),
           let childPID = pid_t(pidText.trimmingCharacters(in: .whitespacesAndNewlines)) {
            kill(childPID, SIGKILL)
        }

        XCTAssertLessThan(elapsed, 3.0, "stream must stop waiting for EOF after the grace period while a child holds the pipes open")
        XCTAssertEqual(lines, ["Hello\n", "final partial\n"])
    }
}
