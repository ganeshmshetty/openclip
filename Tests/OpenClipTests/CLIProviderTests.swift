import XCTest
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
}
