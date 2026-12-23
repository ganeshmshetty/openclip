import AppKit
import ApplicationServices
import os
import XCTest
@testable import OpenSelection
@testable import OpenSelectionCore

@MainActor
final class ElectronAccessibilityEnablerTests: XCTestCase {
    private final class StubApp: NSRunningApplication, @unchecked Sendable {
        private let pid: pid_t
        private let url: URL?
        init(pid: pid_t, bundleURL: URL? = nil) {
            self.pid = pid
            self.url = bundleURL
            super.init()
        }
        override var bundleIdentifier: String? { "com.example.electron" }
        override var processIdentifier: pid_t { pid }
        override var bundleURL: URL? { url }
    }

    private final class SetterLog: @unchecked Sendable {
        let calls = OSAllocatedUnfairLock<[(pid_t, ElectronAccessibilityEnabler.ActivationTarget)]>(initialState: [])
        var count: Int { calls.withLock { $0.count } }
        var pids: [pid_t] { calls.withLock { $0.map(\.0) } }
        var targets: [ElectronAccessibilityEnabler.ActivationTarget] { calls.withLock { $0.map(\.1) } }
    }

    private final class CheckLog: @unchecked Sendable {
        let urls = OSAllocatedUnfairLock<[URL?]>(initialState: [])
        let onMainThread = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        var count: Int { urls.withLock { $0.count } }
    }

    private func waitForCalls(_ log: SetterLog, count: Int) async {
        for _ in 0..<200 where log.count < count {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private func waitForChecks(_ log: CheckLog, count: Int) async {
        for _ in 0..<200 where log.count < count {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func testDetectsElectronFrameworkAndResources() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let electron = root.appendingPathComponent("Electron.app")
        let native = root.appendingPathComponent("Native.app")
        let unpacked = root.appendingPathComponent("Unpacked.app")
        let bareAppDirectory = root.appendingPathComponent("BareAppDirectory.app")
        let asarIntegrity = root.appendingPathComponent("Discord.app")
        try FileManager.default.createDirectory(
            at: electron.appendingPathComponent("Contents/Frameworks/Electron Framework.framework"),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: native.appendingPathComponent("Contents/Frameworks/Sparkle.framework"),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: unpacked.appendingPathComponent("Contents/Resources/app"),
            withIntermediateDirectories: true)
        try Data().write(to: unpacked.appendingPathComponent("Contents/Resources/app/package.json"))
        try FileManager.default.createDirectory(
            at: bareAppDirectory.appendingPathComponent("Contents/Resources/app"),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: asarIntegrity.appendingPathComponent("Contents"),
            withIntermediateDirectories: true)
        try PropertyListSerialization.data(
            fromPropertyList: ["ElectronAsarIntegrity": ["Resources/default_app.asar": [:]]],
            format: .xml,
            options: 0
        ).write(to: asarIntegrity.appendingPathComponent("Contents/Info.plist"))

        XCTAssertEqual(ElectronAccessibilityEnabler.activationTarget(bundleURL: electron), .manual)
        XCTAssertNil(ElectronAccessibilityEnabler.activationTarget(bundleURL: native))
        XCTAssertEqual(ElectronAccessibilityEnabler.activationTarget(bundleURL: unpacked), .manual)
        XCTAssertNil(ElectronAccessibilityEnabler.activationTarget(bundleURL: bareAppDirectory))
        XCTAssertEqual(ElectronAccessibilityEnabler.activationTarget(bundleURL: asarIntegrity), .manual)
        XCTAssertNil(ElectronAccessibilityEnabler.activationTarget(bundleURL: nil))
    }

    func testDetectsRenamedElectronFrameworkByResources() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let renamed = root.appendingPathComponent("Codex.app")
        try FileManager.default.createDirectory(
            at: renamed.appendingPathComponent("Contents/Frameworks/Codex Framework.framework"),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: renamed.appendingPathComponent("Contents/Resources"),
            withIntermediateDirectories: true)
        try Data().write(to: renamed.appendingPathComponent("Contents/Resources/app.asar"))

        XCTAssertEqual(ElectronAccessibilityEnabler.activationTarget(bundleURL: renamed), .manual)
    }

    func testChromiumBrowsersUseEnhancedUserInterfaceInsteadOfManualAccessibility() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let phi = root.appendingPathComponent("Phi.app")
        try FileManager.default.createDirectory(
            at: phi.appendingPathComponent("Contents/Frameworks/Phi Framework.framework/Versions/158.0.8127.136"),
            withIntermediateDirectories: true)

        XCTAssertEqual(ElectronAccessibilityEnabler.activationTarget(bundleURL: phi), .enhanced)
    }

    func testSetsTargetOncePerProcess() async {
        let log = SetterLog()
        let enabler = ElectronAccessibilityEnabler(targetResolver: { _ in .manual }, setter: { pid, target in
            log.calls.withLock { $0.append((pid, target)) }
            return .success
        })
        let app = StubApp(pid: 4242)
        enabler.enableIfNeeded(for: app)
        enabler.enableIfNeeded(for: app)
        await waitForCalls(log, count: 1)
        enabler.enableIfNeeded(for: app)
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(log.pids, [4242], "activation and every mouse-down must not re-send the AX set")
        XCTAssertEqual(log.targets, [.manual])
    }

    func testSkipsUnknownAndOwnProcess() async {
        let log = SetterLog()
        let checks = CheckLog()
        let bundleURL = URL(fileURLWithPath: "/Applications/Test.app")
        let enabler = ElectronAccessibilityEnabler(targetResolver: { url in
            checks.urls.withLock { $0.append(url) }
            checks.onMainThread.withLock { $0.append(Thread.isMainThread) }
            return nil
        }, setter: { pid, target in
            log.calls.withLock { $0.append((pid, target)) }
            return .success
        })
        enabler.enableIfNeeded(for: StubApp(pid: 777, bundleURL: bundleURL))
        enabler.enableIfNeeded(for: StubApp(pid: 777, bundleURL: bundleURL))
        enabler.enableIfNeeded(for: StubApp(pid: ProcessInfo.processInfo.processIdentifier, bundleURL: bundleURL))
        enabler.enableIfNeeded(for: nil)
        await waitForChecks(checks, count: 1)
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(log.count, 0)
        XCTAssertEqual(checks.urls.withLock { $0 }, [bundleURL], "the bundle check runs once per process and never for the host process itself")
        XCTAssertEqual(checks.onMainThread.withLock { $0 }, [false], "filesystem checks run off the main actor")
    }

    func testCachesTargetResultByBundleURL() async {
        let log = SetterLog()
        let checks = CheckLog()
        let bundleURL = URL(fileURLWithPath: "/Applications/Cached.app")
        let enabler = ElectronAccessibilityEnabler(targetResolver: { url in
            checks.urls.withLock { $0.append(url) }
            return .manual
        }, setter: { pid, target in
            log.calls.withLock { $0.append((pid, target)) }
            return .success
        })
        enabler.enableIfNeeded(for: StubApp(pid: 1001, bundleURL: bundleURL))
        await waitForCalls(log, count: 1)
        enabler.enableIfNeeded(for: StubApp(pid: 1002, bundleURL: bundleURL))
        await waitForCalls(log, count: 2)
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(checks.urls.withLock { $0 }, [bundleURL], "restarted apps with the same bundle URL reuse the cached check")
        XCTAssertEqual(log.pids, [1001, 1002])
    }

    func testRetriesTransientFailureButNotUnsupportedAttribute() async {
        let log = SetterLog()
        let enabler = ElectronAccessibilityEnabler(targetResolver: { _ in .manual }, setter: { pid, target in
            let attempt = log.calls.withLock { calls -> Int in
                calls.append((pid, target))
                return calls.count
            }
            return attempt == 1 ? .cannotComplete : .success
        })
        let app = StubApp(pid: 5151)
        enabler.enableIfNeeded(for: app)
        await waitForCalls(log, count: 1)
        try? await Task.sleep(nanoseconds: 50_000_000)
        enabler.enableIfNeeded(for: app)
        await waitForCalls(log, count: 2)
        enabler.enableIfNeeded(for: app)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(log.count, 2)

        let unsupportedLog = SetterLog()
        let unsupported = ElectronAccessibilityEnabler(targetResolver: { _ in .enhanced }, setter: { pid, target in
            unsupportedLog.calls.withLock { $0.append((pid, target)) }
            return .attributeUnsupported
        })
        let unsupportedApp = StubApp(pid: 6161)
        unsupported.enableIfNeeded(for: unsupportedApp)
        await waitForCalls(unsupportedLog, count: 1)
        try? await Task.sleep(nanoseconds: 50_000_000)
        unsupported.enableIfNeeded(for: unsupportedApp)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(unsupportedLog.count, 1, "unsupported attributes must not be retried on every gesture")
    }
}
