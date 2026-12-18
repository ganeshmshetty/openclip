import Foundation
import OpenSelectionCore
import XCTest

final class TargetAppTests: XCTestCase {
    func testProcessNameUsesExecutableLastPathComponent() {
        let app = TargetApp(
            bundleID: nil,
            name: "Fallback Name",
            pid: 42,
            executablePath: "/usr/local/bin/my-cli-tool"
        )
        XCTAssertEqual(app.processName, "my-cli-tool")
    }

    func testProcessNameFallsBackToNameWhenExecutablePathIsMissingOrEmpty() {
        XCTAssertEqual(TargetApp(name: "Notes").processName, "Notes")
        XCTAssertEqual(TargetApp(name: "Notes", executablePath: "").processName, "Notes")
        XCTAssertNil(TargetApp().processName)
    }

    func testIsSameAppMatchesByBundleID() {
        let lhs = TargetApp(bundleID: "com.apple.Safari", name: "Safari", pid: 100)
        let rhs = TargetApp(bundleID: "com.apple.Safari", name: "Safari", pid: 200)
        let other = TargetApp(bundleID: "com.google.Chrome", name: "Chrome", pid: 100)

        XCTAssertTrue(lhs.isSameApp(as: rhs))
        XCTAssertFalse(lhs.isSameApp(as: other))
    }

    func testIsSameAppFallsBackToExecutablePathForBundlelessProcesses() {
        let lhs = TargetApp(bundleID: nil, executablePath: "/opt/homebrew/bin/nvim")
        let rhs = TargetApp(bundleID: "", executablePath: "/opt/homebrew/bin/nvim")
        let other = TargetApp(bundleID: nil, executablePath: "/usr/bin/vim")

        XCTAssertTrue(lhs.isSameApp(as: rhs))
        XCTAssertFalse(lhs.isSameApp(as: other))
        XCTAssertFalse(TargetApp().isSameApp(as: TargetApp()))
    }

    func testCodableAndHashableRoundTrip() throws {
        let app = TargetApp(
            bundleID: "com.example.App",
            name: "Example",
            pid: 1234,
            executablePath: "/Applications/Example.app/Contents/MacOS/Example"
        )
        let data = try JSONEncoder().encode(app)
        let decoded = try JSONDecoder().decode(TargetApp.self, from: data)
        XCTAssertEqual(decoded, app)
        XCTAssertEqual(Set([app, decoded]).count, 1)
    }
}
