import AppKit
import OpenSelectionCore
import os
import XCTest
@testable import OpenSelection

@MainActor
final class OpenSelectionFacadeTests: XCTestCase {
    func testSelectionCenterConfigurationDefaults() {
        let config = SelectionCenter.Configuration.default
        XCTAssertEqual(config.timeout, 0.5)
        XCTAssertEqual(config.maxTextLength, 10_485_760)
        XCTAssertEqual(config.excludedBundleIDs, AppRules.defaultExcludedBundleIDs)
        XCTAssertEqual(config.pasteboard, .general)
    }

    func testSelectionCenterExcludedBundleIDReturnsBlockedOutcome() async throws {
        let targetApp = try XCTUnwrap(
            NSRunningApplication.current.bundleIdentifier != nil
                ? NSRunningApplication.current
                : NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier != nil })
        )
        let bundleID = try XCTUnwrap(targetApp.bundleIdentifier)
        let config = SelectionCenter.Configuration(excludedBundleIDs: [bundleID])
        let center = SelectionCenter(configuration: config)
        center.inspectProvider = { _, _ in
            XCTFail("Excluded bundle must not inspect AX")
            return AXElementInspector.Target()
        }

        let outcome = await center.capture(in: targetApp)
        XCTAssertEqual(outcome, .blocked(.excludedApp))
    }

    func testSelectionCenterRuleDisabledReturnsBlockedOutcome() async {
        let rules = AppRules.none.overriding { _ in AppRule(isDisabled: true) }
        let center = SelectionCenter(configuration: SelectionCenter.Configuration(excludedBundleIDs: []), rules: rules)
        center.inspectProvider = { _, _ in
            XCTFail("Disabled rule must not inspect AX")
            return AXElementInspector.Target()
        }

        let outcome = await center.capture(in: .current)
        XCTAssertEqual(outcome, .blocked(.ruleDisabled))
    }

    func testSelectionCenterPreNormalizesTextAndFiltersRichContent() async {
        let selection = CapturedSelection(
            text: "Line 1 Line 2",
            html: "<p>Line 1</p><p>Line 2</p>",
            rtfData: Data("{\\rtf1 Line 1\\par Line 2}".utf8),
            flavors: [PasteboardFlavor(type: "public.utf8-plain-text", data: Data("Line 1".utf8))],
            strategy: .axWebArea,
            isEditable: false
        )

        let plainOnly = selection.toSelection(app: TargetApp(bundleID: "com.apple.Safari"), formats: .text)
        XCTAssertTrue(plainOnly.text.contains("\n"))
        XCTAssertNil(plainOnly.rich)
        XCTAssertEqual(plainOnly.source, .accessibility)

        let rich = selection.toSelection(app: TargetApp(bundleID: "com.apple.Safari"), formats: .rich)
        XCTAssertEqual(rich.rich?.html, "<p>Line 1</p><p>Line 2</p>")
        XCTAssertEqual(rich.rich?.rtf, Data("{\\rtf1 Line 1\\par Line 2}".utf8))
        XCTAssertEqual(rich.rich?.flavors.count, 1)
    }

    func testSelectionCenterDiagnosticSinkIsInjectedPerInstanceAndSilentByDefault() async {
        final class Collector: DiagnosticSink, @unchecked Sendable {
            let events = OSAllocatedUnfairLock<[DiagnosticEvent]>(initialState: [])
            func record(_ event: DiagnosticEvent) {
                events.withLock { $0.append(event) }
            }
        }

        let sinkA = Collector()
        let sinkB = Collector()
        let centerA = SelectionCenter(
            configuration: SelectionCenter.Configuration(excludedBundleIDs: []),
            rules: .none,
            diagnostics: sinkA
        )
        centerA.inspectProvider = { _, _ in AXElementInspector.Target(role: "AXTextField", selectedText: "alpha") }

        let centerB = SelectionCenter(
            configuration: SelectionCenter.Configuration(excludedBundleIDs: []),
            rules: .none,
            diagnostics: sinkB
        )
        centerB.inspectProvider = { _, _ in AXElementInspector.Target(role: "AXTextField", selectedText: "beta") }

        let outcome = await centerA.capture(in: .current, policy: .accessibilityOnly)
        if case .selected(let sel) = outcome {
            XCTAssertEqual(sel.text, "alpha")
        } else {
            XCTFail("Expected selected outcome, got \(outcome)")
        }

        XCTAssertFalse(sinkA.events.withLock { $0 }.isEmpty)
        XCTAssertTrue(sinkB.events.withLock { $0 }.isEmpty, "Separate SelectionCenter instances must not share sinks")
    }

    func testWithPasteboardConcealedSetsConcealedAndTransientMarkers() async throws {
        let board = NSPasteboard(name: .init("com.openselection.tests.concealed.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("baseline", forType: .string)

        let center = SelectionCenter(configuration: SelectionCenter.Configuration(pasteboard: board))
        let result: String = try await center.withPasteboard(concealed: true) { pb in
            pb.clearContents()
            pb.setString("secret-token", forType: .string)
            return "written"
        }

        XCTAssertEqual(result, "written")
        XCTAssertEqual(board.string(forType: .string), "secret-token")
        let item = try XCTUnwrap(board.pasteboardItems?.first)
        XCTAssertTrue(item.types.contains(PasteboardSnapshot.concealedType))
        XCTAssertTrue(item.types.contains(PasteboardSnapshot.transientType))
        XCTAssertTrue(item.types.contains(PasteboardSnapshot.autoGeneratedType))
    }

    func testWithPasteboardRestoresClipboardOnThrownError() async {
        let board = NSPasteboard(name: .init("com.openselection.tests.throw.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("baseline", forType: .string)

        enum TestErr: Error, Equatable { case boom }
        let center = SelectionCenter(configuration: SelectionCenter.Configuration(pasteboard: board))
        do {
            try await center.withPasteboard { pb in
                pb.clearContents()
                pb.setString("dirty", forType: .string)
                throw TestErr.boom
            }
            XCTFail("Expected error")
        } catch TestErr.boom {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(board.string(forType: .string), "baseline")
    }

    func testPermissionsCurrentAndChangesStreamYieldInitialAndCancelCleanly() async {
        let current = Permissions.current
        XCTAssertTrue([PasteboardAccess.allowed, .ask, .denied, .unknown].contains(current.pasteboard))

        let stream = Permissions.changes(interval: .milliseconds(20))
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        XCTAssertEqual(first, current)
    }

    func testEventsStreamStartsAndCancelsCleanlyOnTaskCancellation() async {
        let center = SelectionCenter(configuration: SelectionCenter.Configuration(excludedBundleIDs: []))
        let task = Task {
            for await _ in center.events(EventConfiguration(gestures: [.drag], ignoreOwnProcess: true, shouldCapture: { _ in true })) {
                break
            }
        }
        try? await Task.sleep(for: .milliseconds(20))
        task.cancel()
        _ = await task.value
    }

    func testCaptureAccessibilityOnlyOverrideNeverTouchesPasteboardEvenWhenRuleAllowsCopy() async {
        let board = NSPasteboard(name: .init("com.openselection.tests.axonly.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("baseline", forType: .string)
        let initialCount = board.changeCount

        let copyOnlyCenter = SelectionCenter(
            configuration: SelectionCenter.Configuration(excludedBundleIDs: [], pasteboard: board),
            rules: AppRules.none.overriding { _ in
                AppRule(capture: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true))
            }
        )
        copyOnlyCenter.overlayChecker = { _ in
            XCTFail("accessibilityOnly policy must never enter copy/overlay path")
            return false
        }
        copyOnlyCenter.inspectProvider = { _, _ in
            AXElementInspector.Target(role: "AXTextField", selectedText: "")
        }
        let outcome = await copyOnlyCenter.capture(in: .current, policy: .accessibilityOnly)
        XCTAssertEqual(outcome, .empty)
        XCTAssertEqual(board.changeCount, initialCount)
        XCTAssertEqual(board.string(forType: .string), "baseline")
    }

    func testCaptureDefaultsToUserInitiatedAndRespectsPolicyOverrideAndPassiveFlag() async {
        let board = NSPasteboard(name: .init("com.openselection.tests.passive.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }

        let rtfdItem = NSPasteboardItem()
        rtfdItem.setData(Data([0x00]), forType: NSPasteboard.PasteboardType("public.rtfd"))
        board.writeObjects([rtfdItem])

        let center = SelectionCenter(
            configuration: SelectionCenter.Configuration(timeout: 0.05, excludedBundleIDs: [], pasteboard: board),
            rules: AppRules.none.overriding { _ in AppRule(capture: .accessibilityOnly) }
        )
        center.cursorProvider = { .arrow }
        center.overlayChecker = { _ in false }
        center.inspectProvider = { _, _ in
            AXElementInspector.Target(role: "AXGroup", selectedText: "")
        }

        // Passive mode enforces copy-evidence gate (no text evidence on AXGroup -> copyEvidenceMissing).
        let passiveOutcome = await center.capture(
            in: .current,
            policy: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true),
            passive: true
        )
        XCTAssertEqual(passiveOutcome, .blocked(.copyEvidenceMissing))

        // Passive mode with strong text-range evidence still blocks on slow pasteboard types.
        center.inspectProvider = { _, _ in
            var cfRange = CFRange(location: 0, length: 3)
            let range = AXValueCreate(.cfRange, &cfRange)
            return AXElementInspector.Target(role: "AXTextField", selectedText: "", selectedTextRange: range)
        }
        let passiveSlowOutcome = await center.capture(
            in: .current,
            policy: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true),
            passive: true
        )
        XCTAssertEqual(passiveSlowOutcome, .blocked(.slowPasteboard))

        // Default passive=false (user-initiated) bypasses copy-evidence gate and slow-type block,
        // and respects the CapturePolicy override even though the app rule is .accessibilityOnly.
        center.frontmostAppProvider = { .current }
        var explicitOverlayChecked = false
        center.overlayChecker = { intent in
            if intent == .explicitUserCopy {
                explicitOverlayChecked = true
            }
            return false
        }
        center.inspectProvider = { _, _ in
            AXElementInspector.Target(role: "AXGroup", selectedText: "")
        }
        let userInitiatedOutcome = await center.capture(
            in: .current,
            policy: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true)
        )
        XCTAssertTrue(explicitOverlayChecked)
        XCTAssertEqual(userInitiatedOutcome, .failed(.timedOut))
    }

    func testConvenienceOpenSelectionEntryPointExecutesCleanly() async {
        _ = await OpenSelection.selection(in: .current, policy: .accessibilityOnly)
        _ = await OpenSelection.capture(in: .current, policy: .accessibilityOnly)
        _ = OpenSelection.permissions
        let stream = OpenSelection.events(EventConfiguration(gestures: []))
        let task = Task {
            for await _ in stream { break }
        }
        task.cancel()
        _ = await task.value
    }

    func testPermissionsScopeAndErrorDescriptions() {
        let none = Permissions(accessibilityScope: .none, pasteboard: .denied)
        XCTAssertFalse(none.isAccessibilityGranted)
        let scoped = Permissions(accessibilityScope: .scoped, pasteboard: .ask)
        XCTAssertTrue(scoped.isAccessibilityGranted)
        let full = Permissions(accessibilityScope: .full, pasteboard: .allowed)
        XCTAssertTrue(full.isAccessibilityGranted)

        let allErrors: [OpenSelectionError] = [
            .targetUnavailable,
            .copyBlocked,
            .commandUnavailable,
            .timedOut,
            .pasteboardDenied,
            .cancelled
        ]
        for error in allErrors {
            let description = error.errorDescription
            XCTAssertNotNil(description)
            XCTAssertFalse(description?.isEmpty ?? true)
        }
    }

    func testSelectionCenterCopySucceedsAndRespectsOptionsAndGuards() async throws {
        final class RegularApp: NSRunningApplication, @unchecked Sendable {
            override var processIdentifier: pid_t { 88887 }
            override var bundleIdentifier: String? { "com.example.Editor" }
            override var activationPolicy: NSApplication.ActivationPolicy { .regular }
            override var isTerminated: Bool { false }
        }

        let targetApp = RegularApp()
        let board = NSPasteboard(name: .init("com.openselection.tests.copy.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("before", forType: .string)

        let center = SelectionCenter(
            configuration: SelectionCenter.Configuration(timeout: 0.2, excludedBundleIDs: [], pasteboard: board),
            rules: .none
        )
        var activated = false
        var posted = false
        center.frontmostAppProvider = { targetApp }
        center.appActivator = { _ in activated = true }
        center.targetActiveChecker = { _ in true }
        center.overlayChecker = { _ in false }
        center.postKeyProvider = { key, flags in
            posted = true
            XCTAssertEqual(key, 0x08)
            XCTAssertEqual(flags, .maskCommand)
            board.clearContents()
            board.setString("copied", forType: .string)
        }

        try await center.copy(in: targetApp, options: CopyOptions(timeout: 0.2))
        XCTAssertTrue(activated)
        XCTAssertTrue(posted)
        XCTAssertEqual(board.string(forType: .string), "copied")

        // shouldProceed = false refuses without posting.
        posted = false
        activated = false
        do {
            try await center.copy(
                in: targetApp,
                options: CopyOptions(timeout: 0.1, activateIfNeeded: false, shouldProceed: { false })
            )
            XCTFail("Expected targetUnavailable")
        } catch OpenSelectionError.targetUnavailable {
        }
        XCTAssertFalse(activated)
        XCTAssertFalse(posted)

        // Overlay blocks with copyBlocked.
        center.overlayChecker = { _ in true }
        do {
            try await center.copy(in: targetApp, options: CopyOptions(timeout: 0.1, activateIfNeeded: false))
            XCTFail("Expected copyBlocked")
        } catch OpenSelectionError.copyBlocked {
        }
        XCTAssertFalse(posted)

        // Unchanged pasteboard times out.
        center.overlayChecker = { _ in false }
        center.postKeyProvider = { _, _ in posted = true }
        do {
            try await center.copy(in: targetApp, options: CopyOptions(timeout: 0.03, activateIfNeeded: false))
            XCTFail("Expected timedOut")
        } catch OpenSelectionError.timedOut {
        }
        XCTAssertTrue(posted)
    }

    func testSelectionCenterCanEditFlipsCocoaPointAndCanPasteHonorsDenyRule() async {
        final class TerminalApp: NSRunningApplication, @unchecked Sendable {
            override var processIdentifier: pid_t { 77777 }
            override var bundleIdentifier: String? { "com.apple.Terminal" }
            override var isTerminated: Bool { false }
        }

        let center = SelectionCenter(configuration: SelectionCenter.Configuration(excludedBundleIDs: []))
        let capturedAXPoint = OSAllocatedUnfairLock<CGPoint?>(initialState: nil)
        let currentPID = NSRunningApplication.current.processIdentifier
        center.editabilityProbe = EditabilityProbe(timeout: 0.5) { pid, axPoint, _ in
            XCTAssertEqual(pid, currentPID)
            capturedAXPoint.withLock { $0 = axPoint }
            return true
        }
        let cocoaPoint = CGPoint(x: 120, y: 200)
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height ?? 0
        let editable = await center.canEdit(in: .current, at: cocoaPoint)
        XCTAssertEqual(editable, true)
        XCTAssertEqual(capturedAXPoint.withLock { $0 }, CGPoint(x: 120, y: primaryHeight - 200))

        center.pasteAvailabilityProbe = PasteAvailabilityProbe(lookup: { _ in true })
        let terminalPaste = await center.canPaste(in: TerminalApp())
        XCTAssertEqual(terminalPaste, false)
        let currentPaste = await center.canPaste(in: .current)
        XCTAssertEqual(currentPaste, true)
    }

    func testTriggerSourceDecodesLegacyV1ObjectAndV2String() throws {
        let v1 = try JSONDecoder().decode(TriggerSource.self, from: Data(#"{"raw":"keyboardShortcut"}"#.utf8))
        let v2 = try JSONDecoder().decode(TriggerSource.self, from: Data(#""keyboardShortcut""#.utf8))
        XCTAssertEqual(v1, v2)
        XCTAssertEqual(v1.rawValue, "keyboardShortcut")

        let encoded = try JSONEncoder().encode(v1)
        XCTAssertEqual(String(data: encoded, encoding: .utf8), #""keyboardShortcut""#)
    }

    func testCapturedSelectionToSelectionPrefersExplicitEditabilityFlag() {
        let captured = CapturedSelection(text: "hello", isEditable: true)
        let app = TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 100)

        let overridden = captured.toSelection(app: app, formats: .text, isEditable: false)
        XCTAssertFalse(overridden.isEditable)

        let fallback = captured.toSelection(app: app, formats: .text, isEditable: nil)
        XCTAssertTrue(fallback.isEditable)
    }

    func testExplicitRichCaptureRespectsNoCopyOverrideRule() async {
        let center = SelectionCenter(
            configuration: SelectionCenter.Configuration(excludedBundleIDs: []),
            rules: AppRules.builtIn.overriding { _ in AppRule(capture: .accessibilityOnly) }
        )
        center.overlayChecker = { _ in
            XCTFail("Explicit rich capture must not enter copy path when rule forbids Copy")
            return true
        }
        center.inspectProvider = { _, _ in
            AXElementInspector.Target(role: "AXTextField", selectedText: "")
        }

        let outcome = await center.capture(in: .current, formats: .rich)
        XCTAssertEqual(outcome, .empty)
    }

    func testCaptureAppliesCustomRuleGateFromAppRules() async {
        let beamOnlyCenter = SelectionCenter(
            configuration: SelectionCenter.Configuration(excludedBundleIDs: []),
            rules: AppRules.none.overriding { _ in
                AppRule(
                    capture: .accessibilityOnly,
                    gate: SelectionGate(skipRoles: [], allowedCursors: [.beam])
                )
            }
        )
        beamOnlyCenter.cursorProvider = { .arrow }
        beamOnlyCenter.inspectProvider = { _, _ in
            AXElementInspector.Target(role: "AXTextField", selectedText: "arrow text")
        }
        let gatedOutcome = await beamOnlyCenter.capture(in: .current)
        XCTAssertEqual(gatedOutcome, .blocked(.copyBlocked))

        let lenientCenter = SelectionCenter(
            configuration: SelectionCenter.Configuration(excludedBundleIDs: []),
            rules: AppRules.none.overriding { _ in
                AppRule(capture: .accessibilityOnly, gate: .lenient)
            }
        )
        lenientCenter.cursorProvider = { .arrow }
        lenientCenter.inspectProvider = { _, _ in
            AXElementInspector.Target(role: "AXButton", selectedText: "button text")
        }
        let lenientOutcome = await lenientCenter.capture(in: .current)
        if case .selected(let sel) = lenientOutcome {
            XCTAssertEqual(sel.text, "button text")
        } else {
            XCTFail("Expected lenient gate to allow AXButton, got \(lenientOutcome)")
        }
    }

    func testExplicitPullSkipsDelayedCopyWhenTargetOrOverlayChangesDuringModifierWait() async {
        final class OtherApp: NSRunningApplication, @unchecked Sendable {
            override var processIdentifier: pid_t { 88888 }
            override var bundleIdentifier: String? { "com.example.Other" }
        }

        let board = NSPasteboard(name: .init("com.openselection.tests.delayed.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("baseline", forType: .string)

        var frontmost: NSRunningApplication = NSRunningApplication.current
        var posted = false
        let switchedCenter = SelectionCenter(
            configuration: SelectionCenter.Configuration(timeout: 0.2, excludedBundleIDs: [], pasteboard: board),
            rules: AppRules.none.overriding { _ in
                AppRule(capture: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true))
            }
        )
        switchedCenter.frontmostAppProvider = { frontmost }
        switchedCenter.cursorProvider = { .beam }
        switchedCenter.overlayChecker = { _ in false }
        switchedCenter.inspectProvider = { _, _ in AXElementInspector.Target(role: "AXGroup", selectedText: "") }
        switchedCenter.waitForModifiersProvider = { frontmost = OtherApp() }
        switchedCenter.postKeyProvider = { _, _ in posted = true }

        let targetChangedOutcome = await switchedCenter.capture(in: .current)
        XCTAssertFalse(posted)
        XCTAssertEqual(targetChangedOutcome, .failed(.targetChanged))

        var overlayActive = false
        let overlayCenter = SelectionCenter(
            configuration: SelectionCenter.Configuration(timeout: 0.2, excludedBundleIDs: [], pasteboard: board),
            rules: AppRules.none.overriding { _ in
                AppRule(capture: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true))
            }
        )
        overlayCenter.frontmostAppProvider = { .current }
        overlayCenter.cursorProvider = { .beam }
        overlayCenter.overlayChecker = { _ in overlayActive }
        overlayCenter.inspectProvider = { _, _ in AXElementInspector.Target(role: "AXGroup", selectedText: "") }
        overlayCenter.waitForModifiersProvider = { overlayActive = true }
        overlayCenter.postKeyProvider = { _, _ in posted = true }

        let overlayOutcome = await overlayCenter.capture(in: .current)
        XCTAssertFalse(posted)
        XCTAssertEqual(overlayOutcome, .blocked(.overlayActive))
    }

    func testCopyRejectsSelectionChangedDuringActivation() async {
        final class SourceApp: NSRunningApplication, @unchecked Sendable {
            override var processIdentifier: pid_t { 99999 }
            override var bundleIdentifier: String? { "com.example.Source" }
            override var activationPolicy: NSApplication.ActivationPolicy { .regular }
            override var isTerminated: Bool { false }
        }

        let board = NSPasteboard(name: .init("com.openselection.tests.copy-activate.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("Original", forType: .string)

        let source = SourceApp()
        var current = true
        var posted = false
        let center = SelectionCenter(configuration: SelectionCenter.Configuration(pasteboard: board))
        center.frontmostAppProvider = { source }
        center.appActivator = { _ in }
        center.targetActiveChecker = { _ in
            current = false
            return true
        }
        center.overlayChecker = { _ in false }
        center.postKeyProvider = { _, _ in posted = true }

        do {
            try await center.copy(
                in: source,
                options: CopyOptions(timeout: 0.1, shouldProceed: { current })
            )
            XCTFail("A stale selection must not trigger Copy")
        } catch OpenSelectionError.targetUnavailable {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertFalse(posted)
        XCTAssertEqual(board.string(forType: .string), "Original")
    }

    func testCopyRefusesDifferentForegroundApplicationWithoutActivatingSource() async {
        final class SourceApp: NSRunningApplication, @unchecked Sendable {
            override var processIdentifier: pid_t { 99999 }
            override var bundleIdentifier: String? { "com.example.Source" }
            override var activationPolicy: NSApplication.ActivationPolicy { .regular }
            override var isTerminated: Bool { false }
        }
        final class OtherApp: NSRunningApplication, @unchecked Sendable {
            override var processIdentifier: pid_t { 88888 }
            override var bundleIdentifier: String? { "com.example.Other" }
            override var activationPolicy: NSApplication.ActivationPolicy { .regular }
            override var isTerminated: Bool { false }
        }

        let board = NSPasteboard(name: .init("com.openselection.tests.copy-other.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("Original", forType: .string)

        let source = SourceApp()
        let other = OtherApp()
        var activated = false
        var posted = false
        let center = SelectionCenter(configuration: SelectionCenter.Configuration(pasteboard: board))
        center.frontmostAppProvider = { other }
        center.appActivator = { _ in activated = true }
        center.targetActiveChecker = { _ in true }
        center.overlayChecker = { _ in false }
        center.postKeyProvider = { _, _ in posted = true }

        do {
            try await center.copy(in: source, options: CopyOptions(timeout: 0.1))
            XCTFail("Copy must not switch back to an unrelated app")
        } catch OpenSelectionError.targetUnavailable {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertFalse(activated)
        XCTAssertFalse(posted)
        XCTAssertEqual(board.string(forType: .string), "Original")
    }

    func testCopyPostWriteTargetChangedDoesNotRollBackClipboard() async {
        final class SourceApp: NSRunningApplication, @unchecked Sendable {
            override var processIdentifier: pid_t { 99999 }
            override var bundleIdentifier: String? { "com.example.Source" }
            override var activationPolicy: NSApplication.ActivationPolicy { .regular }
            override var isTerminated: Bool { false }
        }
        final class OtherApp: NSRunningApplication, @unchecked Sendable {
            override var processIdentifier: pid_t { 88888 }
            override var bundleIdentifier: String? { "com.example.Other" }
            override var activationPolicy: NSApplication.ActivationPolicy { .regular }
            override var isTerminated: Bool { false }
        }

        let board = NSPasteboard(name: .init("com.openselection.tests.copy-postwrite.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("Original", forType: .string)

        let source = SourceApp()
        let other = OtherApp()
        var frontmost: NSRunningApplication = source
        var posted = false
        let center = SelectionCenter(configuration: SelectionCenter.Configuration(pasteboard: board))
        center.frontmostAppProvider = { frontmost }
        center.appActivator = { _ in }
        center.targetActiveChecker = { _ in true }
        center.overlayChecker = { _ in false }
        center.postKeyProvider = { _, _ in
            posted = true
            board.clearContents()
            board.setString("Copied from app", forType: .string)
            frontmost = other
        }

        do {
            try await center.copy(in: source, options: CopyOptions(timeout: 0.1))
            XCTFail("Expected targetUnavailable when foreground app changed after Copy")
        } catch OpenSelectionError.targetUnavailable {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertTrue(posted)
        XCTAssertEqual(board.string(forType: .string), "Copied from app")
    }

    func testCanPasteRespectsOrBypassesBuiltInDenyList() async {
        final class TerminalApp: NSRunningApplication, @unchecked Sendable {
            override var processIdentifier: pid_t { 77777 }
            override var bundleIdentifier: String? { "com.apple.Terminal" }
            override var isTerminated: Bool { false }
        }

        let center = SelectionCenter()
        center.pasteAvailabilityProbe = PasteAvailabilityProbe(lookup: { _ in true })

        let respecting = await center.canPaste(in: TerminalApp(), respectingPolicy: true)
        XCTAssertEqual(respecting, false)

        let ignoring = await center.canPaste(in: TerminalApp(), respectingPolicy: false)
        XCTAssertEqual(ignoring, true)
    }

    func testAppRuleIsBrowserOverridesStaticCatalogForCopyEvidence() {
        let target = AXElementInspector.Target(role: "AXGroup")
        let nonBrowserEvidence = SelectionRetrievalCoordinator.copyEvidence(
            .keyboardCopy,
            target: target,
            cursor: .unknown,
            bundleID: "com.example.custom-fork",
            isBrowser: false
        )
        XCTAssertNil(nonBrowserEvidence)

        let browserEvidence = SelectionRetrievalCoordinator.copyEvidence(
            .keyboardCopy,
            target: target,
            cursor: .unknown,
            bundleID: "com.example.custom-fork",
            isBrowser: true
        )
        XCTAssertEqual(browserEvidence?.kind, .browserCursorUnknown)

        var config = InternalConfiguration.default
        config.pasteboardCopyTimeout = 0.25
        config.multiProcessCopyTimeout = 0.4
        XCTAssertEqual(
            PasteboardCopyEngine.pollingTimeout(
                for: "com.example.custom-fork",
                isBrowser: true,
                configuration: config
            ),
            0.4
        )
        XCTAssertEqual(
            PasteboardCopyEngine.pollingTimeout(
                for: "com.example.custom-fork",
                isBrowser: false,
                configuration: config
            ),
            0.25
        )
        XCTAssertEqual(
            PasteboardCopyEngine.pollingTimeout(
                for: "com.google.Chrome",
                isBrowser: false,
                configuration: config
            ),
            0.25
        )
    }

    func testCapturePreservesAppRuleIsBrowserOverride() async {
        final class CustomForkApp: NSRunningApplication, @unchecked Sendable {
            override var processIdentifier: pid_t { 76543 }
            override var bundleIdentifier: String? { "com.example.custom-fork" }
            override var activationPolicy: NSApplication.ActivationPolicy { .regular }
            override var isTerminated: Bool { false }
        }

        let board = NSPasteboard(name: .init("com.openselection.tests.isbrowser.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }

        let rtfdItem = NSPasteboardItem()
        rtfdItem.setData(Data([0x00]), forType: NSPasteboard.PasteboardType("public.rtfd"))
        board.writeObjects([rtfdItem])

        let fork = CustomForkApp()
        let rules = AppRules.none.overriding { app in
            guard app.bundleID == "com.example.custom-fork" else { return nil }
            return AppRule(
                capture: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true),
                isBrowser: true
            )
        }
        let center = SelectionCenter(
            configuration: SelectionCenter.Configuration(timeout: 0.05, excludedBundleIDs: [], pasteboard: board),
            rules: rules
        )
        center.frontmostAppProvider = { fork }
        center.cursorProvider = { .unknown }
        center.overlayChecker = { _ in false }
        center.menuStateProvider = { _ in .disabled }
        center.inspectProvider = { _, _ in
            AXElementInspector.Target(role: "AXGroup", selectedText: "")
        }

        // With isBrowser preserved through SelectionCenter.captureInternal, the passive
        // evidence gate accepts cursor == .unknown as .browserCursorUnknown (weak evidence)
        // and proceeds to the injected menu gate (.copyBlocked) instead of rejecting
        // with .copyEvidenceMissing.
        let browserOutcome = await center.capture(in: fork, passive: true)
        XCTAssertEqual(browserOutcome, .blocked(.copyBlocked))

        let nonBrowserRules = AppRules.none.overriding { app in
            guard app.bundleID == "com.example.custom-fork" else { return nil }
            return AppRule(
                capture: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true),
                isBrowser: false
            )
        }
        let nonBrowserCenter = SelectionCenter(
            configuration: SelectionCenter.Configuration(timeout: 0.05, excludedBundleIDs: [], pasteboard: board),
            rules: nonBrowserRules
        )
        nonBrowserCenter.frontmostAppProvider = { fork }
        nonBrowserCenter.cursorProvider = { .unknown }
        nonBrowserCenter.overlayChecker = { _ in false }
        nonBrowserCenter.menuStateProvider = { _ in .disabled }
        nonBrowserCenter.inspectProvider = { _, _ in
            AXElementInspector.Target(role: "AXGroup", selectedText: "")
        }
        let nonBrowserOutcome = await nonBrowserCenter.capture(in: fork, passive: true)
        XCTAssertEqual(nonBrowserOutcome, .blocked(.copyEvidenceMissing))
    }
}
