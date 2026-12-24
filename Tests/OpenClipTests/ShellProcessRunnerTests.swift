import XCTest
import Darwin
@testable import Core

private final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    var snapshot: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}

final class ShellProcessRunnerTests: XCTestCase {
    func testCaptureReturnsStdoutStderrAndNonZeroExitWithoutThrowing() {
        let result = ShellProcessRunner.capture(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf 'out'; printf 'err' >&2; exit 42"],
            environment: nil,
            timeout: 2
        ))

        XCTAssertFalse(result.timedOut)
        XCTAssertEqual(result.terminationStatus, 42)
        XCTAssertEqual(result.stdout, "out")
        XCTAssertEqual(result.stderr, "err")
    }

    func testCaptureEnvironmentNilInheritsAndDictionaryReplaces() {
        let key = "OPENCLIP_RUNNER_ENV_TEST"
        setenv(key, "inherited-value", 1)
        defer { unsetenv(key) }

        let inherited = ShellProcessRunner.capture(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf '%s' \"${\(key):-missing}\""],
            environment: nil,
            timeout: 2
        ))
        XCTAssertEqual(inherited.stdout, "inherited-value")

        let replaced = ShellProcessRunner.capture(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf '%s' \"${\(key):-missing}\""],
            environment: [:],
            timeout: 2
        ))
        XCTAssertEqual(replaced.stdout, "missing")

        let explicit = ShellProcessRunner.capture(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf '%s' \"${\(key):-missing}\""],
            environment: [key: "explicit-value"],
            timeout: 2
        ))
        XCTAssertEqual(explicit.stdout, "explicit-value")
    }

    func testCaptureLaunchFailureReturnsErrorWithoutThrowing() {
        let result = ShellProcessRunner.capture(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/nonexistent/openclip-runner-missing"),
            arguments: [],
            environment: nil,
            timeout: 2
        ))

        XCTAssertFalse(result.timedOut)
        XCTAssertEqual(result.terminationStatus, 1)
        XCTAssertTrue(result.stdout.isEmpty)
        XCTAssertFalse(result.stderr.isEmpty)
    }

    func testCaptureTimeoutSharesShortDrainGraceWhenGrandchildHoldsBothPipes() throws {
        let tempDir = try makeTempDir(prefix: "openclip-capture-grace")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let pidFile = tempDir.appendingPathComponent("child.pid")
        defer { killPID(from: pidFile) }

        let script = "trap '' TERM; sleep 10 & echo $! > '\(pidFile.path)'; echo out; echo err >&2; sleep 10"
        let started = Date()
        let result = ShellProcessRunner.capture(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script],
            environment: nil,
            timeout: 0.3
        ))
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertTrue(result.timedOut)
        XCTAssertEqual(result.terminationStatus, 1)
        XCTAssertLessThan(elapsed, 1.5, "timeout drain must share a short grace deadline across stdout and stderr")
    }

    func testCaptureCleanExitSharesDrainGraceWhenGrandchildHoldsBothPipes() throws {
        let tempDir = try makeTempDir(prefix: "openclip-capture-exit-grace")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let pidFile = tempDir.appendingPathComponent("child.pid")
        defer { killPID(from: pidFile) }

        let script = "sleep 6 & echo $! > '\(pidFile.path)'; printf 'parent-out'; printf 'parent-err' >&2"
        let started = Date()
        let result = ShellProcessRunner.capture(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script],
            environment: nil,
            timeout: 5
        ))
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertFalse(result.timedOut)
        XCTAssertEqual(result.terminationStatus, 0)
        XCTAssertEqual(result.stdout, "parent-out")
        XCTAssertEqual(result.stderr, "parent-err")
        XCTAssertLessThan(elapsed, 3.0, "stdout and stderr must share the 2s EOF grace window rather than waiting sequentially")
    }

    func testStreamEmitsLinesAndReturnsNonZeroOutputWithoutThrowing() async throws {
        let collector = LineCollector()
        let script = #"printf 'first\r\n\nRésumé 😀\ntrailing'; printf 'boom' >&2; exit 7"#
        let output = try await ShellProcessRunner.stream(
            ShellProcessRunner.Invocation(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", script],
                environment: nil,
                timeout: 5
            ),
            onStdoutLine: { collector.append($0) }
        )

        XCTAssertEqual(output.terminationStatus, 7)
        XCTAssertEqual(output.stdout, "first\r\n\nRésumé 😀\ntrailing")
        XCTAssertEqual(output.stderr, "boom")
        XCTAssertEqual(collector.snapshot, ["first", "", "Résumé 😀", "trailing"])
    }

    func testStreamCleanExitSharesDrainGraceAndFlushesPartialLineOnce() async throws {
        let tempDir = try makeTempDir(prefix: "openclip-stream-grace")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let pidFile = tempDir.appendingPathComponent("child.pid")
        defer { killPID(from: pidFile) }

        let collector = LineCollector()
        let script = "sleep 6 & echo $! > '\(pidFile.path)'; printf 'line1\\npartial'"
        let started = Date()
        let output = try await ShellProcessRunner.stream(
            ShellProcessRunner.Invocation(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", script],
                environment: nil,
                timeout: 5
            ),
            onStdoutLine: { collector.append($0) }
        )
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(output.terminationStatus, 0)
        XCTAssertEqual(collector.snapshot, ["line1", "partial"])
        XCTAssertLessThan(elapsed, 3.0, "stream drain must share the 2s EOF grace deadline across stdout and stderr")
    }

    func testStreamCancellationTerminatesProcessGroupAndThrows() async throws {
        let tempDir = try makeTempDir(prefix: "openclip-stream-cancel")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let shellPIDFile = tempDir.appendingPathComponent("shell.pid")
        let childPIDFile = tempDir.appendingPathComponent("child.pid")
        defer {
            killPID(from: shellPIDFile)
            killPID(from: childPIDFile)
        }

        let collector = LineCollector()
        let script = "echo $$ > '\(shellPIDFile.path)'; echo started; sleep 10 & echo $! > '\(childPIDFile.path)'; wait; echo never"
        let task = Task {
            try await ShellProcessRunner.stream(
                ShellProcessRunner.Invocation(
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: ["-c", script],
                    environment: nil,
                    timeout: nil
                ),
                onStdoutLine: { collector.append($0) }
            )
        }

        let readyDeadline = Date().addingTimeInterval(2)
        while readPID(from: shellPIDFile) == nil || readPID(from: childPIDFile) == nil || collector.snapshot.isEmpty {
            guard Date() < readyDeadline else {
                task.cancel()
                return XCTFail("child process did not start in time")
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let shellPID = try XCTUnwrap(readPID(from: shellPIDFile))
        let childPID = try XCTUnwrap(readPID(from: childPIDFile))

        let started = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
        XCTAssertEqual(collector.snapshot, ["started"])

        let exitDeadline = Date().addingTimeInterval(1.5)
        while Date() < exitDeadline, isProcessAlive(shellPID) || isProcessAlive(childPID) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(isProcessAlive(shellPID))
        XCTAssertFalse(isProcessAlive(childPID))
    }

    func testStreamCancellationDuringDrainThrowsCancellationError() async throws {
        let tempDir = try makeTempDir(prefix: "openclip-stream-cancel-drain")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let childPIDFile = tempDir.appendingPathComponent("child.pid")
        defer { killPID(from: childPIDFile) }

        let collector = LineCollector()
        let script = "sleep 6 & echo $! > '\(childPIDFile.path)'; echo exited"
        let task = Task {
            try await ShellProcessRunner.stream(
                ShellProcessRunner.Invocation(
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: ["-c", script],
                    environment: nil,
                    timeout: 5
                ),
                onStdoutLine: { collector.append($0) }
            )
        }

        let readyDeadline = Date().addingTimeInterval(2)
        while readPID(from: childPIDFile) == nil || collector.snapshot.isEmpty {
            guard Date() < readyDeadline else {
                task.cancel()
                return XCTFail("child process did not start in time")
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        // Let the shell exit so cancellation happens while finishPipes waits for EOF.
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected CancellationError when cancelled during drain")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }

    func testStreamPreservesReadableStdoutAroundInvalidUTF8Bytes() async throws {
        let collector = LineCollector()
        let output = try await ShellProcessRunner.stream(
            ShellProcessRunner.Invocation(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", #"printf 'caf\351 failed'; exit 2"#],
                environment: nil,
                timeout: 5
            ),
            onStdoutLine: { collector.append($0) }
        )

        XCTAssertEqual(output.terminationStatus, 2)
        XCTAssertTrue(output.stdout.contains("caf"))
        XCTAssertTrue(output.stdout.contains("failed"))
        XCTAssertTrue(output.stdout.contains("\u{FFFD}"))
    }

    func testRunTimeoutThrowsActionTimeoutCodeAndRespectsShortDrainGrace() async throws {
        let tempDir = try makeTempDir(prefix: "openclip-run-timeout")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let pidFile = tempDir.appendingPathComponent("child.pid")
        defer { killPID(from: pidFile) }

        let script = "sleep 10 & echo $! > '\(pidFile.path)'; wait"
        let started = Date()
        do {
            _ = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", script],
                environment: nil,
                timeout: 0.3
            ))
            XCTFail("Expected timeout error")
        } catch {
            let nsError = error as NSError
            XCTAssertEqual(nsError.domain, Constants.actionErrorDomain)
            XCTAssertEqual(nsError.code, Int(Constants.actionErrorCode) + 1)
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(elapsed, 2.0, "run timeout drain must use the short shared grace window")
    }

    func testRunNonZeroExitThrowsWithStderr() async {
        do {
            _ = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "echo 'bad input' >&2; exit 3"],
                environment: nil,
                timeout: 2
            ))
            XCTFail("Expected non-zero exit error")
        } catch {
            let nsError = error as NSError
            XCTAssertEqual(nsError.domain, Constants.actionErrorDomain)
            XCTAssertEqual(nsError.code, 3)
            XCTAssertTrue(nsError.localizedDescription.contains("bad input"))
        }
    }

    func testRunWithThrowsOnNonZeroExitFalseReturnsOutputAndStderr() async throws {
        let output = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf 'partial'; printf 'screencapture: failed\\n' >&2; exit 5"],
            environment: nil,
            timeout: 2,
            throwsOnNonZeroExit: false
        ))

        XCTAssertEqual(output.terminationStatus, 5)
        XCTAssertEqual(output.stdout, "partial")
        XCTAssertEqual(output.stderr.trimmingCharacters(in: .whitespacesAndNewlines), "screencapture: failed")
    }

    @MainActor
    func testRunPreCancelledTaskThrowsWithoutLaunching() async throws {
        let tempDir = try makeTempDir(prefix: "openclip-run-precancel")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let marker = tempDir.appendingPathComponent("ran")

        let task = Task { @MainActor in
            try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "touch '\(marker.path)'"],
                environment: nil,
                timeout: nil,
                throwsOnNonZeroExit: false
            ))
        }
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testRunCancellationTerminatesSubprocessAndThrows() async throws {
        let tempDir = try makeTempDir(prefix: "openclip-run-cancel")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let pidFile = tempDir.appendingPathComponent("proc.pid")
        defer { killPID(from: pidFile) }

        let task = Task {
            try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "echo $$ > '\(pidFile.path)'; exec sleep 10"],
                environment: nil,
                timeout: nil,
                throwsOnNonZeroExit: false
            ))
        }

        let readyDeadline = Date().addingTimeInterval(2)
        while readPID(from: pidFile) == nil {
            guard Date() < readyDeadline else {
                task.cancel()
                return XCTFail("subprocess did not start in time")
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let pid = try XCTUnwrap(readPID(from: pidFile))

        let started = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)

        let exitDeadline = Date().addingTimeInterval(1.5)
        while Date() < exitDeadline, isProcessAlive(pid) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(isProcessAlive(pid))
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func readPID(from url: URL) -> pid_t? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func killPID(from url: URL) {
        if let pid = readPID(from: url), pid > 0 {
            kill(pid, SIGKILL)
        }
    }

    private func isProcessAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno != ESRCH
    }
}
