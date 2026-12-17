import XCTest
import AppKit
import ApplicationServices
import os
@testable import OpenClip

@MainActor
final class ElectronAccessibilityEnablerTests: XCTestCase {
    private final class StubApp: NSRunningApplication {
        private let pid: pid_t
        private let bundleID: String
        private let launchedAt: Date?
        init(pid: pid_t, bundleID: String = "com.example.electron", launchDate: Date? = nil) {
            self.pid = pid
            self.bundleID = bundleID
            self.launchedAt = launchDate
            super.init()
        }
        override var bundleIdentifier: String? { bundleID }
        override var launchDate: Date? { launchedAt }
        override var processIdentifier: pid_t { pid }
    }

    private final class CallLog: Sendable {
        private let calls = OSAllocatedUnfairLock<[pid_t]>(initialState: [])
        var pids: [pid_t] { calls.withLock { $0 } }

        func record(_ pid: pid_t) -> AXError {
            calls.withLock { $0.append(pid) }
            return .success
        }

        func failOnce(_ pid: pid_t) -> AXError {
            calls.withLock {
                $0.append(pid)
                return $0.count == 1 ? .cannotComplete : .success
            }
        }
    }

    func testDetectsElectronFrameworkInBundle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let electron = root.appendingPathComponent("Electron.app")
        let native = root.appendingPathComponent("Native.app")
        try FileManager.default.createDirectory(
            at: electron.appendingPathComponent("Contents/Frameworks/Electron Framework.framework"),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: native.appendingPathComponent("Contents/Frameworks/Sparkle.framework"),
            withIntermediateDirectories: true)

        XCTAssertTrue(ElectronAccessibilityEnabler.isElectronApp(bundleURL: electron))
        XCTAssertFalse(ElectronAccessibilityEnabler.isElectronApp(bundleURL: native))
        XCTAssertFalse(ElectronAccessibilityEnabler.isElectronApp(bundleURL: nil))
    }

    /// Forks can rename the Electron framework (the Codex app ships "Codex Framework.framework").
    /// The shipped app source under Resources identifies them without a bundle-ID allowlist.
    func testDetectsRenamedElectronFrameworkByResources() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let renamed = root.appendingPathComponent("Codex.app")
        let unpacked = root.appendingPathComponent("Unpacked.app")
        try FileManager.default.createDirectory(
            at: renamed.appendingPathComponent("Contents/Frameworks/Codex Framework.framework"),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: renamed.appendingPathComponent("Contents/Resources"),
            withIntermediateDirectories: true)
        try Data().write(to: renamed.appendingPathComponent("Contents/Resources/app.asar"))
        try FileManager.default.createDirectory(
            at: unpacked.appendingPathComponent("Contents/Resources/app"),
            withIntermediateDirectories: true)

        XCTAssertTrue(ElectronAccessibilityEnabler.isElectronApp(bundleURL: renamed))
        XCTAssertTrue(ElectronAccessibilityEnabler.isElectronApp(bundleURL: unpacked))
    }

    func testSetsManualAccessibilityOncePerElectronProcess() async {
        let sets = CallLog()
        let reads = CallLog()
        let enabler = ElectronAccessibilityEnabler(isElectron: { _ in true }, setter: sets.record, roleReader: reads.record)
        let app = StubApp(pid: 4242)
        let first = enabler.enableIfNeeded(for: app)
        XCTAssertNil(enabler.enableIfNeeded(for: app))
        await first?.value
        XCTAssertNil(enabler.enableIfNeeded(for: app))

        XCTAssertEqual(sets.pids, [4242])
        XCTAssertEqual(reads.pids, [])
    }

    func testReadsChromeRoleOncePerLaunchEvenWhenPIDIsReused() async {
        let sets = CallLog()
        let reads = CallLog()
        let enabler = ElectronAccessibilityEnabler(isElectron: { _ in
            XCTFail("Chrome should bypass Electron bundle detection")
            return false
        }, setter: sets.record, roleReader: reads.record)
        let launch = Date(timeIntervalSince1970: 100)
        let app = StubApp(pid: 4242, bundleID: "com.google.Chrome", launchDate: launch)
        let first = enabler.enableIfNeeded(for: app)
        XCTAssertNil(enabler.enableIfNeeded(for: app))
        await first?.value
        XCTAssertNil(enabler.enableIfNeeded(for: app))
        XCTAssertEqual(reads.pids, [4242])

        let relaunched = StubApp(pid: 4242, bundleID: "com.google.Chrome", launchDate: launch.addingTimeInterval(1))
        await enabler.enableIfNeeded(for: relaunched)?.value
        XCTAssertEqual(reads.pids, [4242, 4242])
        XCTAssertEqual(sets.pids, [])
    }

    func testReadsChromeReleaseChannelRolesButSkipsHelpers() async {
        let sets = CallLog()
        let reads = CallLog()
        let enabler = ElectronAccessibilityEnabler(isElectron: { _ in false }, setter: sets.record, roleReader: reads.record)
        for (index, channel) in ["beta", "dev", "canary", "helper", "beta.helper"].enumerated() {
            let app = StubApp(pid: pid_t(3200 + index), bundleID: "com.google.Chrome.\(channel)")
            await enabler.enableIfNeeded(for: app)?.value
        }
        XCTAssertEqual(reads.pids, [3200, 3201, 3202])
        XCTAssertEqual(sets.pids, [])
    }

    func testFailedChromeRoleReadIsRetriedOnNextRequest() async {
        let sets = CallLog()
        let reads = CallLog()
        let enabler = ElectronAccessibilityEnabler(isElectron: { _ in false }, setter: sets.record, roleReader: reads.failOnce)
        let app = StubApp(pid: 5151, bundleID: "com.google.Chrome")
        await enabler.enableIfNeeded(for: app)?.value
        await enabler.enableIfNeeded(for: app)?.value
        XCTAssertNil(enabler.enableIfNeeded(for: app))
        XCTAssertEqual(reads.pids, [5151, 5151])
        XCTAssertEqual(sets.pids, [])
    }

    func testSkipsNonElectronAndOwnProcess() async {
        let sets = CallLog()
        let reads = CallLog()
        var checked: [pid_t] = []
        let enabler = ElectronAccessibilityEnabler(isElectron: { app in
            checked.append(app.processIdentifier)
            return false
        }, setter: sets.record, roleReader: reads.record)
        let safari = StubApp(pid: 777, bundleID: "com.apple.Safari")
        await enabler.enableIfNeeded(for: safari)?.value
        await enabler.enableIfNeeded(for: safari)?.value
        await enabler.enableIfNeeded(for: StubApp(pid: 778, bundleID: "com.apple.TextEdit"))?.value
        await enabler.enableIfNeeded(for: StubApp(pid: ProcessInfo.processInfo.processIdentifier))?.value
        await enabler.enableIfNeeded(for: nil)?.value

        XCTAssertEqual(sets.pids, [])
        XCTAssertEqual(reads.pids, [])
        XCTAssertEqual(checked, [777, 778], "the bundle check runs once per process and never for OpenClip itself")
    }

    func testFailedSetIsRetriedOnNextRequest() async {
        let sets = CallLog()
        let enabler = ElectronAccessibilityEnabler(isElectron: { _ in true }, setter: sets.failOnce)
        let app = StubApp(pid: 5151)
        await enabler.enableIfNeeded(for: app)?.value
        await enabler.enableIfNeeded(for: app)?.value
        XCTAssertNil(enabler.enableIfNeeded(for: app))
        XCTAssertEqual(sets.pids, [5151, 5151])
    }
}
