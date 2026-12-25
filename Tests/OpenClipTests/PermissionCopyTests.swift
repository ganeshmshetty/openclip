import XCTest
import SwiftUI
@testable import OpenClip

final class PermissionCopyTests: XCTestCase {
    func testPrivacyPaneNameFollowsTheOS() {
        if #available(macOS 27.3, *) {
            XCTAssertEqual(PermissionCopy.paneName, "System & App Protection Override")
            XCTAssertEqual(PermissionCopy.accessTitle, "System & App Protection Override")
            XCTAssertEqual(PermissionCopy.accessTitleKey, "System & App Protection Override")
            XCTAssertEqual(PermissionCopy.requiredTitle, "System & App Protection Override Required")
            XCTAssertEqual(PermissionCopy.grantedTitle, "System & App Protection Override Granted")
            XCTAssertTrue(PermissionCopy.usesManualAddSteps)
            XCTAssertEqual(PermissionCopy.grantSteps, "In System Settings, click +, choose OpenClip, and select Override System Protections.")
        } else if #available(macOS 27.0, *) {
            XCTAssertEqual(PermissionCopy.paneName, "Device Control and Data Access")
            XCTAssertEqual(PermissionCopy.accessTitle, "Device Control and Data Access")
            XCTAssertEqual(PermissionCopy.accessTitleKey, "Device Control and Data Access")
            XCTAssertEqual(PermissionCopy.requiredTitle, "Device Control and Data Access Required")
            XCTAssertEqual(PermissionCopy.grantedTitle, "Device Control and Data Access Granted")
            XCTAssertFalse(PermissionCopy.usesManualAddSteps)
            XCTAssertEqual(PermissionCopy.grantSteps, "Flip the switch next to OpenClip to ON in System Settings.")
        } else {
            XCTAssertEqual(PermissionCopy.paneName, "Accessibility")
            XCTAssertEqual(PermissionCopy.accessTitle, "Accessibility Access")
            XCTAssertEqual(PermissionCopy.accessTitleKey, "Accessibility Access")
            XCTAssertEqual(PermissionCopy.requiredTitle, "Accessibility Access Required")
            XCTAssertEqual(PermissionCopy.grantedTitle, "Accessibility Permission Granted")
            XCTAssertFalse(PermissionCopy.usesManualAddSteps)
            XCTAssertEqual(PermissionCopy.grantSteps, "Flip the switch next to OpenClip to ON in System Settings.")
        }
    }
}

@MainActor
final class PermissionManagerTests: XCTestCase {
    private func waitUntil(
        timeoutNanoseconds: UInt64 = 500_000_000,
        _ condition: () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(Double(timeoutNanoseconds) / 1_000_000_000)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    func testStartStopMonitoringReferenceCountsAndStopsPolling() async {
        var axChecks = 0
        let manager = PermissionManager(
            accessibilityProbe: { axChecks += 1; return false },
            screenRecordingProbe: { false },
            pasteboardDeniedProbe: { false },
            pollIntervalNanoseconds: 10_000_000,
            requestTimeout: 1,
            accessibilityPrompt: {},
            screenRecordingRequest: {},
            openSettingsURL: { _ in }
        )
        let initialChecks = axChecks

        manager.startMonitoring()
        manager.startMonitoring()
        XCTAssertEqual(manager.activeMonitorCount, 2)
        XCTAssertNotNil(manager.pollingTask)
        let polled = await waitUntil { axChecks > initialChecks }
        XCTAssertTrue(polled)

        manager.stopMonitoring()
        XCTAssertEqual(manager.activeMonitorCount, 1)
        XCTAssertNotNil(manager.pollingTask)
        manager.stopMonitoring()
        XCTAssertEqual(manager.activeMonitorCount, 0)
        XCTAssertNil(manager.pollingTask)
        manager.stopMonitoring()
        XCTAssertEqual(manager.activeMonitorCount, 0)

        let checksAfterStop = axChecks
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(axChecks, checksAfterStop, "Polling must stop once all monitor references release")
    }

    func testRequestPollingStopsWhenPermissionBecomesGranted() async {
        var granted = false
        var screenChecks = 0
        let manager = PermissionManager(
            accessibilityProbe: { false },
            screenRecordingProbe: { screenChecks += 1; return granted },
            pasteboardDeniedProbe: { false },
            pollIntervalNanoseconds: 10_000_000,
            requestTimeout: 5,
            accessibilityPrompt: {},
            screenRecordingRequest: {},
            openSettingsURL: { _ in }
        )

        manager.monitorForPermissionRequest(.screenRecording, timeout: 5)
        XCTAssertEqual(manager.activeMonitorCount, 0)
        XCTAssertNotNil(manager.pollingTask)
        let polled = await waitUntil { screenChecks > 1 }
        XCTAssertTrue(polled)

        granted = true
        let stopped = await waitUntil { manager.pollingTask == nil }
        XCTAssertTrue(stopped, "Request polling should stop after the permission is granted")
        XCTAssertTrue(manager.isScreenRecordingGranted)

        let checksAfterStop = screenChecks
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(screenChecks, checksAfterStop)
    }

    func testRequestPollingStopsAfterTimeoutWhenPermissionRemainsDenied() async {
        var screenChecks = 0
        let manager = PermissionManager(
            accessibilityProbe: { false },
            screenRecordingProbe: { screenChecks += 1; return false },
            pasteboardDeniedProbe: { false },
            pollIntervalNanoseconds: 10_000_000,
            requestTimeout: 0.06,
            accessibilityPrompt: {},
            screenRecordingRequest: {},
            openSettingsURL: { _ in }
        )

        manager.monitorForPermissionRequest(.screenRecording, timeout: 0.06)
        XCTAssertNotNil(manager.pollingTask)
        let stopped = await waitUntil { manager.pollingTask == nil }
        XCTAssertTrue(stopped, "Request polling must stop after its bounded timeout")
        XCTAssertFalse(manager.isScreenRecordingGranted)

        let checksAfterStop = screenChecks
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(screenChecks, checksAfterStop)
    }

    func testRequestPollingRefreshesStalePublishedGrant() async {
        var granted = true
        let manager = PermissionManager(
            accessibilityProbe: { false },
            screenRecordingProbe: { granted },
            pasteboardDeniedProbe: { false },
            pollIntervalNanoseconds: 10_000_000,
            requestTimeout: 0.06,
            accessibilityPrompt: {},
            screenRecordingRequest: {},
            openSettingsURL: { _ in }
        )
        XCTAssertTrue(manager.isScreenRecordingGranted)
        granted = false
        manager.monitorForPermissionRequest(.screenRecording, timeout: 0.06)
        XCTAssertFalse(manager.isScreenRecordingGranted)
        XCTAssertNotNil(manager.pollingTask)
        let stopped = await waitUntil { manager.pollingTask == nil }
        XCTAssertTrue(stopped)
    }

    func testLastViewClosingDuringPendingRequestKeepsPollingUntilDeadline() async {
        let manager = PermissionManager(
            accessibilityProbe: { false },
            screenRecordingProbe: { false },
            pasteboardDeniedProbe: { false },
            pollIntervalNanoseconds: 10_000_000,
            requestTimeout: 0.12,
            accessibilityPrompt: {},
            screenRecordingRequest: {},
            openSettingsURL: { _ in }
        )
        manager.startMonitoring()
        manager.monitorForPermissionRequest(.screenRecording, timeout: 0.12)
        manager.stopMonitoring()
        XCTAssertEqual(manager.activeMonitorCount, 0)
        XCTAssertNotNil(manager.pollingTask)
        let stopped = await waitUntil { manager.pollingTask == nil }
        XCTAssertTrue(stopped)
    }

    func testRequestExpiryWhileViewRemainsKeepsPollerRunning() async throws {
        let manager = PermissionManager(
            accessibilityProbe: { false },
            screenRecordingProbe: { false },
            pasteboardDeniedProbe: { false },
            pollIntervalNanoseconds: 10_000_000,
            requestTimeout: 0.06,
            accessibilityPrompt: {},
            screenRecordingRequest: {},
            openSettingsURL: { _ in }
        )
        manager.startMonitoring()
        manager.monitorForPermissionRequest(.screenRecording, timeout: 0.06)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertNotNil(manager.pollingTask, "A still-open view keeps the shared poller running")
        manager.stopMonitoring()
        XCTAssertNil(manager.pollingTask)
    }

    func testAnotherRequestRestartsPollingAfterTimeout() async {
        let manager = PermissionManager(
            accessibilityProbe: { false },
            screenRecordingProbe: { false },
            pasteboardDeniedProbe: { false },
            pollIntervalNanoseconds: 10_000_000,
            requestTimeout: 0.06,
            accessibilityPrompt: {},
            screenRecordingRequest: {},
            openSettingsURL: { _ in }
        )
        manager.monitorForPermissionRequest(.screenRecording, timeout: 0.06)
        let firstStopped = await waitUntil { manager.pollingTask == nil }
        XCTAssertTrue(firstStopped)
        manager.monitorForPermissionRequest(.accessibility, timeout: 0.06)
        XCTAssertNotNil(manager.pollingTask)
        let secondStopped = await waitUntil { manager.pollingTask == nil }
        XCTAssertTrue(secondStopped)
    }

    func testScreenRecordingRequestPollingIsBoundedWhenDenied() async {
        var screenChecks = 0
        var requestCalls = 0
        var openedURLs: [URL] = []
        let manager = PermissionManager(
            accessibilityProbe: { false },
            screenRecordingProbe: { screenChecks += 1; return false },
            pasteboardDeniedProbe: { false },
            pollIntervalNanoseconds: 10_000_000,
            requestTimeout: 0.06,
            accessibilityPrompt: {},
            screenRecordingRequest: { requestCalls += 1 },
            openSettingsURL: { openedURLs.append($0) }
        )

        manager.requestScreenRecordingPermission()
        XCTAssertEqual(manager.activeMonitorCount, 0)
        XCTAssertNotNil(manager.pollingTask)

        let completed = await waitUntil {
            requestCalls == 1 && openedURLs.count == 1 && manager.pollingTask == nil
        }
        XCTAssertTrue(completed)
        XCTAssertFalse(manager.isScreenRecordingGranted)
        let checksAfterStop = screenChecks
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(screenChecks, checksAfterStop)
    }

    func testAccessibilityGrantScopeTransitionsNoneScopedFull() {
        var trusted = false
        var allApps = false
        let manager = PermissionManager(
            accessibilityProbe: { trusted },
            accessibilityAllAppsProbe: { allApps },
            screenRecordingProbe: { false },
            pasteboardDeniedProbe: { false },
            pollIntervalNanoseconds: 10_000_000,
            requestTimeout: 1,
            accessibilityPrompt: {},
            screenRecordingRequest: {},
            openSettingsURL: { _ in }
        )

        XCTAssertFalse(manager.isAccessibilityGranted)
        XCTAssertFalse(manager.isAccessibilityScopedOnly)
        XCTAssertEqual(manager.accessibilityGrantScope, .none)

        trusted = true
        allApps = false
        manager.checkStatus()
        XCTAssertTrue(manager.isAccessibilityGranted)
        XCTAssertTrue(manager.isAccessibilityScopedOnly)
        XCTAssertEqual(manager.accessibilityGrantScope, .scoped)

        allApps = true
        manager.checkStatus()
        XCTAssertTrue(manager.isAccessibilityGranted)
        XCTAssertFalse(manager.isAccessibilityScopedOnly)
        XCTAssertEqual(manager.accessibilityGrantScope, .full)

        trusted = false
        manager.checkStatus()
        XCTAssertFalse(manager.isAccessibilityGranted)
        XCTAssertFalse(manager.isAccessibilityScopedOnly)
        XCTAssertEqual(manager.accessibilityGrantScope, .none)
    }

    func testAccessibilityRequestPollingContinuesWhileScopedUntilFull() async {
        let trusted = true
        var allApps = false
        var allAppsChecks = 0
        let manager = PermissionManager(
            accessibilityProbe: { trusted },
            accessibilityAllAppsProbe: { allAppsChecks += 1; return allApps },
            screenRecordingProbe: { false },
            pasteboardDeniedProbe: { false },
            pollIntervalNanoseconds: 10_000_000,
            requestTimeout: 5,
            accessibilityPrompt: {},
            screenRecordingRequest: {},
            openSettingsURL: { _ in }
        )

        XCTAssertTrue(manager.isAccessibilityScopedOnly)
        manager.monitorForPermissionRequest(.accessibility, timeout: 5)
        XCTAssertNotNil(manager.pollingTask, "Polling must continue while access is scoped-only")

        let polled = await waitUntil { allAppsChecks > 2 }
        XCTAssertTrue(polled)

        allApps = true
        let stopped = await waitUntil { manager.pollingTask == nil }
        XCTAssertTrue(stopped, "Polling should stop once full all-apps access is granted")
        XCTAssertEqual(manager.accessibilityGrantScope, .full)
        XCTAssertFalse(manager.isAccessibilityScopedOnly)
    }

    func testRequestAccessibilityPermissionUsesInjectedPromptAndSettingsOpener() {
        var promptCalls = 0
        var settingsCalls = 0
        let manager = PermissionManager(
            accessibilityProbe: { false },
            accessibilityAllAppsProbe: { false },
            screenRecordingProbe: { false },
            pasteboardDeniedProbe: { false },
            pollIntervalNanoseconds: 50_000_000,
            requestTimeout: 0,
            accessibilityPrompt: { promptCalls += 1 },
            screenRecordingRequest: {},
            openSettingsURL: { _ in XCTFail("Accessibility request must use openAccessibilitySettings") },
            openAccessibilitySettings: { settingsCalls += 1 }
        )

        manager.requestAccessibilityPermission()
        XCTAssertEqual(promptCalls, 1)
        XCTAssertEqual(settingsCalls, 1)
        XCTAssertNil(manager.pollingTask)
    }
}
