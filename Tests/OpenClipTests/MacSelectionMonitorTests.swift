import AppKit
import OpenSelection
import os
import XCTest
@testable import Core
@testable import OpenClip

@MainActor
final class MacSelectionMonitorTests: XCTestCase {

    override func setUp() {
        super.setUp()
        TestIsolation.reset()
    }

    override func tearDown() {
        TestIsolation.reset()
        super.tearDown()
    }

    private func makeMonitor(settingsStore: SettingsStore = MemorySettingsStore()) -> MacSelectionMonitor {
        let monitor = MacSelectionMonitor(settingsStore: settingsStore)
        monitor.isExcludedBundle = { _ in false }
        monitor.policyResolver = { _ in .default }
        monitor.ownWindowFrames = { [] }
        monitor.pasteboardAccessProvider = { .allowed }
        monitor.targetProbe = { _, _ in MacSelectionMonitor.HoldTargetState(isEditable: false, canPaste: nil) }
        return monitor
    }

    private func makeTestPasteboard(text: String? = nil) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("OpenClipTest-\(UUID().uuidString)"))
        board.clearContents()
        if let text {
            board.setString(text, forType: .string)
        }
        return board
    }

    private func makeEvent(
        text: String? = "selected text",
        outcome: CaptureOutcome? = nil,
        gesture: Gesture = .drag,
        anchor: CGPoint = CGPoint(x: 200, y: 200),
        origin: CGPoint? = CGPoint(x: 100, y: 100),
        app: TargetApp = TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 4242),
        isEditable: Bool = false,
        source: CaptureSource = .accessibility
    ) -> SelectionEvent {
        let resolvedOutcome: CaptureOutcome = if let outcome {
            outcome
        } else if let text {
            .selected(Selection(
                text: text,
                bounds: CGRect(x: 120, y: 180, width: 80, height: 18),
                app: app,
                source: source,
                isEditable: isEditable
            ))
        } else {
            .empty
        }
        return SelectionEvent(
            outcome: resolvedOutcome,
            gesture: gesture,
            anchor: anchor,
            origin: origin,
            app: app
        )
    }

    // MARK: - Website & Selection Rule Resolution

    func testWebsiteRuleOnlyBlocksMatchingPages() async {
        let monitor = makeMonitor()
        let safari = MockTestApp(bundleID: "com.apple.Safari", pid: 7001)
        let policy = AppPolicyContext(websiteRules: [WebsiteRule(pattern: "claude.ai", mode: .disabled)])

        monitor.documentURLProvider = { _ in URL(string: "https://claude.ai/chat/1") }
        let blockedMode = await monitor.websiteMode(for: policy, app: safari)
        XCTAssertEqual(blockedMode, .disabled)

        monitor.documentURLProvider = { _ in URL(string: "https://example.com/docs") }
        let allowedMode = await monitor.websiteMode(for: policy, app: safari)
        XCTAssertNil(allowedMode)
    }

    func testWebsiteRuleFailsOpenWhenPageURLIsUnknown() async {
        let monitor = makeMonitor()
        let safari = MockTestApp(bundleID: "com.apple.Safari", pid: 7002)
        let policy = AppPolicyContext(websiteRules: [WebsiteRule(pattern: "claude.ai", mode: .disabled)])
        monitor.documentURLProvider = { _ in nil }

        let mode = await monitor.websiteMode(for: policy, app: safari)
        XCTAssertNil(mode)
    }

    func testShouldCaptureTargetBlocksDisabledAndHotkeyOnlyAppsAndSites() async {
        let monitor = makeMonitor()
        let app = MockTestApp(bundleID: "com.apple.TextEdit", pid: 7004)
        let targetApp = TargetApp(app)

        XCTAssertTrue(monitor.shouldCaptureTarget(targetApp))

        monitor.policyResolver = { _ in AppPolicyContext(disabled: true) }
        XCTAssertFalse(monitor.shouldCaptureTarget(targetApp))

        monitor.policyResolver = { _ in AppPolicyContext(hotkeyOnly: true) }
        XCTAssertFalse(monitor.shouldCaptureTarget(targetApp))

        let safari = MockTestApp(bundleID: "com.apple.Safari", pid: 7005)
        let safariTarget = TargetApp(safari)
        monitor.frontmostAppProvider = { safari }
        BrowserDocumentURL.shared.clearCache()
        defer { BrowserDocumentURL.shared.clearCache() }
        monitor.policyResolver = { _ in
            AppPolicyContext(
                retrievalMode: .axWebArea,
                websiteRules: [
                    WebsiteRule(pattern: "disabled.example.com", mode: .disabled),
                    WebsiteRule(pattern: "hotkey.example.com", mode: .hotkeyOnly)
                ]
            )
        }
        _ = await BrowserDocumentURL.shared.focusedDocumentURL(
            for: safari,
            ignoreCache: true,
            read: { _ in URL(string: "https://hotkey.example.com/page") }
        )
        XCTAssertFalse(monitor.shouldCaptureTarget(safariTarget))
    }

    func testResolveSelectionRuleBlocksDisabledAndSilencesHotkeyOnlyWebsitesOnCacheMiss() async throws {
        let store = MemorySettingsStore()
        store.set(.isAppEnabled, value: true)
        let monitor = makeMonitor(settingsStore: store)
        let safari = MockTestApp(bundleID: "com.apple.Safari", pid: 7009)
        let safariTarget = TargetApp(safari)
        BrowserDocumentURL.shared.clearCache()
        defer { BrowserDocumentURL.shared.clearCache() }

        monitor.policyResolver = { _ in
            AppPolicyContext(
                retrievalMode: .browserScript,
                gate: SelectionGatePolicy(skipRoles: ["AXButton"], allowedCursors: [.beam]),
                websiteRules: [
                    WebsiteRule(pattern: "disabled.example.com", mode: .disabled),
                    WebsiteRule(pattern: "hotkey.example.com", mode: .hotkeyOnly)
                ]
            )
        }

        // Cache miss returns true synchronously, then resolveSelectionRule fetches the URL before retrieval.
        XCTAssertTrue(monitor.shouldCaptureTarget(safariTarget))

        monitor.documentURLProvider = { _ in URL(string: "https://disabled.example.com/secret") }
        let rawDisabled = await monitor.resolveSelectionRule(for: safari, targetApp: safariTarget)
        let disabledRule = try XCTUnwrap(rawDisabled)
        XCTAssertTrue(disabledRule.isDisabled)

        monitor.documentURLProvider = { _ in URL(string: "https://hotkey.example.com/page") }
        let rawHotkey = await monitor.resolveSelectionRule(for: safari, targetApp: safariTarget)
        let hotkeyRule = try XCTUnwrap(rawHotkey)
        XCTAssertFalse(hotkeyRule.isDisabled)
        XCTAssertFalse(hotkeyRule.capture.preferCopy)
        XCTAssertTrue(hotkeyRule.capture.allowed.isSubset(of: .nonIntrusive))
        XCTAssertEqual(hotkeyRule.gate.allowedCursors, [.beam])
    }

    func testResolveSelectionRulePropagatesCustomUserGate() async throws {
        let monitor = makeMonitor()
        let app = MockTestApp(bundleID: "com.example.GatedApp", pid: 7010)
        let customGate = SelectionGatePolicy(skipRoles: ["AXToolbar"], allowedCursors: [.beam])
        monitor.policyResolver = { _ in
            AppPolicyContext(capture: .automatic, gate: customGate)
        }

        let rawResolved = await monitor.resolveSelectionRule(for: app, targetApp: TargetApp(app))
        let resolved = try XCTUnwrap(rawResolved)
        XCTAssertEqual(resolved.gate, customGate.openSelectionGate)
    }

    func testDisabledAppearAutomaticallyAndHoldSkipsEventsAndRestartsOnToggle() async throws {
        let store = MemorySettingsStore()
        store.set(.isAppEnabled, value: false)
        store.set(.isMouseHoldEnabled, value: false)
        let monitor = makeMonitor(settingsStore: store)
        let app = MockTestApp(bundleID: "com.apple.TextEdit", pid: 7006)
        monitor.frontmostAppProvider = { app }

        var streamCalls: [Set<GestureOption>] = []
        var continuations: [AsyncStream<SelectionEvent>.Continuation] = []
        let streamTerminations = OSAllocatedUnfairLock(initialState: 0)
        monitor.eventStreamFactory = { gestures, _, _, _, _ in
            streamCalls.append(gestures)
            return AsyncStream { continuation in
                continuations.append(continuation)
                continuation.onTermination = { _ in
                    streamTerminations.withLock { $0 += 1 }
                }
            }
        }

        // 1. Both off: events(...) must not start and latestSelection remains nil.
        monitor.start()
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(streamCalls.isEmpty)
        XCTAssertNil(monitor.latestSelection)

        // 2. Enabling Appear Automatically starts [.drag, .multiClick, .keyboard].
        store.set(.isAppEnabled, value: true)
        NotificationCenter.default.post(name: .openClipEnabledStateChanged, object: true)
        try await waitUntil { streamCalls.count == 1 }
        XCTAssertEqual(streamCalls[0], [.drag, .multiClick, .keyboard])

        continuations[0].yield(makeEvent(text: "active selection", app: TargetApp(app)))
        try await waitUntil { monitor.latestSelection?.context.text == "active selection" }

        // 3. Turning Appear Automatically back off stops streamTask and clears latestSelection.
        store.set(.isAppEnabled, value: false)
        NotificationCenter.default.post(name: .openClipEnabledStateChanged, object: false)
        try await waitUntil {
            streamTerminations.withLock { $0 == 1 } && monitor.latestSelection == nil
        }
        XCTAssertEqual(streamCalls.count, 1)

        // 4. Enabling Mouse Hold while Appear Automatically is off monitors only [.hold].
        store.set(.isMouseHoldEnabled, value: true)
        store.set(.mouseHoldDuration, value: 0.5)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        try await waitUntil { streamCalls.count == 2 }
        XCTAssertEqual(streamCalls[1], [.hold(duration: 0.5)])

        monitor.stop()
        continuations.forEach { $0.finish() }
    }

    // MARK: - Passive Event Processing & Paste Probe

    func testProcessEventDeliversSelectionAndStartsPasteProbe() async throws {
        let monitor = makeMonitor()
        let app = MockTestApp(bundleID: "com.apple.TextEdit", pid: 4242)
        monitor.frontmostAppProvider = { app }

        var probeCalls = 0
        monitor.preparePasteProbe = { _, _ in
            probeCalls += 1
            return Task { true }
        }
        var delivered: (SelectionContext, Bool?)?
        monitor.onSelection = { context, canPaste in
            delivered = (context, canPaste)
        }
        var readOutcome: SelectionTriggerResponse?
        monitor.onReadOutcome = { readOutcome = $0 }

        let ok = await monitor.processEvent(makeEvent(text: "valid selection", app: TargetApp(app)))

        XCTAssertTrue(ok)
        XCTAssertEqual(probeCalls, 1)
        XCTAssertEqual(delivered?.0.text, "valid selection")
        XCTAssertEqual(delivered?.1, true)
        XCTAssertEqual(monitor.latestSelection?.context.text, "valid selection")
        XCTAssertEqual(monitor.latestSelection?.canPaste, true)
        XCTAssertEqual(readOutcome?.status, .selection)
    }

    func testProcessEventDoesNotStartPasteProbeOnEmptyOrBlockedOutcome() async {
        let monitor = makeMonitor()
        let app = MockTestApp(bundleID: "com.apple.TextEdit", pid: 4242)
        monitor.frontmostAppProvider = { app }

        var probeCalls = 0
        monitor.preparePasteProbe = { _, _ in
            probeCalls += 1
            return Task { true }
        }
        var readOutcome: SelectionTriggerResponse?
        monitor.onReadOutcome = { readOutcome = $0 }

        let emptyDelivered = await monitor.processEvent(makeEvent(outcome: .empty, app: TargetApp(app)))
        XCTAssertFalse(emptyDelivered)
        XCTAssertEqual(readOutcome?.status, .noSelection)
        XCTAssertEqual(probeCalls, 0)

        let blockedDelivered = await monitor.processEvent(makeEvent(outcome: .blocked(.copyBlocked), app: TargetApp(app)))
        XCTAssertFalse(blockedDelivered)
        XCTAssertEqual(readOutcome?.status, .copyBlocked)
        XCTAssertEqual(probeCalls, 0)
    }

    func testProcessEventDiscardsWhenFrontmostAppChanged() async {
        let monitor = makeMonitor()
        let sourceApp = MockTestApp(bundleID: "com.apple.TextEdit", pid: 4242)
        let otherApp = MockTestApp(bundleID: "com.apple.Safari", pid: 9001)
        monitor.frontmostAppProvider = { otherApp }

        var delivered = false
        monitor.onSelection = { _, _ in delivered = true }
        var readOutcome: SelectionTriggerResponse?
        monitor.onReadOutcome = { readOutcome = $0 }

        let ok = await monitor.processEvent(makeEvent(text: "stale", app: TargetApp(sourceApp)))
        XCTAssertFalse(ok)
        XCTAssertFalse(delivered)
        XCTAssertNil(monitor.latestSelection)
        XCTAssertEqual(readOutcome?.status, .targetChanged)
    }

    func testProcessEventReportsPasteboardDenialOnce() async {
        let monitor = makeMonitor()
        let app = MockTestApp(bundleID: "com.apple.TextEdit", pid: 4242)
        monitor.frontmostAppProvider = { app }

        var deniedReports = 0
        monitor.onPasteboardAccessDenied = { deniedReports += 1 }

        _ = await monitor.processEvent(makeEvent(outcome: .blocked(.pasteboardDenied), app: TargetApp(app)))
        _ = await monitor.processEvent(makeEvent(outcome: .blocked(.pasteboardDenied), app: TargetApp(app)))

        XCTAssertEqual(deniedReports, 1)
    }

    func testHotkeyOnlyPolicyAndAppearAutomaticallyOffCacheSelectionWithoutPopup() async throws {
        let store = MemorySettingsStore()
        store.set(.isAppEnabled, value: false)
        let monitor = makeMonitor(settingsStore: store)
        let app = MockTestApp(bundleID: "com.apple.TextEdit", pid: 4242)
        monitor.frontmostAppProvider = { app }

        var onSelectionCalls = 0
        monitor.onSelection = { _, _ in onSelectionCalls += 1 }
        var probeCalls = 0
        monitor.preparePasteProbe = { _, _ in
            probeCalls += 1
            return Task { true }
        }

        let delivered = await monitor.processEvent(makeEvent(text: "hotkey cached", app: TargetApp(app)))
        XCTAssertFalse(delivered)
        XCTAssertEqual(onSelectionCalls, 0)
        XCTAssertEqual(probeCalls, 0)
        XCTAssertEqual(monitor.latestSelection?.context.text, "hotkey cached")

        store.set(.isAppEnabled, value: true)
        monitor.policyResolver = { _ in AppPolicyContext(hotkeyOnly: true) }
        let deliveredForRule = await monitor.processEvent(makeEvent(text: "rule hotkey", app: TargetApp(app)))
        XCTAssertFalse(deliveredForRule)
        XCTAssertEqual(onSelectionCalls, 0)
        XCTAssertEqual(monitor.latestSelection?.context.text, "rule hotkey")
    }

    func testWebsiteDisabledClearsSelectionAndRecordsPolicyBlocked() async {
        let monitor = makeMonitor()
        let safari = MockTestApp(bundleID: "com.apple.Safari", pid: 72727)
        let target = TargetApp(safari)
        monitor.frontmostAppProvider = { safari }
        monitor.documentURLProvider = { _ in URL(string: "https://claude.ai/chat/1") }
        monitor.policyResolver = { _ in
            AppPolicyContext(
                retrievalMode: .axWebArea,
                websiteRules: [WebsiteRule(pattern: "claude.ai", mode: .disabled)]
            )
        }
        monitor.latestSelection = (
            context: SelectionContext(text: "stale cached", sourceApp: target),
            canPaste: true
        )
        let initialGeneration = monitor.selectionGeneration

        var onSelectionCalls = 0
        monitor.onSelection = { _, _ in onSelectionCalls += 1 }

        let dragOK = await monitor.processEvent(makeEvent(text: "should not read", gesture: .drag, app: target))
        XCTAssertFalse(dragOK)
        XCTAssertEqual(onSelectionCalls, 0)
        XCTAssertNil(monitor.latestSelection)
        XCTAssertNotEqual(monitor.selectionGeneration, initialGeneration)
        XCTAssertEqual(monitor.lastReadResponse?.status, .policyBlocked)

        let holdOK = await monitor.processEvent(makeEvent(text: "held", gesture: .hold, app: target))
        XCTAssertFalse(holdOK)
        XCTAssertEqual(onSelectionCalls, 0)
        XCTAssertEqual(monitor.lastReadResponse?.status, .policyBlocked)
    }

    func testWebsiteHotkeyOnlyCachesSelectionAndSuppressesHold() async {
        let monitor = makeMonitor()
        let safari = MockTestApp(bundleID: "com.apple.Safari", pid: 73737)
        let target = TargetApp(safari)
        monitor.frontmostAppProvider = { safari }
        monitor.documentURLProvider = { _ in URL(string: "https://claude.ai/chat/2") }
        monitor.policyResolver = { _ in
            AppPolicyContext(
                retrievalMode: .axWebArea,
                websiteRules: [WebsiteRule(pattern: "claude.ai", mode: .hotkeyOnly)]
            )
        }

        var onSelectionCalls = 0
        monitor.onSelection = { _, _ in onSelectionCalls += 1 }

        let passiveOK = await monitor.processEvent(makeEvent(text: "hotkey-only cached", gesture: .drag, app: target))
        XCTAssertFalse(passiveOK)
        XCTAssertEqual(onSelectionCalls, 0)
        XCTAssertEqual(monitor.latestSelection?.context.text, "hotkey-only cached")

        let holdOK = await monitor.processEvent(makeEvent(text: "held", gesture: .hold, app: target))
        XCTAssertFalse(holdOK)
        XCTAssertEqual(onSelectionCalls, 0)
        XCTAssertEqual(monitor.lastReadResponse?.status, .policyBlocked)
    }

    // MARK: - Hold Gesture & Clipboard Fallback

    func testAppearAutomaticallyDisabledStillAllowsExplicitHold() async throws {
        let store = MemorySettingsStore()
        store.set(.isAppEnabled, value: false)
        let monitor = makeMonitor(settingsStore: store)
        let app = MockTestApp(bundleID: "com.apple.TextEdit", pid: 4242)
        monitor.frontmostAppProvider = { app }

        var delivered: SelectionContext?
        monitor.onSelection = { context, _ in delivered = context }

        let ok = await monitor.processEvent(makeEvent(text: "held selection", gesture: .hold, app: TargetApp(app)))
        XCTAssertTrue(ok)
        XCTAssertEqual(delivered?.text, "held selection")
        XCTAssertEqual(delivered?.isClipboardFallback, false)
    }

    func testHoldFallsBackToClipboardInEditableTargetWhenPasteAllowed() async throws {
        let monitor = makeMonitor()
        let app = MockTestApp(bundleID: "com.apple.TextEdit", pid: 4242)
        monitor.frontmostAppProvider = { app }
        monitor.fallbackPasteboard = makeTestPasteboard(text: "copied earlier")
        monitor.targetProbe = { _, _ in MacSelectionMonitor.HoldTargetState(isEditable: true, canPaste: true) }

        var delivered: SelectionContext?
        monitor.onSelection = { context, _ in delivered = context }

        let ok = await monitor.processEvent(makeEvent(outcome: .empty, gesture: .hold, app: TargetApp(app)))
        XCTAssertTrue(ok)
        XCTAssertEqual(delivered?.text, "copied earlier")
        XCTAssertEqual(delivered?.isClipboardFallback, true)
        XCTAssertEqual(monitor.lastReadResponse?.status, .clipboardFallback)
    }

    func testHoldSkipsClipboardFallbackWhenReadOnlyOrPasteDeniedOrOverOwnWindow() async {
        let monitor = makeMonitor()
        let app = MockTestApp(bundleID: "com.apple.TextEdit", pid: 4242)
        monitor.frontmostAppProvider = { app }
        monitor.fallbackPasteboard = makeTestPasteboard(text: "copied earlier")

        var delivered: SelectionContext?
        monitor.onSelection = { context, _ in delivered = context }

        // 1. Not editable
        monitor.targetProbe = { _, _ in MacSelectionMonitor.HoldTargetState(isEditable: false, canPaste: true) }
        let nonEditableOK = await monitor.processEvent(makeEvent(outcome: .empty, gesture: .hold, app: TargetApp(app)))
        XCTAssertFalse(nonEditableOK)
        XCTAssertNil(delivered)

        // 2. Paste denied
        monitor.targetProbe = { _, _ in MacSelectionMonitor.HoldTargetState(isEditable: true, canPaste: false) }
        let pasteDeniedOK = await monitor.processEvent(makeEvent(outcome: .empty, gesture: .hold, app: TargetApp(app)))
        XCTAssertFalse(pasteDeniedOK)
        XCTAssertNil(delivered)

        // 3. Over own window skips targetProbe completely
        monitor.ownWindowFrames = { [CGRect(x: 150, y: 150, width: 100, height: 100)] }
        monitor.targetProbe = { _, _ in
            XCTFail("targetProbe must not run over OpenClip's own window")
            return MacSelectionMonitor.HoldTargetState(isEditable: true, canPaste: true)
        }
        let ownWindowOK = await monitor.processEvent(
            makeEvent(outcome: .empty, gesture: .hold, anchor: CGPoint(x: 200, y: 200), app: TargetApp(app))
        )
        XCTAssertFalse(ownWindowOK)
        XCTAssertNil(delivered)

        // 4. Denied pasteboard reports once and skips targetProbe
        monitor.ownWindowFrames = { [] }
        monitor.pasteboardAccessProvider = { .denied }
        var deniedReports = 0
        monitor.onPasteboardAccessDenied = { deniedReports += 1 }
        _ = await monitor.processEvent(makeEvent(outcome: .empty, gesture: .hold, app: TargetApp(app)))
        _ = await monitor.processEvent(makeEvent(outcome: .empty, gesture: .hold, app: TargetApp(app)))
        XCTAssertEqual(deniedReports, 1)
    }

    // MARK: - Cache Freshness, Suppression & Stream Lifecycle

    func testCurrentAndSynchronousSelectionMatchAppPIDAndExpireAfterMaxAge() async throws {
        let monitor = makeMonitor()
        final class SimulatedClock: @unchecked Sendable {
            var now = Date()
        }
        let clock = SimulatedClock()
        monitor.now = { clock.now }

        let app = MockTestApp(bundleID: "com.apple.TextEdit", pid: 1234)
        monitor.frontmostAppProvider = { app }
        _ = await monitor.processEvent(makeEvent(text: "fresh text", app: TargetApp(app)))

        let samePID = TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 1234)
        let diffPID = TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 5678)

        XCTAssertEqual(monitor.synchronousSelection(for: "com.apple.TextEdit")?.context.text, "fresh text")
        XCTAssertEqual(monitor.synchronousSelection(for: samePID)?.context.text, "fresh text")
        XCTAssertNil(monitor.synchronousSelection(for: "com.apple.Safari"))
        XCTAssertNil(monitor.synchronousSelection(for: diffPID))

        let asyncMatch = await monitor.currentSelection(for: samePID)
        XCTAssertEqual(asyncMatch?.context.text, "fresh text")
        let asyncDiff = await monitor.currentSelection(for: diffPID)
        XCTAssertNil(asyncDiff)

        clock.now.addTimeInterval(Constants.selectionMaxAge + 1)

        XCTAssertNil(monitor.synchronousSelection(for: "com.apple.TextEdit"))
        XCTAssertNil(monitor.latestSelection)
        let asyncExpired = await monitor.currentSelection(for: "com.apple.TextEdit")
        XCTAssertNil(asyncExpired)
    }

    func testShouldSuppressRespectsPauseAndSuppressionClosures() async {
        let store = MemorySettingsStore()
        let monitor = makeMonitor(settingsStore: store)
        let safari = MockTestApp(bundleID: "com.apple.Safari", pid: 74747)
        monitor.frontmostAppProvider = { safari }

        XCTAssertFalse(monitor.shouldSuppress(for: "com.apple.Safari"))

        store.set(.pauseUntilTimestamp, value: Date().timeIntervalSince1970 + 60)
        let pausedOK = await monitor.processEvent(makeEvent(text: "paused", app: TargetApp(safari)))
        XCTAssertFalse(pausedOK)
        XCTAssertNil(monitor.latestSelection)
        store.set(.pauseUntilTimestamp, value: 0)

        var suppressedBundle: String? = "com.apple.Safari"
        monitor.isSuppressedForApp = { bundleID in
            guard let suppressedBundle, let bundleID else { return false }
            return bundleID == suppressedBundle
        }
        XCTAssertTrue(monitor.shouldSuppress(for: "com.apple.Safari"))
        XCTAssertFalse(monitor.shouldSuppress(for: "com.apple.TextEdit"))

        suppressedBundle = nil
        monitor.isSuppressed = { true }
        XCTAssertTrue(monitor.shouldSuppress(for: "com.apple.TextEdit"))
    }

    func testShouldMonitorReflectsPauseAndSuppressionChanges() async throws {
        let store = MemorySettingsStore()
        store.set(.isAppEnabled, value: true)
        store.set(.isMouseHoldEnabled, value: false)
        let monitor = makeMonitor(settingsStore: store)
        monitor.now = { Date(timeIntervalSince1970: 1_000) }

        var shouldMonitor: (@MainActor () -> Bool)?
        var continuation: AsyncStream<SelectionEvent>.Continuation?
        monitor.eventStreamFactory = { _, _, shouldMonitorProvider, _, _ in
            shouldMonitor = shouldMonitorProvider
            return AsyncStream { continuation = $0 }
        }
        defer {
            monitor.stop()
            continuation?.finish()
        }

        monitor.start()
        try await waitUntil { shouldMonitor != nil }

        XCTAssertEqual(shouldMonitor?(), true)

        store.set(.pauseUntilTimestamp, value: 1_060)
        XCTAssertEqual(shouldMonitor?(), false)
        store.set(.pauseUntilTimestamp, value: 999)
        XCTAssertEqual(shouldMonitor?(), true)

        var suppressed = true
        monitor.isSuppressed = { suppressed }
        XCTAssertEqual(shouldMonitor?(), false)
        suppressed = false
        XCTAssertEqual(shouldMonitor?(), true)
    }

    func testStartConsumesInjectedEventStreamAndStopCancels() async throws {
        let monitor = makeMonitor()
        let app = MockTestApp(bundleID: "com.apple.TextEdit", pid: 4242)
        monitor.frontmostAppProvider = { app }

        var continuationBox: AsyncStream<SelectionEvent>.Continuation?
        monitor.eventStreamFactory = { _, _, _, _, _ in
            AsyncStream { continuation in
                continuationBox = continuation
            }
        }

        var delivered: [String] = []
        monitor.onSelection = { context, _ in delivered.append(context.text) }

        monitor.start()
        try await waitUntil { continuationBox != nil }

        continuationBox?.yield(makeEvent(text: "streamed selection", app: TargetApp(app)))
        try await waitUntil { delivered == ["streamed selection"] }

        monitor.stop()
        continuationBox?.finish()
    }

    func testProgrammaticEmptyEventClearsLatestSelection() async throws {
        let monitor = makeMonitor()
        let app = MockTestApp(bundleID: "com.example.editor", pid: 4321)
        monitor.frontmostAppProvider = { app }

        var continuationBox: AsyncStream<SelectionEvent>.Continuation?
        monitor.eventStreamFactory = { _, _, _, _, _ in
            AsyncStream { continuation in
                continuationBox = continuation
            }
        }
        var delivered: [String] = []
        monitor.onSelection = { context, _ in delivered.append(context.text) }

        monitor.start()
        try await waitUntil { continuationBox != nil }

        continuationBox?.yield(makeEvent(text: "initial selection", app: TargetApp(app)))
        try await waitUntil { monitor.latestSelection?.context.text == "initial selection" }

        continuationBox?.yield(
            SelectionEvent(
                outcome: .empty,
                gesture: .programmatic,
                anchor: .zero,
                origin: nil,
                app: TargetApp(app)
            )
        )
        try await waitUntil { monitor.latestSelection == nil }
        XCTAssertEqual(delivered, ["initial selection"])

        monitor.stop()
        continuationBox?.finish()
    }

    func testCurrentBrowserPageRefreshesAsynchronously() async {
        let expected = URL(string: "https://example.com/docs")!
        let page = CurrentBrowserPage { _ in expected }
        page.refresh()
        try? await Task.sleep(nanoseconds: 50_000_000)
        if let url = page.url {
            XCTAssertEqual(url, expected)
        }
    }

    func testProcessEventAcceptsAXFocusedNonActivatingAppOverFrontmost() async {
        let console = MockTestApp(bundleID: "com.apple.Console", pid: 16961)
        let tinycast = MockTestApp(bundleID: "com.abueammar.tinycast", pid: 782)
        let monitor = makeMonitor()
        monitor.frontmostAppProvider = { console }
        monitor.focusedAppProvider = { tinycast }

        var delivered: SelectionContext?
        monitor.onSelection = { context, _ in delivered = context }

        let event = makeEvent(
            text: "tinycast selection",
            app: TargetApp(bundleID: "com.abueammar.tinycast", name: "Tinycast", pid: 782)
        )

        let handled = await monitor.processEvent(event)
        XCTAssertTrue(handled)
        XCTAssertEqual(delivered?.sourceApp.bundleID, "com.abueammar.tinycast")
        XCTAssertEqual(delivered?.text, "tinycast selection")
    }

    func testProcessEventRejectsWhenNeitherFrontmostNorFocusedMatches() async {
        let console = MockTestApp(bundleID: "com.apple.Console", pid: 16961)
        let other = MockTestApp(bundleID: "com.example.other", pid: 999)
        let monitor = makeMonitor()
        monitor.frontmostAppProvider = { console }
        monitor.focusedAppProvider = { other }

        var delivered: SelectionContext?
        monitor.onSelection = { context, _ in delivered = context }

        let event = makeEvent(
            text: "stale selection",
            app: TargetApp(bundleID: "com.abueammar.tinycast", name: "Tinycast", pid: 782)
        )

        let handled = await monitor.processEvent(event)
        XCTAssertFalse(handled)
        XCTAssertNil(delivered)
        XCTAssertEqual(monitor.lastReadResponse?.status, .targetChanged)
    }

    func testProcessEventLogsSpecificBlockReason() async {
        final class TestLogSink: LogSink, @unchecked Sendable {
            let messages = OSAllocatedUnfairLock<[String]>(initialState: [])
            func record(date: Date, category: String, level: Core.LogLevel, message: String) {
                if category == "selection" {
                    messages.withLock { $0.append(message) }
                }
            }
        }

        let previousSinks = Log.currentSinks()
        let testSink = TestLogSink()
        Log.addSink(testSink)
        defer { Log.restoreSinks(previousSinks) }

        let monitor = makeMonitor()
        let app = MockTestApp(bundleID: "com.apple.TextEdit", pid: 4242)
        monitor.frontmostAppProvider = { app }

        let reasons: [BlockReason] = [
            .slowPasteboard,
            .pasteboardDenied,
            .overlayActive,
            .copyEvidenceMissing,
            .copyBlocked
        ]
        for reason in reasons {
            let handled = await monitor.processEvent(makeEvent(outcome: .blocked(reason), app: TargetApp(app)))
            XCTAssertFalse(handled)
            XCTAssertEqual(monitor.lastReadResponse?.status, .copyBlocked)
            XCTAssertEqual(monitor.lastReadResponse?.blockReason, reason)
        }

        let messages = testSink.messages.withLock { $0 }
        for reason in reasons {
            XCTAssertTrue(
                messages.contains { $0.contains("monitor delivery outcome: copyBlocked (reason=\(reason.rawValue))") },
                "Missing log for \(reason.rawValue); got \(messages)"
            )
        }
    }

    private func waitUntil(
        timeout: TimeInterval = 1.0,
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

private final class MockTestApp: NSRunningApplication, @unchecked Sendable {
    private let bundleID: String?
    private let pid: pid_t

    init(bundleID: String?, pid: pid_t = 99999) {
        self.bundleID = bundleID
        self.pid = pid
        super.init()
    }

    override var bundleIdentifier: String? { bundleID }
    override var processIdentifier: pid_t { pid }
}
