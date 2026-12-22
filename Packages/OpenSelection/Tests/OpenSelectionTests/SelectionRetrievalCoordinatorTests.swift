import XCTest
import ApplicationServices
import CoreGraphics
import OpenSelectionCore
@testable import OpenSelection

private typealias AppIdentity = TargetApp
private typealias SelectionConfiguration = InternalConfiguration
private typealias SelectionResult = CapturedSelection
private typealias SelectionGatePolicy = SelectionGate
private typealias CursorClass = SelectionCursor
private typealias SelectionReadOptions = InternalReadOptions

private struct AppPolicyContext: Sendable {
    var rule: AppRule
    var gate: SelectionGate

    init(
        retrievalMode: InternalStrategy = .axTextControl,
        gate: SelectionGate = .default,
        isDisabled: Bool = false
    ) {
        let capture: CapturePolicy
        switch retrievalMode {
        case .axTextControl, .axWebArea, .browserScript:
            capture = CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false)
        case .keyboardCopy:
            capture = CapturePolicy(allowed: [.keyboardCopy], preferCopy: true)
        case .menuCopy:
            capture = CapturePolicy(allowed: [.menuCopy], preferCopy: true)
        case .officeScript:
            capture = CapturePolicy(allowed: [.script, .accessibility, .keyboardCopy], preferCopy: false)
        }
        self.rule = AppRule(capture: capture, isDisabled: isDisabled)
        self.gate = gate
    }

    init(_ rule: AppRule, gate: SelectionGate = .default) {
        self.rule = rule
        self.gate = gate
    }

    static let `default` = AppPolicyContext()
}

private extension TargetApp {
    init(bundleIdentifier: String? = nil, localizedName: String? = nil, processIdentifier: pid_t? = nil) {
        self.init(bundleID: bundleIdentifier, name: localizedName, pid: processIdentifier)
    }
}

private extension SelectionRetrievalCoordinator {
    func retrieveResponse(
        for app: TargetApp = TargetApp(),
        policy: AppPolicyContext = .default,
        cursor: SelectionCursor = .unknown,
        options: InternalReadOptions = .default
    ) async -> InternalReadResponse {
        await retrieveResponse(for: app, rule: policy.rule, gate: policy.gate, cursor: cursor, options: options)
    }

    func retrieveDetails(
        for app: TargetApp = TargetApp(),
        policy: AppPolicyContext = .default,
        cursor: SelectionCursor = .unknown,
        isSelectAll: Bool = false,
        allowCopyFallback: Bool = true,
        requireCopyEvidence: Bool = true,
        trigger: TriggerSource = .programmatic
    ) async -> (result: CapturedSelection?, isEditable: Bool) {
        let options = InternalReadOptions(
            trigger: trigger,
            isSelectAll: isSelectAll,
            copyFallback: allowCopyFallback ? .automatic : .disabled,
            requireCopyEvidence: requireCopyEvidence
        )
        let response = await retrieveResponse(for: app, rule: policy.rule, gate: policy.gate, cursor: cursor, options: options)
        return (response.result, response.isEditable)
    }

    func retrieve(
        for app: TargetApp = TargetApp(),
        policy: AppPolicyContext = .default,
        cursor: SelectionCursor = .unknown,
        isSelectAll: Bool = false,
        allowCopyFallback: Bool = true,
        requireCopyEvidence: Bool = true,
        trigger: TriggerSource = .programmatic
    ) async -> CapturedSelection? {
        await retrieveDetails(
            for: app,
            policy: policy,
            cursor: cursor,
            isSelectAll: isSelectAll,
            allowCopyFallback: allowCopyFallback,
            requireCopyEvidence: requireCopyEvidence,
            trigger: trigger
        ).result
    }
}

final class SelectionRetrievalCoordinatorTests: XCTestCase {

    private static func textFieldTarget(
        selectedText: String? = nil,
        role: String = "AXTextField",
        bounds: CGRect? = nil
    ) -> AXElementInspector.Target {
        AXElementInspector.Target(
            focusedApp: nil,
            focusedElement: nil,
            role: role,
            subRole: nil,
            parentRoles: [],
            containedInRoles: [],
            webArea: nil,
            selectedText: selectedText,
            selectedTextMarkerRange: nil,
            value: nil,
            selectedTextRange: nil,
            bounds: bounds
        )
    }

    /// An app that exposes no usable AX role for its text (custom-drawn editors/terminals):
    /// everything the gate could key off is absent.
    private static func opaqueTarget(containedInRoles: Set<String> = []) -> AXElementInspector.Target {
        AXElementInspector.Target(
            focusedApp: nil,
            focusedElement: nil,
            role: nil,
            subRole: nil,
            parentRoles: [],
            containedInRoles: containedInRoles,
            webArea: nil,
            selectedText: nil,
            selectedTextMarkerRange: nil,
            value: nil,
            selectedTextRange: nil,
            bounds: nil
        )
    }

    private static func webAreaTarget(selectedText: String) -> AXElementInspector.Target {
        AXElementInspector.Target(
            focusedApp: nil,
            focusedElement: nil,
            role: "AXWebArea",
            subRole: nil,
            parentRoles: ["AXGroup"],
            containedInRoles: ["AXGroup"],
            webArea: nil,
            selectedText: selectedText,
            selectedTextMarkerRange: nil,
            value: nil,
            selectedTextRange: nil,
            bounds: nil
        )
    }

    /// A web-area-style target whose only AX selection signal is a non-nil (but opaque)
    /// `AXSelectedTextMarkerRange`, as Electron/web canvases report with nothing selected.
    private static func markerRangeTarget() -> AXElementInspector.Target {
        AXElementInspector.Target(
            focusedApp: nil,
            focusedElement: nil,
            role: "AXWebArea",
            subRole: nil,
            parentRoles: ["AXGroup"],
            containedInRoles: ["AXGroup"],
            webArea: nil,
            selectedText: "",
            selectedTextMarkerRange: NSObject(),
            value: nil,
            selectedTextRange: nil,
            bounds: nil
        )
    }

    /// A web-area-style target whose only selection signal is a marker range that resolved to text.
    private static func markerTextTarget(_ text: String) -> AXElementInspector.Target {
        AXElementInspector.Target(
            focusedApp: nil,
            focusedElement: nil,
            role: "AXWebArea",
            subRole: nil,
            parentRoles: [],
            containedInRoles: [],
            webArea: nil,
            selectedText: "",
            selectedTextMarkerRange: NSObject(),
            selectedMarkerText: text,
            value: nil,
            selectedTextRange: nil,
            bounds: nil
        )
    }

    /// A target whose only possible evidence is an `AXSelectedTextRange` of `length` code units.
    /// Length 0 models a collapsed caret (Figma on its canvas); positive length models a real
    /// text selection.
    private static func rangeTarget(length: Int) -> AXElementInspector.Target {
        var cfRange = CFRange(location: 0, length: length)
        let value = AXValueCreate(.cfRange, &cfRange)
        return AXElementInspector.Target(
            focusedApp: nil,
            focusedElement: nil,
            role: nil,
            subRole: nil,
            parentRoles: [],
            containedInRoles: [],
            webArea: nil,
            selectedText: nil,
            selectedTextMarkerRange: nil,
            value: nil,
            selectedTextRange: value,
            bounds: nil
        )
    }

    // MARK: - Gate

    func testGateSkipsButtonRole() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "button text", role: "AXButton") }
        )
        let policy = AppPolicyContext(retrievalMode: .axTextControl, gate: .default)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertNil(result)
    }

    func testGateAllowsButtonRoleInsideWebArea() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: {
                AXElementInspector.Target(
                    focusedApp: nil,
                    focusedElement: nil,
                    role: "AXButton",
                    subRole: nil,
                    parentRoles: ["AXWebArea"],
                    containedInRoles: ["AXWebArea"],
                    webArea: nil,
                    selectedText: "button text inside web",
                    selectedTextMarkerRange: nil,
                    value: nil,
                    selectedTextRange: nil,
                    bounds: nil
                )
            }
        )
        let policy = AppPolicyContext(retrievalMode: .axTextControl, gate: .default)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "button text inside web")
    }

    func testUnknownCursorProceedsEvenWhenNotAllowed() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "proceed") }
        )
        let policy = AppPolicyContext(
            retrievalMode: .axTextControl,
            gate: SelectionGatePolicy(allowedCursors: [.beam])
        )
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "proceed")
    }

    func testDisallowedCursorBlocksRetrieval() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "blocked") }
        )
        let policy = AppPolicyContext(
            retrievalMode: .axTextControl,
            gate: SelectionGatePolicy(allowedCursors: [.beam])
        )
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .arrow
        )
        XCTAssertNil(result)
    }

    // MARK: - Modes

    func testAXTextControlReturnsTextFromFixtureTarget() async {
        let bounds = CGRect(x: 1, y: 2, width: 30, height: 4)
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "hello", bounds: bounds) }
        )
        let policy = AppPolicyContext(retrievalMode: .axTextControl)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "hello")
        XCTAssertEqual(result?.bounds, bounds)
    }

    func testAXWebAreaReturnsTextFromFixtureTarget() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.webAreaTarget(selectedText: "web text") }
        )
        let policy = AppPolicyContext(retrievalMode: .axWebArea)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "web text")
    }

    func testAXWebAreaSettleRetryReInspectsUntilTextSettles() async {
        final class InspectCallCount: @unchecked Sendable { var value = 0 }
        let calls = InspectCallCount()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: {
                calls.value += 1
                if calls.value <= 2 {
                    return Self.webAreaTarget(selectedText: "")
                }
                return Self.webAreaTarget(selectedText: "settled web text")
            },
            copyCapture: { _ in nil }
        )
        let policy = AppPolicyContext(retrievalMode: .axWebArea)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "settled web text")
        XCTAssertGreaterThan(calls.value, 2)
    }

    func testBrowserModeUsesWebAreaSelection() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.webAreaTarget(selectedText: "web selection") }
        )
        let policy = AppPolicyContext(retrievalMode: .axWebArea)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.Safari"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "web selection")
    }

    func testBrowserModeNilFallsBackToKeyboardCopy() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { _ in SelectionResult(text: "copy fallback") }
        )
        let policy = AppPolicyContext(retrievalMode: .axWebArea)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.Safari"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "copy fallback")
    }

    private actor CopyCallTracker {
        var copyInvoked = false
        func recordCopy() { copyInvoked = true }
    }

    func testAllowCopyFallbackFalseSkipsCopyCapture() async {
        let tracker = CopyCallTracker()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { _ in
                await tracker.recordCopy()
                return SelectionResult(text: "should not be called")
            }
        )
        let policy = AppPolicyContext(retrievalMode: .axWebArea)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.openai.codex"),
            policy: policy,
            cursor: .unknown,
            allowCopyFallback: false
        )
        XCTAssertNil(result)
        let invoked = await tracker.copyInvoked
        XCTAssertFalse(invoked, "copyCapture must not be invoked when allowCopyFallback is false")
    }

    /// A copy-only app must not be left with an empty cascade when the overlay gate disallows the
    /// synthetic copy: it degrades to the (event-free) AX reads instead of returning nil, so the
    /// popup still appears. Regression: the Dock's always-on window tripped the gate and stripped
    /// the only strategy.
    func testKeyboardCopyOnlyAppDegradesToAXWhenCopyFallbackDisallowed() async {
        let tracker = CopyCallTracker()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "ax fallback text") },
            copyCapture: { _ in
                await tracker.recordCopy()
                return SelectionResult(text: "should not be called")
            }
        )
        let policy = AppPolicyContext(retrievalMode: .keyboardCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "abnerworks.Typora"),
            policy: policy,
            cursor: .unknown,
            allowCopyFallback: false
        )
        XCTAssertEqual(result?.text, "ax fallback text")
        let invoked = await tracker.copyInvoked
        XCTAssertFalse(invoked, "the AX-only degradation must not post a synthetic copy")
    }

    @MainActor
    func testCopyOnlyRuleFallsBackToAXWhenDeferredGateBlocksCopy() async {
        for capabilities: CaptureCapabilities in [[.keyboardCopy], [.menuCopy]] {
            for status: InternalReadStatus in [.overlayActive, .pasteboardDenied, .slowPasteboard] {
                let tracker = CopyCallTracker()
                let coordinator = SelectionRetrievalCoordinator(
                    inspect: { Self.textFieldTarget(selectedText: "AX text available") },
                    copyCapture: { _ in
                        await tracker.recordCopy()
                        return SelectionResult(text: "copy should not run", strategy: .keyboardCopy)
                    }
                )
                let response = await coordinator.retrieveResponse(
                    for: AppIdentity(bundleIdentifier: "com.example.copyonly"),
                    rule: AppRule(capture: CapturePolicy(allowed: capabilities, preferCopy: true)),
                    gate: .default,
                    cursor: .unknown,
                    copyFallbackGate: { .blocked(status) }
                )
                XCTAssertEqual(response.result?.text, "AX text available", "\(capabilities) \(status)")
                XCTAssertEqual(response.status, .selection, "\(capabilities) \(status)")
                let invoked = await tracker.copyInvoked
                XCTAssertFalse(invoked, "blocked deferred copy gate must not invoke copy for \(capabilities) \(status)")
            }
        }
    }

    @MainActor
    func testCopyOnlyRuleFallsBackToAXWebAreaWhenDeferredGateBlocksCopy() async {
        let tracker = CopyCallTracker()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.webAreaTarget(selectedText: "AX web text") },
            copyCapture: { _ in
                await tracker.recordCopy()
                return SelectionResult(text: "copy should not run", strategy: .menuCopy)
            }
        )
        let response = await coordinator.retrieveResponse(
            for: AppIdentity(bundleIdentifier: "com.example.copyonly"),
            rule: AppRule(capture: CapturePolicy(allowed: [.menuCopy], preferCopy: true)),
            gate: .lenient,
            cursor: .unknown,
            copyFallbackGate: { .blocked(.overlayActive) }
        )
        XCTAssertEqual(response.result?.text, "AX web text")
        XCTAssertEqual(response.status, .selection)
        let invoked = await tracker.copyInvoked
        XCTAssertFalse(invoked)
    }

    func testRetrieveDetailsIdentifiesEditableTextControl() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil, role: "AXTextField") },
            copyCapture: { _ in nil }
        )
        let outcome = await coordinator.retrieveDetails(
            for: AppIdentity(bundleIdentifier: "com.openai.codex"),
            policy: AppPolicyContext.default,
            cursor: CursorClass.unknown,
            allowCopyFallback: false
        )
        XCTAssertNil(outcome.result)
        XCTAssertTrue(outcome.isEditable, "AXTextField must be identified as editable context")
    }


    // MARK: - Copy modes

    func testMenuCopyProceedsWithoutConfirmedSelection() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { _ in SelectionResult(text: "captured via menu copy") }
        )
        let policy = AppPolicyContext(retrievalMode: .menuCopy, gate: .default)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.Terminal"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "captured via menu copy")
    }

    func testMenuCopyStartsAtMenuCopyEvenWhenAXTextAvailable() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "ax text") },
            copyCapture: { _ in SelectionResult(text: "captured via menu copy") }
        )
        let policy = AppPolicyContext(retrievalMode: .menuCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.Terminal"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "captured via menu copy")
    }

    func testKeyboardCopyStartsAtKeyboardCopyEvenWhenAXTextAvailable() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "ax text") },
            copyCapture: { _ in SelectionResult(text: "captured keyboard copy") }
        )
        let policy = AppPolicyContext(retrievalMode: .keyboardCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.sublimetext.3"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "captured keyboard copy")
    }

    /// On the first touch after a target app was idle, its AX state can lag the gesture that just
    /// made the selection: the inspect resolves the text-control role but `AXSelectedText` reads
    /// empty, so the verdict degrades to weak `ax-text-control`. The settle retries must re-inspect
    /// until the lagging read turns into strong `ax-selected-text` evidence. Regression: the first
    /// selection after idle in a terminal/copy app produced no popup, immediate repeats worked.
    func testLaggingTextControlEvidenceSettlesIntoStrongEvidence() async {
        final class InspectCounter: @unchecked Sendable { var calls = 0 }
        let counter = InspectCounter()
        final class EvidenceBox: @unchecked Sendable { var evidence: CopyEvidence? }
        let box = EvidenceBox()
        let configuration = SelectionConfiguration(evidenceSettleInterval: 0.001, evidenceSettleMaxRetries: 4)
        let coordinator = SelectionRetrievalCoordinator(
            configuration: configuration,
            inspect: { _, _ in
                counter.calls += 1
                // Cold on the first inspect (role resolved, selection not yet), warm afterwards.
                return counter.calls == 1
                    ? Self.textFieldTarget(role: "AXTextArea")
                    : Self.textFieldTarget(selectedText: "settled text", role: "AXTextArea")
            },
            copyCapture: { request in
                box.evidence = request.evidence
                return SelectionResult(text: "captured settled text")
            }
        )
        let policy = AppPolicyContext(retrievalMode: .keyboardCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.sublimetext.3"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "captured settled text")
        XCTAssertEqual(box.evidence?.kind.rawValue, "ax-selected-text")
        XCTAssertEqual(box.evidence?.strength, .strong)
        XCTAssertEqual(counter.calls, 2, "the settle retry must stop at the first stronger verdict")
    }

    /// A target whose AX state never confirms the selection keeps the original weak verdict after
    /// a bounded number of settle retries — no infinite polling, and no downgrade to refusal.
    func testUnconfirmedTextControlEvidenceKeepsWeakVerdictAfterBoundedRetries() async {
        final class InspectCounter: @unchecked Sendable { var calls = 0 }
        let counter = InspectCounter()
        final class EvidenceBox: @unchecked Sendable { var evidence: CopyEvidence? }
        let box = EvidenceBox()
        let configuration = SelectionConfiguration(evidenceSettleInterval: 0.001, evidenceSettleMaxRetries: 2)
        let coordinator = SelectionRetrievalCoordinator(
            configuration: configuration,
            inspect: { _, _ in
                counter.calls += 1
                return Self.textFieldTarget(role: "AXTextArea")
            },
            copyCapture: { request in
                box.evidence = request.evidence
                return SelectionResult(text: "captured anyway")
            }
        )
        let policy = AppPolicyContext(retrievalMode: .keyboardCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.sublimetext.3"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "captured anyway")
        XCTAssertEqual(box.evidence?.kind.rawValue, "ax-text-control")
        XCTAssertEqual(box.evidence?.strength, .weak)
        XCTAssertEqual(counter.calls, 3, "one initial inspect plus exactly evidenceSettleMaxRetries retries")
    }

    func testNestedEditableCellCanSettleSelectionInsideCollection() async {
        final class InspectCounter: @unchecked Sendable { var calls = 0 }
        final class EvidenceBox: @unchecked Sendable { var evidence: CopyEvidence? }
        let counter = InspectCounter()
        let box = EvidenceBox()
        let configuration = SelectionConfiguration(evidenceSettleInterval: 0.001, evidenceSettleMaxRetries: 1)
        let coordinator = SelectionRetrievalCoordinator(
            configuration: configuration,
            inspect: { _, _ in
                counter.calls += 1
                return AXElementInspector.Target(
                    role: "AXTextField",
                    containedInRoles: ["AXTable", "AXCollection"],
                    selectedText: counter.calls > 1 ? "cell text" : nil
                )
            },
            copyCapture: { request in
                box.evidence = request.evidence
                return SelectionResult(text: "captured cell text")
            }
        )

        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.example.table-editor"),
            policy: AppPolicyContext(retrievalMode: .keyboardCopy),
            cursor: .unknown
        )

        XCTAssertEqual(result?.text, "captured cell text")
        XCTAssertEqual(counter.calls, 2, "nested editable control should be re-inspected for lagging selection")
        XCTAssertEqual(box.evidence?.kind.rawValue, "ax-selected-text")
        XCTAssertEqual(box.evidence?.strength, .strong)
    }

    /// App identity never waives the evidence requirement. Opaque surfaces require an explicit
    /// caller opt-out because AX cannot establish that their current selection is text.
    func testCopyFallbackAppStillRequiresEvidence() async {
        let tracker = CopyCallTracker()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.opaqueTarget() },
            copyCapture: { _ in
                await tracker.recordCopy()
                return SelectionResult(text: "should not be called")
            }
        )
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.microsoft.onenote.mac"),
            policy: AppPolicyContext.default,
            cursor: .unknown
        )
        XCTAssertNil(result)
        let invoked = await tracker.copyInvoked
        XCTAssertFalse(invoked)
    }

    /// The evidence gate must still protect custom-drawn web canvases (e.g. Figma object drags)
    /// from a spurious ⌘C. Figma is Electron, so its inspect target sits inside an AXWebArea; the
    /// absence of a text-selection signal keeps the copy strategy blocked.
    func testNonCopyFallbackAppStillRequiresEvidence() async {
        let tracker = CopyCallTracker()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.opaqueTarget(containedInRoles: ["AXWebArea"]) },
            copyCapture: { _ in
                await tracker.recordCopy()
                return SelectionResult(text: "should not be called")
            }
        )
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.figma.Desktop"),
            policy: AppPolicyContext.default,
            cursor: .unknown
        )
        XCTAssertNil(result)
        let invoked = await tracker.copyInvoked
        XCTAssertFalse(invoked, "the evidence gate must still block the copy for web-canvas apps")
    }

    /// Structural absence is not proof of a text selection, even for opaque native surfaces.
    func testOpaqueNativeAppWithoutTextSurfaceRequiresExplicitOptOut() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.opaqueTarget() },
            copyCapture: { _ in SelectionResult(text: "canvas selection") }
        )
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.example.someopaquecanvas"),
            policy: AppPolicyContext.default,
            cursor: .unknown
        )
        XCTAssertNil(result)

        let explicitResult = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.example.someopaquecanvas"),
            policy: AppPolicyContext.default,
            cursor: .unknown,
            requireCopyEvidence: false
        )
        XCTAssertEqual(explicitResult?.text, "canvas selection")
    }

    /// A drag across a Photos grid or Mail list selects items, not text. Row/container roles must
    /// block weak contextual evidence such as an I-beam cursor.
    func testItemSelectionSurfaceStillRequiresEvidence() async {
        let tracker = CopyCallTracker()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.opaqueTarget(containedInRoles: ["AXList"]) },
            copyCapture: { _ in
                await tracker.recordCopy()
                return SelectionResult(text: "should not be called")
            }
        )
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.example.someopaquegrid"),
            policy: AppPolicyContext.default,
            cursor: .unknown
        )
        XCTAssertNil(result)
        let invoked = await tracker.copyInvoked
        XCTAssertFalse(invoked, "an item-selection surface must not get a speculative ⌘C")
    }

    /// Regression for issue 159: focused media is a structural item surface, not an opaque text
    /// canvas eligible for speculative copy.
    func testIssue159OpaqueMediaElementMustNotAuthorizeCopy() async {
        let tracker = CopyCallTracker()
        let mediaTarget = AXElementInspector.Target(role: "AXImage")
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { mediaTarget },
            copyCapture: { _ in
                await tracker.recordCopy()
                return nil
            }
        )

        _ = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.example.photos-like-app"),
            policy: .default,
            cursor: .unknown,
            trigger: .doubleClick
        )

        let invoked = await tracker.copyInvoked
        XCTAssertFalse(invoked, "an AXImage target must not receive speculative ⌘C")
    }

    /// Electron/Chromium apps are copy-classified but should read AX first (non-destructively)
    /// before posting ⌘C: accessibility usually sees the selection once it is active.
    func testElectronKeyboardCopyPrefersAXTextOverCopy() async {
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "electron ax text") },
            copyCapture: { _ in
                counter.calls += 1
                return SelectionResult(text: "captured keyboard copy")
            }
        )
        let policy = AppPolicyContext(AppRules.builtIn.rule(for: TargetApp(bundleID: "com.microsoft.VSCode")))
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.microsoft.VSCode"),
            policy: policy,
            cursor: .unknown,
            allowCopyFallback: false
        )
        XCTAssertEqual(result?.text, "electron ax text")
        XCTAssertEqual(counter.calls, 0, "AX read must win over the synthetic copy")
    }

    func testKeyboardCopyHasNoFallbackBelowIt() async {
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { _ in
                counter.calls += 1
                return nil
            }
        )
        let policy = AppPolicyContext(AppRules.builtIn.rule(for: TargetApp(bundleID: "com.microsoft.VSCode")))
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.microsoft.VSCode"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertNil(result)
        XCTAssertEqual(counter.calls, 1)
    }

    func testMenuCopyHasNoFallbackToKeyboardCopy() async {
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { _ in
                counter.calls += 1
                return nil
            }
        )
        let policy = AppPolicyContext(retrievalMode: .menuCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.mitchellh.ghostty"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertNil(result)
        XCTAssertEqual(counter.calls, 1)
    }

    func testCopyCaptureNilReturnsNil() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { _ in nil }
        )
        let policy = AppPolicyContext(AppRules.builtIn.rule(for: TargetApp(bundleID: "com.microsoft.VSCode")))
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.microsoft.VSCode"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertNil(result)
    }

    func testMenuCopyCaptureNilReturnsNil() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { _ in nil }
        )
        let policy = AppPolicyContext(retrievalMode: .menuCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.Terminal"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertNil(result)
    }

    // MARK: - Select-all (⌘A) gating for copy modes

    func testSelectAllMenuCopySkippedOnNonTextElement() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil, role: "AXOutline") },
            copyCapture: { _ in SelectionResult(text: "should not copy rows") }
        )
        let policy = AppPolicyContext(retrievalMode: .menuCopy, gate: .lenient)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.finder"),
            policy: policy,
            cursor: .unknown,
            isSelectAll: true
        )
        XCTAssertNil(result)
    }

    func testSelectAllMenuCopySkippedOnNonTextElementWithoutSelection() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "row text", role: "AXTable") },
            copyCapture: { _ in SelectionResult(text: "should not copy") }
        )
        let policy = AppPolicyContext(retrievalMode: .keyboardCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.mail"),
            policy: policy,
            cursor: .unknown,
            isSelectAll: true
        )
        XCTAssertNil(result)
    }

    func testSelectAllMenuCopyProceedsOnTextElement() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil, role: "AXTextArea") },
            copyCapture: { _ in SelectionResult(text: "captured select-all text") }
        )
        let policy = AppPolicyContext(retrievalMode: .menuCopy, gate: .lenient)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.Terminal"),
            policy: policy,
            cursor: .unknown,
            isSelectAll: true
        )
        XCTAssertEqual(result?.text, "captured select-all text")
    }

    func testSelectAllProceedsOnOpaqueRoleWithBeamCursor() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.opaqueTarget() },
            copyCapture: { _ in SelectionResult(text: "captured select-all text") }
        )
        let policy = AppPolicyContext(retrievalMode: .keyboardCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "dev.zed.Zed"),
            policy: policy,
            cursor: .beam,
            isSelectAll: true
        )
        XCTAssertEqual(result?.text, "captured select-all text")
    }

    // MARK: - Copy evidence gate

    func testCopySkippedOnCanvasDragWithoutTextEvidence() async {
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.opaqueTarget(containedInRoles: ["AXWebArea"]) },
            copyCapture: { _ in
                counter.calls += 1
                return SelectionResult(text: "copied object")
            }
        )
        let policy = AppPolicyContext(retrievalMode: .keyboardCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.figma.Desktop"),
            policy: policy,
            cursor: .arrow
        )
        XCTAssertNil(result)
        XCTAssertEqual(counter.calls, 0, "A canvas drag must never post a synthetic ⌘C")
    }

    func testBeamCursorProvidesOnlyWeakCopyEvidence() async {
        final class EvidenceBox: @unchecked Sendable { var evidence: CopyEvidence? }
        let box = EvidenceBox()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.opaqueTarget() },
            copyCapture: { request in
                box.evidence = request.evidence
                return SelectionResult(text: "captured via keyboard copy")
            }
        )
        let policy = AppPolicyContext(retrievalMode: .keyboardCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.figma.Desktop"),
            policy: policy,
            cursor: .beam
        )
        XCTAssertEqual(result?.text, "captured via keyboard copy")
        XCTAssertEqual(box.evidence?.kind.rawValue, "beam-cursor")
        XCTAssertEqual(box.evidence?.strength, .weak)
    }

    func testCopySkippedForAXWebAreaAncestorWithoutSelection() async {
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.opaqueTarget(containedInRoles: ["AXWebArea", "AXGroup"]) },
            copyCapture: { _ in
                counter.calls += 1
                return SelectionResult(text: "copied object")
            }
        )
        let policy = AppPolicyContext(retrievalMode: .keyboardCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.figma.Desktop"),
            policy: policy,
            cursor: .pointingHand
        )
        XCTAssertNil(result)
        XCTAssertEqual(counter.calls, 0, "AXWebArea ancestry alone is not text evidence")
    }

    /// Text-control role can authorize only a weak fallback; the real automatic capture requires
    /// an enabled Copy menu for this verdict regardless of the pointer cursor.
    func testTextControlRoleProvidesWeakEvidenceRegardlessOfCursor() async {
        let policy = AppPolicyContext(retrievalMode: .keyboardCopy)
        for cursor: CursorClass in [.pointingHand, .unknown, .arrow] {
            final class EvidenceBox: @unchecked Sendable { var evidence: CopyEvidence? }
            let box = EvidenceBox()
            let coordinator = SelectionRetrievalCoordinator(
                inspect: { Self.opaqueTarget(containedInRoles: ["AXTextArea"]) },
                copyCapture: { request in
                    box.evidence = request.evidence
                    return SelectionResult(text: "captured via keyboard copy")
                }
            )
            let result = await coordinator.retrieve(
                for: AppIdentity(bundleIdentifier: "com.google.Chrome"),
                policy: policy,
                cursor: cursor
            )
            XCTAssertEqual(result?.text, "captured via keyboard copy", "cursor=\(cursor.rawValue)")
            XCTAssertEqual(box.evidence?.strength, .weak)
        }
    }

    func testCopyEvidenceGateCanBeDisabledForExplicitTriggers() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.opaqueTarget(containedInRoles: ["AXWebArea"]) },
            copyCapture: { _ in SelectionResult(text: "explicit hotkey capture") }
        )
        let policy = AppPolicyContext(retrievalMode: .keyboardCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.figma.Desktop"),
            policy: policy,
            cursor: .arrow,
            requireCopyEvidence: false
        )
        XCTAssertEqual(result?.text, "explicit hotkey capture")
    }

    func testCollapsedCaretRangeIsNotTextEvidence() async {
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.rangeTarget(length: 0) },
            copyCapture: { _ in
                counter.calls += 1
                return SelectionResult(text: "should not copy")
            }
        )
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.figma.Desktop"),
            policy: AppPolicyContext(retrievalMode: .keyboardCopy),
            cursor: .arrow
        )
        XCTAssertNil(result)
        XCTAssertEqual(counter.calls, 0, "A zero-length caret range must not justify ⌘C")
    }

    func testNonEmptyRangeIsTextEvidence() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.rangeTarget(length: 5) },
            copyCapture: { _ in SelectionResult(text: "copied") }
        )
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.figma.Desktop"),
            policy: AppPolicyContext(retrievalMode: .keyboardCopy),
            cursor: .arrow
        )
        XCTAssertEqual(result?.text, "copied")
    }

    func testMarkerRangeAloneIsNotTextEvidence() async {
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.markerRangeTarget() },
            copyCapture: { _ in
                counter.calls += 1
                return SelectionResult(text: "should not copy")
            }
        )
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.figma.Desktop"),
            policy: AppPolicyContext(retrievalMode: .keyboardCopy),
            cursor: .arrow
        )
        XCTAssertNil(result)
        XCTAssertEqual(counter.calls, 0, "A marker range alone must not justify ⌘C")
    }

    /// Figma's canvas reports `cursor = .unknown` (a custom move cursor) alongside an empty marker
    /// range. `.unknown` must NOT count as copy evidence, or an object drag would post ⌘C again.
    func testUnknownCursorOnCanvasIsNotTextEvidence() async {
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.markerRangeTarget() },
            copyCapture: { _ in
                counter.calls += 1
                return SelectionResult(text: "should not copy")
            }
        )
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.figma.Desktop"),
            policy: AppPolicyContext(retrievalMode: .keyboardCopy),
            cursor: .unknown
        )
        XCTAssertNil(result)
        XCTAssertEqual(counter.calls, 0, ".unknown cursor must not justify ⌘C on a canvas")
    }

    // MARK: - Selection-gesture evidence

    final class CopyRequestBox: @unchecked Sendable { var requests: [CopyRequest] = [] }

    private func gestureRetrieve(
        target: AXElementInspector.Target, cursor: CursorClass, trigger: TriggerSource
    ) async -> (SelectionResult?, CopyRequestBox) {
        let box = CopyRequestBox()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { target },
            copyCapture: { request in
                box.requests.append(request)
                return SelectionResult(text: "copied via gesture")
            }
        )
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.anthropic.claudefordesktop"),
            policy: AppPolicyContext(retrievalMode: .keyboardCopy),
            cursor: cursor,
            trigger: trigger
        )
        return (result, box)
    }

    /// An Electron app with no AX tree (Claude before AXManualAccessibility) reports no role at
    /// all and an arrow/custom cursor over its text. A real drag or multi-click must still reach
    /// Copy, gated on an enabled Copy command.
    func testSelectionGestureWithoutAXTreeIsWeakEvidenceRequiringEnabledCopy() async {
        for trigger: TriggerSource in [.dragEnd, .doubleClick, .mouseUp] {
            for cursor: CursorClass in [.arrow, .unknown, .pointingHand] {
                let (result, box) = await gestureRetrieve(target: Self.opaqueTarget(), cursor: cursor, trigger: trigger)
                XCTAssertEqual(result?.text, "copied via gesture", "\(trigger) \(cursor)")
                XCTAssertEqual(box.requests.first?.evidence.kind.rawValue, "selection-gesture:\(trigger.rawValue)")
                XCTAssertEqual(box.requests.first?.evidence.strength, .weak)
                XCTAssertEqual(box.requests.first?.requiresEnabledCopyMenu, true,
                               "gesture evidence must never bypass the Copy-menu gate")
            }
        }
    }

    func testNonGestureTriggersAreNotSelectionEvidence() async {
        for trigger: TriggerSource in [.programmatic, .keyboardShortcut, TriggerSource.mouseHold] {
            let (result, box) = await gestureRetrieve(target: Self.opaqueTarget(), cursor: .arrow, trigger: trigger)
            XCTAssertNil(result, "\(trigger)")
            XCTAssertTrue(box.requests.isEmpty, "\(trigger) is not a completed selection gesture")
        }
    }

    /// A Figma canvas object drag: AX exposes the web area and it reports no selected text.
    /// That contradicts the gesture, so no ⌘C may be posted.
    func testGestureOverExposedWebAreaWithoutSelectionIsNotEvidence() async {
        for target in [Self.opaqueTarget(containedInRoles: ["AXWebArea"]), Self.markerRangeTarget()] {
            for trigger: TriggerSource in [.dragEnd, .doubleClick] {
                let (result, box) = await gestureRetrieve(target: target, cursor: .unknown, trigger: trigger)
                XCTAssertNil(result)
                XCTAssertTrue(box.requests.isEmpty, "a canvas drag must never post a synthetic ⌘C")
            }
        }
    }

    func testGestureOnItemOrImageSurfaceIsNotEvidence() async {
        for target in [Self.opaqueTarget(containedInRoles: ["AXList"]), AXElementInspector.Target(role: "AXImage")] {
            let (result, box) = await gestureRetrieve(target: target, cursor: .arrow, trigger: .doubleClick)
            XCTAssertNil(result)
            XCTAssertTrue(box.requests.isEmpty, "selected objects are not selected text")
        }
    }

    /// A web page can hit-test a text selection to an embedded image/video/canvas while the page
    /// still holds real selected text. An I-beam at the gesture plus a web-area ancestor is valid
    /// weak evidence; the enabled-Copy-menu gate still has to pass before a synthetic ⌘C.
    func testIBeamGestureOnImageInsideWebAreaIsWeakBrowserEvidence() {
        let target = AXElementInspector.Target(
            role: "AXImage",
            containedInRoles: ["AXWebArea", "AXScrollArea"]
        )
        let evidence = SelectionRetrievalCoordinator.copyEvidence(
            .keyboardCopy,
            target: target,
            cursor: .beam,
            bundleID: "com.google.Chrome",
            trigger: .doubleClick
        )
        XCTAssertEqual(evidence?.kind, .beamCursor)
        XCTAssertEqual(evidence?.strength, .weak)

        // The same hit without a text cue, without a web area, or outside a browser stays an
        // object selection, not text.
        XCTAssertNil(SelectionRetrievalCoordinator.copyEvidence(
            .keyboardCopy, target: target, cursor: .arrow,
            bundleID: "com.google.Chrome", trigger: .doubleClick))
        XCTAssertNil(SelectionRetrievalCoordinator.copyEvidence(
            .keyboardCopy,
            target: AXElementInspector.Target(role: "AXImage"),
            cursor: .beam, bundleID: "com.google.Chrome", trigger: .doubleClick))
        XCTAssertNil(SelectionRetrievalCoordinator.copyEvidence(
            .keyboardCopy, target: target, cursor: .beam,
            bundleID: "com.figma.Desktop", trigger: .doubleClick))
        XCTAssertNil(SelectionRetrievalCoordinator.copyEvidence(
            .keyboardCopy, target: target, cursor: .beam,
            bundleID: "com.google.Chrome", trigger: .programmatic))
    }

    func testMarkerTextIsTextEvidence() async {
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.markerTextTarget("resolved web text") },
            copyCapture: { _ in
                counter.calls += 1
                return SelectionResult(text: "copied")
            }
        )
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.hnc.Discord"),
            policy: AppPolicyContext(AppRules.builtIn.rule(for: TargetApp(bundleID: "com.hnc.Discord"))),
            cursor: .arrow
        )
        // A marker range that resolves to text is sufficient to return the selection directly;
        // Electron/Chromium apps must not be sent a synthetic ⌘C when AX already has the text.
        XCTAssertEqual(result?.text, "resolved web text")
        XCTAssertEqual(counter.calls, 0, "resolved marker text must not trigger a synthetic copy")
    }

    func testObjectReplacementMarkerTextIsNotEvidence() {
        let target = Self.markerTextTarget("\u{FFFC}")
        XCTAssertNil(
            SelectionRetrievalCoordinator.copyEvidence(.keyboardCopy, target: target, cursor: .arrow),
            "a marker range that resolves to an object placeholder is not selected text"
        )
    }

    func testSelectAllSkippedInsideRowContainer() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.opaqueTarget(containedInRoles: ["AXScrollArea", "AXOutline"]) },
            copyCapture: { _ in SelectionResult(text: "should not copy rows") }
        )
        let policy = AppPolicyContext(retrievalMode: .keyboardCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.finder"),
            policy: policy,
            cursor: .unknown,
            isSelectAll: true
        )
        XCTAssertNil(result)
    }

    func testSelectAllProceedsInTextFieldInsideTable() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "cell text", role: "AXTextField") },
            copyCapture: { _ in SelectionResult(text: "cell text") }
        )
        let policy = AppPolicyContext(retrievalMode: .keyboardCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.Numbers"),
            policy: policy,
            cursor: .unknown,
            isSelectAll: true
        )
        XCTAssertEqual(result?.text, "cell text")
    }

    func testSelectAllDoesNotGateNonCopyModes() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "selected text") }
        )
        let policy = AppPolicyContext(retrievalMode: .axTextControl)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown,
            isSelectAll: true
        )
        XCTAssertEqual(result?.text, "selected text")
    }

    // MARK: - Fallback cascade

    func testAXTextControlFallsBackToCopyWhenAXReadIsEmpty() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil, role: "AXTextArea") },
            copyCapture: { _ in SelectionResult(text: "copied fallback") }
        )
        let policy = AppPolicyContext(retrievalMode: .axTextControl)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "copied fallback")
    }

    func testBrowserScriptFallsBackThroughWebAreaThenCopy() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.webAreaTarget(selectedText: "") },
            copyCapture: { _ in SelectionResult(text: "browser copy fallback") }
        )
        let policy = AppPolicyContext(retrievalMode: .browserScript)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.Safari"),
            policy: policy,
            cursor: .beam
        )
        XCTAssertEqual(result?.text, "browser copy fallback")
    }

    // MARK: - Blank-text filtering

    func testRetrieveRejectsWhitespaceOnlySelection() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "   \n  ") },
            copyCapture: { _ in nil }
        )
        let policy = AppPolicyContext(retrievalMode: .axTextControl)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertNil(result)
    }

    func testRetrieveRejectsWhitespaceOnlyCopyCapture() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil, role: "AXTextArea") },
            copyCapture: { _ in SelectionResult(text: "  ") }
        )
        let policy = AppPolicyContext(retrievalMode: .menuCopy, gate: .lenient)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.Terminal"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertNil(result)
    }

    func testBlankAXTextFallsThroughToCopyFallback() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "   \t  ") },
            copyCapture: { _ in SelectionResult(text: "copied text") }
        )
        let policy = AppPolicyContext(retrievalMode: .axTextControl)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "copied text")
    }

    func testStrictlyNativeAppDoesNotFallbackToKeyboardCopy() async throws {
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { _ in
                counter.calls += 1
                return SelectionResult(text: "unexpected copy")
            }
        )
        let nativeBundleID = try XCTUnwrap(AppCatalog.nativeApps.first)
        let policy = AppPolicyContext(AppRules.builtIn.rule(for: TargetApp(bundleID: nativeBundleID)))
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: nativeBundleID),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertNil(result)
        XCTAssertEqual(counter.calls, 0)
    }

    func testNotesResolvesKeyboardCopyFallback() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { _ in SelectionResult(text: "copied from notes") }
        )
        let policy = AppPolicyContext(retrievalMode: .axTextControl)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.Notes"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "copied from notes")
    }

    func testNativeAppWithEmbeddedWebAreaCascadesToWebArea() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.webAreaTarget(selectedText: "mail web body") }
        )
        let policy = AppPolicyContext(retrievalMode: .axTextControl)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.mail"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "mail web body")
    }

    func testPreviewAppFallsBackToKeyboardCopy() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { _ in SelectionResult(text: "copied from preview pdf") }
        )
        let policy = AppPolicyContext(retrievalMode: .axTextControl)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.Preview"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "copied from preview pdf")
    }

    // MARK: - Rich-content enrichment

    /// The default configuration disables enrichment: a successful AX read must not fire the
    /// synthetic ⌘C that captures HTML/RTF/flavors, even for a web area.
    func testDefaultConfigurationSkipsRichEnrichment() async {
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.webAreaTarget(selectedText: "plain selection") },
            copyCapture: { _ in
                counter.calls += 1
                return SelectionResult(text: "rich selection", html: "<b>rich</b> selection")
            }
        )
        let policy = AppPolicyContext(retrievalMode: .axWebArea)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.google.Chrome"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "plain selection")
        XCTAssertNil(result?.html)
        XCTAssertEqual(counter.calls, 0, "the default configuration must not post a synthetic copy")
    }

    func testExplicitPullPrefersMenuCopyBeforeKeyboardCopyAndFallsBack() async {
        final class OrderBox: @unchecked Sendable { var called: [String] = [] }
        let box = OrderBox()
        let rule = AppRule(capture: CapturePolicy(allowed: [.accessibility, .menuCopy, .keyboardCopy], preferCopy: true))

        let menuWin = SelectionRetrievalCoordinator(
            inspect: { Self.opaqueTarget() },
            detailedCopyCapture: { request in
                await MainActor.run { request() }
                if box.called.count == 1 {
                    return InternalReadResponse(result: SelectionResult(text: "menu won", strategy: .menuCopy), status: .selection)
                }
                return InternalReadResponse(status: .noSelection)
            },
            menuPress: { _ in box.called.append("menu") }
        )
        let menuCascade = menuWin.strategyCascade(
            for: rule,
            target: Self.opaqueTarget(),
            bundleIdentifier: "com.google.Chrome",
            preferMenuCopy: true
        )
        XCTAssertEqual(menuCascade, [.menuCopy, .keyboardCopy, .axTextControl])

        let passiveCascade = menuWin.strategyCascade(
            for: rule,
            target: Self.opaqueTarget(),
            bundleIdentifier: "com.google.Chrome",
            preferMenuCopy: false
        )
        XCTAssertEqual(passiveCascade, [.keyboardCopy, .axTextControl])

        let axFallbackRule = AppRule(capture: CapturePolicy(allowed: [.accessibility, .menuCopy, .keyboardCopy], preferCopy: false))
        XCTAssertEqual(
            menuWin.strategyCascade(
                for: axFallbackRule,
                target: Self.opaqueTarget(),
                bundleIdentifier: "com.google.Chrome",
                preferMenuCopy: true
            ),
            [.axTextControl, .menuCopy, .keyboardCopy]
        )

        final class AttemptBox: @unchecked Sendable { var count = 0 }
        let attempts = AttemptBox()
        let fallbackCoordinator = SelectionRetrievalCoordinator(
            inspect: { Self.opaqueTarget() },
            detailedCopyCapture: { _ in
                attempts.count += 1
                if attempts.count == 1 {
                    return InternalReadResponse(status: .noSelection)
                }
                return InternalReadResponse(result: SelectionResult(text: "keyboard fallback", strategy: .keyboardCopy), status: .selection)
            }
        )
        let response = await fallbackCoordinator.retrieveResponse(
            for: TargetApp(bundleID: "com.google.Chrome"),
            rule: rule,
            options: InternalReadOptions(trigger: .explicit, copyFallback: .explicit, requireCopyEvidence: false)
        )
        XCTAssertEqual(response.result?.text, "keyboard fallback")
        XCTAssertEqual(response.result?.strategy, .keyboardCopy)
        XCTAssertEqual(attempts.count, 2)
    }

    func testWaitForConflictingModifiersToReleaseWaitsForReleaseAndIgnoresCommandOnly() async {
        final class FlagSequence: @unchecked Sendable {
            private let lock = NSLock()
            private var polls = 0
            func next() -> CGEventFlags {
                lock.lock()
                defer { lock.unlock() }
                polls += 1
                return polls <= 2 ? [.maskShift, .maskCommand] : [.maskCommand]
            }
            var pollCount: Int {
                lock.lock()
                defer { lock.unlock() }
                return polls
            }
        }
        let seq = FlagSequence()
        await KeyboardEventPoster.waitForConflictingModifiersToRelease(
            timeout: 0.2,
            pollInterval: 0.005,
            flagsProvider: { seq.next() }
        )
        XCTAssertEqual(seq.pollCount, 3)

        let timeoutSeq = FlagSequence()
        await KeyboardEventPoster.waitForConflictingModifiersToRelease(
            timeout: 0.015,
            pollInterval: 0.005,
            flagsProvider: {
                _ = timeoutSeq.next()
                return [.maskAlternate]
            }
        )
        XCTAssertGreaterThanOrEqual(timeoutSeq.pollCount, 2)
    }

    func testNativeAppTextOnlyWinDoesNotFireCopyCapture() async throws {
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "native text") },
            copyCapture: { _ in
                counter.calls += 1
                return SelectionResult(text: "unexpected", html: "<b>unexpected</b>")
            }
        )
        let policy = AppPolicyContext(retrievalMode: .axTextControl)
        // A strictly-native app that is *not* a rich document app (those now enrich from the pasteboard).
        let nativeBundleID = try XCTUnwrap(AppCatalog.nativeApps.first { !AppCatalog.isRichDocumentApp($0) })
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: nativeBundleID),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "native text")
        XCTAssertNil(result?.html)
        XCTAssertEqual(counter.calls, 0)
    }

    func testKeyboardCopySkipsEnrichmentCapture() async {
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { _ in
                counter.calls += 1
                return SelectionResult(text: "captured", html: "<b>captured</b>")
            }
        )
        let policy = AppPolicyContext(retrievalMode: .keyboardCopy)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.google.Chrome"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "captured")
        XCTAssertEqual(result?.html, "<b>captured</b>")
        XCTAssertEqual(counter.calls, 1)
    }

    func testEnrichmentKeepsOriginalWhenCaptureYieldsNoRichContent() async {
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.webAreaTarget(selectedText: "plain selection") },
            copyCapture: { _ in SelectionResult(text: "plain capture") }
        )
        let policy = AppPolicyContext(retrievalMode: .axWebArea)
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.google.Chrome"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertEqual(result?.text, "plain selection")
        XCTAssertNil(result?.html)
    }

    // MARK: - Inspect concurrency gate

    func testConcurrentRetrievesBothDeliver() async {
        let inspectStarted = expectation(description: "both inspects started")
        inspectStarted.expectedFulfillmentCount = 2
        inspectStarted.assertForOverFulfill = true
        let unblock = DispatchSemaphore(value: 0)

        let coordinator = SelectionRetrievalCoordinator(
            inspect: {
                inspectStarted.fulfill()
                unblock.wait()
                return Self.textFieldTarget(selectedText: "overlap text")
            }
        )
        let policy = AppPolicyContext(retrievalMode: .axTextControl)

        async let firstResult = coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown
        )
        async let secondResult = coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown
        )

        await fulfillment(of: [inspectStarted], timeout: 2.0)
        unblock.signal()
        unblock.signal()

        let first = await firstResult
        let second = await secondResult
        XCTAssertEqual(first?.text, "overlap text", "first overlapping gesture must still deliver")
        XCTAssertEqual(second?.text, "overlap text", "second overlapping gesture must not be dropped")
    }

    func testFreshInspectUsesRemainingCapacityWhileWorkerStillHung() async {
        let zombieUnblock = DispatchSemaphore(value: 0)
        defer { zombieUnblock.signal() }
        let hungCoordinator = SelectionRetrievalCoordinator(
            inspect: {
                zombieUnblock.wait()
                return Self.textFieldTarget(selectedText: "zombie")
            }
        )
        let freshCoordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "fresh") }
        )
        let policy = AppPolicyContext(retrievalMode: .axTextControl)

        let hungResult = await hungCoordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertNil(hungResult, "watchdog must return nil for the hung read")

        let freshStart = Date()
        let freshResult = await freshCoordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertLessThan(Date().timeIntervalSince(freshStart), hungCoordinator.configuration.axReadTimeout,
                          "new read must not wait behind the abandoned hung worker")
        XCTAssertEqual(freshResult?.text, "fresh",
                       "permit must be usable again right after the watchdog deadline")

        zombieUnblock.signal()
    }

    func testRejectsAXSnapshotFromAnotherProcess() async {
        let coordinator = SelectionRetrievalCoordinator(inspect: {
            AXElementInspector.Target(focusedApp: AXUIElementCreateApplication(2002),
                                      role: "AXTextField", selectedText: "wrong app text")
        })
        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app", processIdentifier: 1001),
            policy: .default, cursor: .unknown)
        XCTAssertNil(result)
    }

    func testConcurrencyCapFailsFastWhenSaturated() async {
        let inspectStarted = expectation(description: "cap-filling inspects started")
        let maxConcurrent = SelectionConfiguration.default.axMaxConcurrentInspects
        inspectStarted.expectedFulfillmentCount = maxConcurrent
        inspectStarted.assertForOverFulfill = true
        let unblock = DispatchSemaphore(value: 0)

        let coordinator = SelectionRetrievalCoordinator(
            inspect: {
                inspectStarted.fulfill()
                unblock.wait()
                return Self.textFieldTarget(selectedText: "parked")
            }
        )
        let policy = AppPolicyContext(retrievalMode: .axTextControl)

        var parkedResults: [Task<SelectionResult?, Never>] = []
        for _ in 0..<maxConcurrent {
            parkedResults.append(Task {
                await coordinator.retrieve(
                    for: AppIdentity(bundleIdentifier: "com.test.app"),
                    policy: policy,
                    cursor: .unknown
                )
            })
        }
        await fulfillment(of: [inspectStarted], timeout: 2.0)

        let start = Date()
        let overflow = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: policy,
            cursor: .unknown
        )
        XCTAssertNil(overflow, "saturated gate must skip the extra read instead of piling up")
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.3,
                          "the overflow read must fail fast, not queue")

        unblock.signal()
        for _ in 0..<maxConcurrent { unblock.signal() }
        for task in parkedResults {
            let value = await task.value
            XCTAssertEqual(value?.text, "parked")
        }
    }

    func testFreshInspectUsesRemainingCapacityWhileMenuWorkerStillHung() async {
        let pressStarted = expectation(description: "hung menu press started")
        let zombieUnblock = DispatchSemaphore(value: 0)
        defer { zombieUnblock.signal() }

        let hungCoordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { trigger in
                await MainActor.run { trigger() }
                return nil
            },
            menuPress: { _ in
                pressStarted.fulfill()
                zombieUnblock.wait()
            }
        )
        let freshCoordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "fresh") }
        )
        let menuPolicy = AppPolicyContext(retrievalMode: .menuCopy)
        let inspectPolicy = AppPolicyContext(retrievalMode: .axTextControl)

        async let hungResult = hungCoordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.apple.Terminal"),
            policy: menuPolicy,
            cursor: .unknown
        )

        await fulfillment(of: [pressStarted], timeout: 2.0)
        _ = await hungResult

        try? await Task.sleep(nanoseconds: UInt64((hungCoordinator.configuration.axReadTimeout + 0.1) * 1_000_000_000))

        let freshStart = Date()
        let freshResult = await freshCoordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: inspectPolicy,
            cursor: .unknown
        )
        XCTAssertLessThan(Date().timeIntervalSince(freshStart), hungCoordinator.configuration.axReadTimeout,
                          "new read must not wait behind the abandoned hung menu press")
        XCTAssertEqual(freshResult?.text, "fresh",
                       "permit must be usable again right after the press watchdog deadline")
    }

    func testHungMenuWorkersHoldPermitsUntilTheyExit() async {
        let starts = PressStartSignal()
        let maxConcurrent = SelectionConfiguration.default.axMaxConcurrentInspects
        let zombieUnblock = DispatchSemaphore(value: 0)
        defer {
            for _ in 0..<maxConcurrent { zombieUnblock.signal() }
        }

        let hungCoordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { trigger in
                await MainActor.run { trigger() }
                return nil
            },
            menuPress: { _ in
                starts.signal()
                zombieUnblock.wait()
            }
        )
        let freshCoordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: "fresh") }
        )
        let menuPolicy = AppPolicyContext(retrievalMode: .menuCopy)
        let inspectPolicy = AppPolicyContext(retrievalMode: .axTextControl)

        var hungTasks: [Task<SelectionResult?, Never>] = []
        for index in 1...maxConcurrent {
            hungTasks.append(Task {
                await hungCoordinator.retrieve(
                    for: AppIdentity(bundleIdentifier: "com.apple.Terminal"),
                    policy: menuPolicy,
                    cursor: .unknown
                )
            })
            await starts.waitUntil(index)
        }

        let overflowStart = Date()
        let overflow = await freshCoordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: inspectPolicy,
            cursor: .unknown
        )
        XCTAssertNil(overflow, "saturated gate must skip inspect while four hung presses hold permits")
        XCTAssertLessThan(Date().timeIntervalSince(overflowStart), 0.3,
                          "the overflow read must fail fast, not queue")

        try? await Task.sleep(nanoseconds: UInt64((hungCoordinator.configuration.axReadTimeout + 0.1) * 1_000_000_000))

        let stillBlocked = await freshCoordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"), policy: inspectPolicy, cursor: .unknown
        )
        XCTAssertNil(stillBlocked, "Timed-out workers must continue to hold the cap")
        for _ in 0..<maxConcurrent { zombieUnblock.signal() }
        // Allow the returning workers to execute their permit-release defer.
        try? await Task.sleep(nanoseconds: 50_000_000)
        let recoveredStart = Date()
        let recovered = await freshCoordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.test.app"),
            policy: inspectPolicy,
            cursor: .unknown
        )
        XCTAssertLessThan(Date().timeIntervalSince(recoveredStart), hungCoordinator.configuration.axReadTimeout,
                          "inspect must not stay locked out after press watchdogs fire")
        XCTAssertEqual(recovered?.text, "fresh")

        for _ in 0..<maxConcurrent { zombieUnblock.signal() }
        for task in hungTasks { _ = await task.value }
    }

    // MARK: - Microsoft Office & Copy Guarding (Issue #90)

    func testMicrosoftOfficeCascadesToOfficeScriptAndDoesNotCopy() async {
        final class CopyCounter: @unchecked Sendable { var count = 0 }
        let copyCounter = CopyCounter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { _ in
                copyCounter.count += 1
                return SelectionResult(text: "clobbered copy")
            },
            scriptRunner: { script in
                XCTAssertTrue(script.contains("com.microsoft.Word"))
                return "text from word selection"
            }
        )

        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.microsoft.Word"),
            policy: AppPolicyContext(AppRules.builtIn.rule(for: TargetApp(bundleID: "com.microsoft.Word"))),
            cursor: .unknown
        )

        XCTAssertEqual(result?.text, "text from word selection")
        XCTAssertEqual(copyCounter.count, 0, "Office must be retrieved via AppleScript without firing copy")
    }

    func testMicrosoftOfficeWithMissingValueReturnsNilWithoutFallback() async {
        final class CopyCounter: @unchecked Sendable { var count = 0 }
        let copyCounter = CopyCounter()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.textFieldTarget(selectedText: nil) },
            copyCapture: { _ in
                copyCounter.count += 1
                return SelectionResult(text: "clobbered copy")
            },
            scriptRunner: { _ in "missing value" }
        )

        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.microsoft.Word"),
            policy: AppPolicyContext(AppRules.builtIn.rule(for: TargetApp(bundleID: "com.microsoft.Word"))),
            cursor: .unknown
        )

        XCTAssertNil(result, "missing value indicates no active selection in Word")
        XCTAssertEqual(copyCounter.count, 0, "Must never fall back to keyboard copy in Office")
    }

    func testMicrosoftOfficeScriptTemplates() {
        XCTAssertTrue(AppCatalog.isMicrosoftOffice("com.microsoft.Word"))
        XCTAssertTrue(AppCatalog.isMicrosoftOffice("com.microsoft.Excel"))
        XCTAssertTrue(AppCatalog.isMicrosoftOffice("com.microsoft.Powerpoint"))
        XCTAssertFalse(AppCatalog.isMicrosoftOffice("com.apple.TextEdit"))

        let wordScript = SelectionRetrievalCoordinator.officeScript(for: "com.microsoft.Word")
        XCTAssertTrue(wordScript?.contains("com.microsoft.Word") == true)
        XCTAssertTrue(wordScript?.contains("content of text object of selection") == true)

        let excelScript = SelectionRetrievalCoordinator.officeScript(for: "com.microsoft.Excel")
        XCTAssertTrue(excelScript?.contains("com.microsoft.Excel") == true)
        XCTAssertTrue(excelScript?.contains("string value of selection") == true)

        let pptScript = SelectionRetrievalCoordinator.officeScript(for: "com.microsoft.Powerpoint")
        XCTAssertTrue(pptScript?.contains("com.microsoft.Powerpoint") == true)
        XCTAssertTrue(pptScript?.contains("content of text range of selection") == true)
        XCTAssertTrue(pptScript?.contains("selection type text") == true)
    }

    /// Regression: a blank row inside a selected Excel range must survive as an empty line. The
    /// 2D AppleScript descriptor's inner rows are flattened to TSV, so dropping an all-empty row
    /// silently collapsed `A\n\nB` to `A\nB`.
    func testExtractStringPreservesBlankRowInExcelRange() {
        func row(_ cells: [String?]) -> NSAppleEventDescriptor {
            let list = NSAppleEventDescriptor.list()
            for (offset, cell) in cells.enumerated() {
                let descriptor = cell.map { NSAppleEventDescriptor(string: $0) } ?? NSAppleEventDescriptor.null()
                list.insert(descriptor, at: offset + 1)
            }
            return list
        }
        let range = NSAppleEventDescriptor.list()
        range.insert(row(["A"]), at: 1)
        range.insert(row([nil]), at: 2)
        range.insert(row(["B"]), at: 3)

        XCTAssertEqual(
            SelectionRetrievalCoordinator.extractString(from: range),
            "A\n\nB",
            "A blank row inside an Excel range must stay as a row separator"
        )
    }

    func testMicrosoftOfficeScriptTimeoutReturnsNil() async {
        var config = SelectionConfiguration.default
        config.officeScriptTimeout = 0.05
        let coordinator = SelectionRetrievalCoordinator(
            configuration: config,
            inspect: { Self.textFieldTarget(selectedText: nil) },
            scriptRunner: { _ in
                try? await Task.sleep(nanoseconds: 200_000_000)
                return "late response"
            }
        )

        let result = await coordinator.retrieve(
            for: AppIdentity(bundleIdentifier: "com.microsoft.Word"),
            policy: AppPolicyContext(AppRules.builtIn.rule(for: TargetApp(bundleID: "com.microsoft.Word"))),
            cursor: .unknown
        )

        XCTAssertNil(result, "Office script exceeding timeout must return nil")
    }

    /// Regression (Issue #121): Chrome and Chromium PWAs do not expose AXWebArea text selections
    /// without `--force-renderer-accessibility` and can show non-I-beam cursors (.arrow, .unknown,
    /// or .pointingHand). When AXWebArea produces no text and cascades to keyboard-copy, the
    /// coordinator must allow the weak copy fallback (gated downstream on an enabled Copy menu).
    func testChromeEmptyWebAreaFallbackPermitsCopyForNonBeamCursors() async {
        for cursor: CursorClass in [.arrow, .unknown, .pointingHand] {
            let coordinator = SelectionRetrievalCoordinator(
                inspect: { Self.opaqueTarget(containedInRoles: ["AXWebArea"]) },
                copyCapture: { request in
                    XCTAssertEqual(request.evidence.strength, .weak)
                    XCTAssertTrue(request.requiresEnabledCopyMenu)
                    return SelectionResult(text: "captured from chrome")
                }
            )
            let result = await coordinator.retrieve(
                for: AppIdentity(bundleIdentifier: "com.google.Chrome"),
                policy: AppPolicyContext(retrievalMode: .axWebArea),
                cursor: cursor
            )
            XCTAssertEqual(result?.text, "captured from chrome", "cursor=\(cursor.rawValue) must allow copy fallback in browser")
        }
    }

    /// Regression (Issue #210): Safari exposes DOM selections natively through AXWebArea. When an
    /// exposed web area reports no selection on a non-text cursor, the fallback must not grant
    /// weak copy evidence or post a synthetic ⌘C.
    func testSafariExposedEmptyWebAreaBlocksCopyWithoutTextCue() async {
        for cursor: CursorClass in [.arrow, .unknown, .pointingHand] {
            let coordinator = SelectionRetrievalCoordinator(
                inspect: { Self.opaqueTarget(containedInRoles: ["AXWebArea"]) },
                copyCapture: { _ in
                    XCTFail("Safari with an exposed empty AXWebArea and \(cursor.rawValue) must not post a synthetic copy")
                    return SelectionResult(text: "unexpected")
                }
            )
            let result = await coordinator.retrieve(
                for: AppIdentity(bundleIdentifier: "com.apple.Safari"),
                policy: AppPolicyContext(retrievalMode: .axWebArea),
                cursor: cursor,
                trigger: .dragEnd
            )
            XCTAssertNil(result, "cursor=\(cursor.rawValue) must not fall back to copy in Safari")
        }
    }

    func testSwiftUIHostingViewInsideTableRowUsesEnabledCopyGate() async {
        for trigger: TriggerSource in [.dragEnd, .doubleClick] {
            let box = CopyRequestBox()
            let coordinator = SelectionRetrievalCoordinator(
                inspect: {
                    AXElementInspector.Target(
                        role: "AXGroup",
                        subRole: "AXHostingView",
                        containedInRoles: ["AXCell", "AXRow", "AXScrollArea", "AXWindow"]
                    )
                },
                copyCapture: { request in
                    box.requests.append(request)
                    return SelectionResult(text: "gemini response text")
                }
            )
            // `.arrow` is an allowed text-context cursor; `.other` is intentionally rejected by
            // the cursor gate before the AXHostingView evidence path runs.
            let result = await coordinator.retrieve(
                for: AppIdentity(bundleIdentifier: "com.google.GeminiMacOS"),
                policy: AppPolicyContext(retrievalMode: .keyboardCopy),
                cursor: .arrow,
                trigger: trigger
            )
            XCTAssertEqual(result?.text, "gemini response text", "\(trigger)")
            XCTAssertEqual(box.requests.first?.evidence.strength, .weak)
            XCTAssertEqual(box.requests.first?.requiresEnabledCopyMenu, true)
        }

        // Non-gesture triggers must still be refused.
        let (programmatic, programmaticBox) = await gestureRetrieve(
            target: AXElementInspector.Target(
                role: "AXGroup",
                subRole: "AXHostingView",
                containedInRoles: ["AXCell", "AXRow"]
            ),
            cursor: .other,
            trigger: .programmatic
        )
        XCTAssertNil(programmatic)
        XCTAssertTrue(programmaticBox.requests.isEmpty)
    }

    func testRetrieveResponseWithSelectionReadOptions() async {
        let tracker = CopyCallTracker()
        let coordinator = SelectionRetrievalCoordinator(
            inspect: { Self.opaqueTarget(containedInRoles: ["AXWebArea"]) },
            copyCapture: { _ in
                await tracker.recordCopy()
                return SelectionResult(text: "explicit read", strategy: .keyboardCopy)
            }
        )

        let disabledOptions = SelectionReadOptions(
            trigger: .mouseHold,
            isSelectAll: false,
            copyFallback: .disabled,
            requireCopyEvidence: true
        )
        let disabledResponse = await coordinator.retrieveResponse(
            for: AppIdentity(bundleIdentifier: "com.figma.Desktop"),
            policy: AppPolicyContext(retrievalMode: .keyboardCopy),
            cursor: .arrow,
            options: disabledOptions
        )
        XCTAssertNil(disabledResponse.result)
        let disabledCopyCalled = await tracker.copyInvoked
        XCTAssertFalse(disabledCopyCalled)

        let explicitOptions = SelectionReadOptions(
            trigger: .keyboardShortcut,
            isSelectAll: false,
            copyFallback: .explicit,
            requireCopyEvidence: false
        )
        let explicitResponse = await coordinator.retrieveResponse(
            for: AppIdentity(bundleIdentifier: "com.figma.Desktop"),
            policy: AppPolicyContext(retrievalMode: .keyboardCopy),
            cursor: .arrow,
            options: explicitOptions
        )
        XCTAssertEqual(explicitResponse.status, .selection)
        XCTAssertEqual(explicitResponse.result?.text, "explicit read")
        let explicitCopyCalled = await tracker.copyInvoked
        XCTAssertTrue(explicitCopyCalled)
    }

    @MainActor
    func testExplicitKeyboardCopyAbortsAfterModifierWaitWhenTargetOrOverlayChanges() async {
        let board = NSPasteboard(name: .init("com.openselection.tests.coord-delayed.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("baseline", forType: .string)

        var currentFrontPID: pid_t = 4242
        var overlayPresent = false
        var posted = false

        let switchedCoordinator = SelectionRetrievalCoordinator(
            configuration: InternalConfiguration(pasteboardCopyTimeout: 0.2, pasteboard: board),
            inspect: { AXElementInspector.Target(role: "AXGroup", selectedText: "") },
            frontmostPID: { currentFrontPID },
            isOverlayPresent: { _ in overlayPresent },
            waitForModifiers: { currentFrontPID = 9999 },
            postKey: { _, _ in posted = true }
        )

        let switchedResponse = await switchedCoordinator.retrieveResponse(
            for: TargetApp(bundleID: "com.google.Chrome", pid: 4242),
            rule: AppRule(capture: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true)),
            gate: .default,
            cursor: .beam,
            options: InternalReadOptions(trigger: .explicit, copyFallback: .explicit, requireCopyEvidence: false)
        )
        XCTAssertFalse(posted)
        XCTAssertEqual(switchedResponse.status, .targetChanged)

        currentFrontPID = 4242
        let overlayCoordinator = SelectionRetrievalCoordinator(
            configuration: InternalConfiguration(pasteboardCopyTimeout: 0.2, pasteboard: board),
            inspect: { AXElementInspector.Target(role: "AXGroup", selectedText: "") },
            frontmostPID: { currentFrontPID },
            isOverlayPresent: { _ in overlayPresent },
            waitForModifiers: { overlayPresent = true },
            postKey: { _, _ in posted = true }
        )

        let overlayResponse = await overlayCoordinator.retrieveResponse(
            for: TargetApp(bundleID: "com.google.Chrome", pid: 4242),
            rule: AppRule(capture: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true)),
            gate: .default,
            cursor: .beam,
            options: InternalReadOptions(trigger: .explicit, copyFallback: .explicit, requireCopyEvidence: false)
        )
        XCTAssertFalse(posted)
        XCTAssertEqual(overlayResponse.status, .overlayActive)
    }
}

private final class PressStartSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func signal() {
        lock.lock()
        count += 1
        let n = count
        let ready = waiters.filter { n >= $0.0 }
        waiters.removeAll { $0.0 <= n }
        lock.unlock()
        ready.forEach { $0.1.resume() }
    }

    func waitUntil(_ target: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if count >= target {
                lock.unlock()
                continuation.resume()
                return
            }
            waiters.append((target, continuation))
            lock.unlock()
        }
    }
}
