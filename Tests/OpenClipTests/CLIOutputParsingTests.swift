import XCTest
import Darwin
@testable import OpenClip

private final class StreamingProducerTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func set(_ task: Task<Void, Never>) {
        lock.lock()
        self.task = task
        lock.unlock()
    }

    var value: Task<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        return task
    }
}

final class CLIOutputParsingTests: XCTestCase {
    private func parse(_ line: String, as output: CLIOutputKind) -> String? {
        CLIProvider.parseOutputLine(line, output: output)
    }

    func testPlainTextPreservesBlankLinesBetweenParagraphs() {
        let stdout = ["A", "", "B", "", "", "C"]
        let parsed = stdout.compactMap { parse($0, as: .plainText) }.joined()

        XCTAssertEqual(parsed, "A\n\nB\n\n\nC\n")
        XCTAssertEqual(AIRequestSupport.extractResultText(parsed), "A\n\nB\n\n\nC")
    }

    func testPlainTextPreservesWhitespaceOnlyAndIndentedLines() {
        XCTAssertEqual(parse("", as: .plainText), "\n")
        XCTAssertEqual(parse("   ", as: .plainText), "   \n")
        XCTAssertEqual(parse("\t", as: .plainText), "\t\n")
        XCTAssertEqual(parse("    code();", as: .plainText), "    code();\n")
    }

    func testCodexJSONLStillSkipsBlankAndNonJSONLines() {
        XCTAssertNil(parse("", as: .codexJSONL))
        XCTAssertNil(parse("   \t", as: .codexJSONL))
        XCTAssertNil(parse("Reading config...", as: .codexJSONL))
    }

    func testCodexJSONLExtractsTextAndDeltas() {
        XCTAssertEqual(parse(#"{"item":{"type":"message","text":"Hello"}}"#, as: .codexJSONL), "Hello")
        XCTAssertEqual(parse(#"{"delta":"wor"}"#, as: .codexJSONL), "wor")
    }

    func testJSONLDecodesMultibyteTextAcrossEveryByteBoundary() {
        let stdout = Data((#"{"delta":"Résumé 中文 😀"}"# + "\r\n" + #"{"delta":"fin"}"#).utf8)

        for split in 1..<stdout.count {
            var buffer = CLIOutputLineBuffer()
            var lines = buffer.append(stdout.prefix(split))
            lines += buffer.append(stdout.suffix(from: split))
            if let tail = buffer.finish() {
                lines.append(tail)
            }

            XCTAssertEqual(lines.compactMap { parse($0, as: .codexJSONL) }, ["Résumé 中文 😀", "fin"], "Split at byte \(split)")
        }
    }

    func testLineBufferEmitsCompleteLinesAndFlushesTailOnce() {
        var buffer = CLIOutputLineBuffer()

        XCTAssertEqual(buffer.append(Data("first\r".utf8)), [])
        XCTAssertEqual(buffer.append(Data("\n\n  second\nthird".utf8)), ["first", "", "  second"])
        XCTAssertEqual(buffer.finish(), "third")
        XCTAssertNil(buffer.finish())
    }

    func testCodexJSONLReportsTurnFailure() {
        XCTAssertEqual(
            parse(#"{"type":"turn.failed","error":{"message":"quota exceeded"}}"#, as: .codexJSONL),
            "\n[Error: quota exceeded]"
        )
    }

    func testReusedDecoderParsesMultipleCodexLines() {
        let decoder = JSONDecoder()
        let lines = [
            #"{"item":{"type":"message","text":"Hello"}}"#,
            #"{"delta":"wor"}"#,
            #"{"type":"turn.failed","error":{"message":"quota exceeded"}}"#
        ]
        XCTAssertEqual(
            lines.map { CLIProvider.parseOutputLine($0, output: .codexJSONL, jsonDecoder: decoder) },
            ["Hello", "wor", "\n[Error: quota exceeded]"]
        )
    }

    func testRunStreamingProcessYieldsCodexLinesAndFinishes() async throws {
        let invocation = CLIProvider.ProcessInvocation(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", #"printf '%s\n' '{"item":{"type":"message","text":"Hello"}}' '{"delta":"wor"}'"#],
            environment: ProcessInfo.processInfo.environment,
            stdinText: nil,
            output: .codexJSONL
        )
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
        var lines: [String] = []
        for try await line in stream {
            lines.append(line)
        }
        XCTAssertEqual(lines, ["Hello", "wor"])
    }

    func testRunStreamingProcessCancellationFinishesPromptly() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-cli-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let shellPIDFile = tempDir.appendingPathComponent("shell.pid")
        let childPIDFile = tempDir.appendingPathComponent("child.pid")
        let script = "echo $$ > '\(shellPIDFile.path)'; echo start; sleep 5 & child=$!; echo $child > '\(childPIDFile.path)'; wait $child; echo never"
        let invocation = CLIProvider.ProcessInvocation(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script],
            environment: ProcessInfo.processInfo.environment,
            stdinText: nil,
            output: .plainText
        )
        let producerBox = StreamingProducerTaskBox()
        let stream = AsyncThrowingStream<String, Error> { continuation in
            let producer = Task {
                do {
                    try await CLIProvider.runStreamingProcess(invocation: invocation, continuation: continuation)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            producerBox.set(producer)
            continuation.onTermination = { _ in producer.cancel() }
        }
        let consumer = Task { () -> [String] in
            var lines: [String] = []
            do {
                for try await line in stream { lines.append(line) }
            } catch {}
            return lines
        }

        let readyDeadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: childPIDFile.path) {
            guard Date() < readyDeadline else {
                XCTFail("child process did not start in time")
                consumer.cancel()
                producerBox.value?.cancel()
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let shellPID = try XCTUnwrap(Self.readPID(from: shellPIDFile))
        let childPID = try XCTUnwrap(Self.readPID(from: childPIDFile))
        try await Task.sleep(nanoseconds: 100_000_000)

        let started = Date()
        consumer.cancel()
        _ = await consumer.value
        let producer = try XCTUnwrap(producerBox.value)
        await producer.value
        XCTAssertLessThan(
            Date().timeIntervalSince(started),
            1.5,
            "cancelling the stream must finish the producer promptly"
        )

        let exitDeadline = Date().addingTimeInterval(1.5)
        while Date() < exitDeadline, Self.isProcessAlive(shellPID) || Self.isProcessAlive(childPID) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(Self.isProcessAlive(shellPID), "the CLI process must exit after cancellation")
        XCTAssertFalse(Self.isProcessAlive(childPID), "the child process must exit after cancellation")
    }

    private static func readPID(from url: URL) -> pid_t? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func isProcessAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno != ESRCH
    }

    func testCaptureCommandFastExitAndTimeout() {
        let fastStarted = Date()
        let fast = CLIProvider.captureCommand(
            executable: "/bin/sh",
            arguments: ["-c", "printf ok"],
            timeout: 2,
            environment: .inherit
        )
        XCTAssertFalse(fast.timedOut)
        XCTAssertEqual(fast.exitCode, 0)
        XCTAssertEqual(fast.stdout, "ok")
        XCTAssertLessThan(Date().timeIntervalSince(fastStarted), 1.0)

        let timeoutStarted = Date()
        let slow = CLIProvider.captureCommand(
            executable: "/bin/sh",
            arguments: ["-c", "sleep 5"],
            timeout: 0.15,
            environment: .inherit
        )
        XCTAssertTrue(slow.timedOut)
        XCTAssertEqual(slow.exitCode, 1)
        XCTAssertLessThan(Date().timeIntervalSince(timeoutStarted), 1.5)
    }
}
