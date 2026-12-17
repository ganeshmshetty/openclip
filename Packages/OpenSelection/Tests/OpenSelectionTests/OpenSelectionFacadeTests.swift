import AppKit
import OpenSelectionCore
import os
import XCTest
@testable import OpenSelection

@MainActor
final class OpenSelectionFacadeTests: XCTestCase {
    func testSelectionCenterConfigurationDefaults() {
        let config = SelectionCenter.Configuration.default
        XCTAssertEqual(config.axReadTimeout, 0.5)
        XCTAssertEqual(config.axMaxConcurrentInspects, 4)
        XCTAssertEqual(config.pasteboardCopyTimeout, 0.25)
        XCTAssertEqual(config.multiProcessCopyTimeout, 0.4)
        XCTAssertEqual(config.lateCopyGrace, 0.25)
        XCTAssertEqual(config.pasteboard, .general)
        XCTAssertTrue(config.transientMarkers)
        XCTAssertEqual(config.restoreDelay, 0.25)
        XCTAssertEqual(config.pasteProbeTimeout, 0.4)
        XCTAssertEqual(config.pasteProbeMaxConcurrent, 4)
        XCTAssertFalse(config.enrichRichContent)
        XCTAssertEqual(config.maxTextLength, 10_485_760)
        XCTAssertEqual(config.excludedBundleIDs, AppRules.defaultExcludedBundleIDs)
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

        let plainOnly = selection.toSelection(app: TargetApp(bundleID: "com.apple.Safari"), formats: .text, traceID: 1)
        XCTAssertTrue(plainOnly.text.contains("\n"))
        XCTAssertNil(plainOnly.rich)
        XCTAssertEqual(plainOnly.source, .accessibility)

        let rich = selection.toSelection(app: TargetApp(bundleID: "com.apple.Safari"), formats: .rich, traceID: 2)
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

        let outcome = await centerA.capture(in: .current, mode: .accessibilityOnly)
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
        let result: String = try await center.withPasteboard(priority: .userAction, concealed: true) { pb in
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
            for await _ in center.events(on: [.drag]) {
                break
            }
        }
        try? await Task.sleep(for: .milliseconds(20))
        task.cancel()
        _ = await task.value
    }

    func testSelectionCenterCaptureModesAccessibilityAutomaticExplicit() async {
        let center = SelectionCenter(
            configuration: SelectionCenter.Configuration(excludedBundleIDs: []),
            rules: .none
        )
        center.inspectProvider = { _, _ in
            AXElementInspector.Target(role: "AXTextField", selectedText: "selected text")
        }

        for mode: CaptureMode in [.accessibilityOnly, .automatic, .explicit] {
            let outcome = await center.capture(in: .current, mode: mode, formats: .text)
            if case .selected(let selection) = outcome {
                XCTAssertEqual(selection.text, "selected text", "Expected text for mode \(mode)")
                XCTAssertEqual(selection.source, .accessibility)
            } else {
                XCTFail("Expected selected outcome for mode \(mode), got \(outcome)")
            }
        }

        let copyOnlyCenter = SelectionCenter(
            configuration: SelectionCenter.Configuration(excludedBundleIDs: []),
            rules: AppRules.none.overriding { _ in
                AppRule(capture: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true))
            }
        )
        copyOnlyCenter.inspectProvider = { _, _ in
            XCTFail("Copy-only rule under accessibilityOnly mode must block before AX inspection")
            return AXElementInspector.Target()
        }
        let blocked = await copyOnlyCenter.capture(in: .current, mode: .accessibilityOnly)
        XCTAssertEqual(blocked, .blocked(.copyBlocked))
    }

    func testSelectionCenterTargetProbeRespectsRuleAllowsPasteOverride() async {
        let center = SelectionCenter(
            configuration: SelectionCenter.Configuration(
                axReadTimeout: 0.05,
                pasteProbeTimeout: 0.05,
                excludedBundleIDs: []
            ),
            rules: AppRules.none.overriding { _ in AppRule(allowsPaste: false) }
        )
        let target = await center.target(for: .current)
        XCTAssertEqual(target.canPaste, false)
    }

    func testConvenienceOpenSelectionEntryPointExecutesCleanly() async {
        _ = await OpenSelection.selection(in: .current, mode: .accessibilityOnly)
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

        let overridden = captured.toSelection(app: app, formats: .text, isEditable: false, traceID: nil)
        XCTAssertFalse(overridden.isEditable)

        let fallback = captured.toSelection(app: app, formats: .text, isEditable: nil, traceID: nil)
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

        let outcome = await center.capture(in: .current, mode: .explicit, formats: .rich)
        XCTAssertEqual(outcome, .empty)
    }
}
