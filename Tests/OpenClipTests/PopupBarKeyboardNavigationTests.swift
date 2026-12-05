import XCTest
import AppKit
import Core
@testable import OpenClip

@MainActor
final class PopupBarKeyboardNavigationTests: XCTestCase {
    private var activeController: PopupWindowController?

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            TestIsolation.reset()
        }
    }

    override func tearDown() async throws {
        activeController?.hide()
        activeController = nil
        try await super.tearDown()
    }

    // MARK: - Pure Layout & Stepping

    func testSteppingAcrossContextualAndPaginatedStandardActionsAndWrapping() {
        let ctxAction = MockNavAction(id: "ctx.open", title: "Open", isContextual: true)
        let badgeAction = MockNavAction(id: "std.badge", title: "Words", isDisplayOnly: true)
        let page0Group = GroupAction(
            id: "group.case",
            title: "Case",
            icon: .symbol("textformat"),
            chrome: ActionChrome(popupBehavior: .showSubActions)
        )
        let page0Leaf = MockNavAction(id: "std.copy", title: "Copy")
        let page1Leaf = MockNavAction(id: "std.trim", title: "Trim")

        // Leading contextual island: [ctx.open] | page 0: [badge(skipped), group.case, std.copy] | page 1: [std.trim]
        let layout = PopupBarNavigationLayout.build(
            contextualActions: [ctxAction],
            standardPages: [[badgeAction, page0Group, page0Leaf], [page1Leaf]],
            contextualIslandTrailing: false,
            showsInlineCompletionChevron: false
        )

        var state = PopupKeyboardNavigationState()
        XCTAssertTrue(state.focusFirst(in: layout))
        XCTAssertEqual(state.focusedMainActionID, "ctx.open")
        XCTAssertEqual(state.mainBarTarget, .action(0))
        XCTAssertEqual(state.mainBarPage, 0)

        // Step right onto group.case on page 0 (badge occupies slot 0 in standard, so action(2) in visibleBarActions)
        XCTAssertTrue(state.stepMainBar(delta: 1, in: layout))
        XCTAssertEqual(state.focusedMainActionID, "group.case")
        XCTAssertEqual(state.mainBarTarget, .action(2))
        XCTAssertEqual(state.mainBarPage, 0)

        // Step right onto std.copy
        XCTAssertTrue(state.stepMainBar(delta: 1, in: layout))
        XCTAssertEqual(state.focusedMainActionID, "std.copy")
        XCTAssertEqual(state.mainBarTarget, .action(3))
        XCTAssertEqual(state.mainBarPage, 0)

        // Step right crosses page boundary onto std.trim on page 1
        XCTAssertTrue(state.stepMainBar(delta: 1, in: layout))
        XCTAssertEqual(state.focusedMainActionID, "std.trim")
        XCTAssertEqual(state.mainBarPage, 1)
        XCTAssertEqual(state.mainBarTarget, .action(1))

        // Wrap forward from last item back to ctx.open
        XCTAssertTrue(state.stepMainBar(delta: 1, in: layout))
        XCTAssertEqual(state.focusedMainActionID, "ctx.open")
        XCTAssertEqual(state.mainBarTarget, .action(0))

        // Wrap backward from first item back to page 1's std.trim
        XCTAssertTrue(state.stepMainBar(delta: -1, in: layout))
        XCTAssertEqual(state.focusedMainActionID, "std.trim")
        XCTAssertEqual(state.mainBarPage, 1)
    }

    func testTrailingContextualIslandResolvesVisibleIndicesAgainstCurrentPage() {
        let std0 = MockNavAction(id: "std.a", title: "A")
        let std1 = MockNavAction(id: "std.b", title: "B")
        let ctx = MockNavAction(id: "ctx.link", title: "Link", isContextual: true)

        let layout = PopupBarNavigationLayout.build(
            contextualActions: [ctx],
            standardPages: [[std0], [std1]],
            contextualIslandTrailing: true,
            showsInlineCompletionChevron: false
        )

        var state = PopupKeyboardNavigationState()
        XCTAssertTrue(state.focusFirst(in: layout))
        XCTAssertEqual(state.focusedMainActionID, "std.a")
        XCTAssertEqual(state.mainBarTarget, .action(0))
        XCTAssertEqual(state.mainBarPage, 0)

        // Wrapping backward from index 0 lands on trailing contextual action without flipping standard page 0
        XCTAssertTrue(state.stepMainBar(delta: -1, in: layout))
        XCTAssertEqual(state.focusedMainActionID, "ctx.link")
        XCTAssertEqual(state.mainBarPage, 0)
        XCTAssertEqual(state.mainBarTarget, .action(1))
    }

    func testSubBarLayoutPaginationAndEscapeSuppression() {
        let sub0 = MockNavAction(id: "group.a.sub0", title: "S0")
        let sub1 = MockNavAction(id: "group.a.sub1", title: "S1")
        let subLayout = PopupSubBarNavigationLayout.build(groupID: "group.a", subPages: [[sub0], [sub1]])

        let groupA = GroupAction(id: "group.a", title: "A", icon: .symbol("star"), chrome: ActionChrome(popupBehavior: .showSubActions))
        let leafB = MockNavAction(id: "leaf.b", title: "B")
        let mainLayout = PopupBarNavigationLayout.build(
            contextualActions: [],
            standardPages: [[groupA, leafB]],
            contextualIslandTrailing: false,
            showsInlineCompletionChevron: false
        )

        var state = PopupKeyboardNavigationState()
        XCTAssertTrue(state.focusFirst(in: mainLayout))
        XCTAssertTrue(state.enterSubBar(in: subLayout))
        XCTAssertEqual(state.zone, .subBar)
        XCTAssertEqual(state.focusedSubActionID, "group.a.sub0")
        XCTAssertEqual(state.subBarPage, 0)
        XCTAssertEqual(state.subBarTarget, .subAction(0))

        XCTAssertTrue(state.stepSubBar(delta: 1, in: subLayout))
        XCTAssertEqual(state.focusedSubActionID, "group.a.sub1")
        XCTAssertEqual(state.subBarPage, 1)
        XCTAssertEqual(state.subBarTarget, .subAction(0))

        // Exit sub-bar with Esc suppresses auto-open while still on group.a
        state.exitSubBar(suppressAutoOpen: true)
        XCTAssertEqual(state.zone, .mainBar)
        XCTAssertEqual(state.focusedMainActionID, "group.a")
        XCTAssertEqual(state.suppressAutoSubBarForGroupID, "group.a")

        // Moving to leaf.b clears suppression
        XCTAssertTrue(state.stepMainBar(delta: 1, in: mainLayout))
        XCTAssertNil(state.suppressAutoSubBarForGroupID)
    }

    // MARK: - Controller Integration

    func testControllerOpensGroupSubBarImmediatelyNavigatesAndExecutesWithKeys() async {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer {
            coordinator.replaceActions(matching: { _ in true }, with: originalActions)
        }

        let performedIDs = LockedBox<[String]>([])
        let group = MockSubActionParent(id: "test.group", title: "Group")
        let sub1 = MockPerformAction(id: "test.group.one", title: "Sub One", performedIDs: performedIDs)
        let sub2 = MockPerformAction(id: "test.group.two", title: "Sub Two", performedIDs: performedIDs)
        let leaf = MockPerformAction(id: "test.leaf", title: "Leaf", performedIDs: performedIDs)
        coordinator.replaceActions(matching: { _ in true }, with: [group, sub1, sub2, leaf])

        let settings = MemorySettingsStore()
        let resultHandler = MockNavResultHandler()
        let controller = PopupWindowController(
            resultHandler: resultHandler,
            pasteProbe: NavImmediatePasteProbe(),
            settingsStore: settings
        )
        activeController = controller

        let selection = SelectionContext(
            text: "hello",
            sourceApp: AppIdentity(bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", processIdentifier: 9001)
        )
        controller.show(for: selection, pasteAvailable: true)

        XCTAssertTrue(controller.enterBarKeyboardNavigation())
        XCTAssertTrue(controller.modeStore.keyboardNavigation.isActive)
        XCTAssertEqual(controller.panel?.allowsKey, true)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedMainActionID, "test.group")
        // Group opens its sub-bar immediately upon receiving keyboard focus.
        XCTAssertTrue(controller.subBarController.isShowing)
        XCTAssertTrue(controller.modeStore.isSubBarActive)
        XCTAssertEqual(controller.modeStore.activeSubGroupID, "test.group")
        XCTAssertTrue(controller.subBarController.isPinned)

        // Mouse movement outside bar must NOT exit keyboard navigation.
        if let moveEvent = makeMouseMovedEvent() {
            XCTAssertFalse(controller.handleEventAndShouldSwallow(moveEvent))
        }
        XCTAssertTrue(controller.modeStore.keyboardNavigation.isActive)

        // Step right off the group onto the leaf action -> closes sub-bar immediately.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 124)))
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedMainActionID, "test.leaf")
        XCTAssertFalse(controller.subBarController.isShowing)
        XCTAssertFalse(controller.modeStore.isSubBarActive)

        // Step left back onto group -> reopens sub-bar immediately.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 123)))
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedMainActionID, "test.group")
        XCTAssertTrue(controller.subBarController.isShowing)
        XCTAssertEqual(controller.modeStore.activeSubGroupID, "test.group")

        // Arrow down/up enters sub-bar on first child.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 125)))
        XCTAssertEqual(controller.modeStore.keyboardNavigation.zone, .subBar)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedSubActionID, "test.group.one")

        // Arrow right inside sub-bar moves to second sub-action.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 124)))
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedSubActionID, "test.group.two")

        // Escape inside sub-bar returns to parent group and closes sub-bar without dismissing main popup.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 53)))
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.zone, .mainBar)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedMainActionID, "test.group")
        XCTAssertFalse(controller.subBarController.isShowing)

        // Pressing Return on group reopens and enters sub-bar.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 36)))
        XCTAssertEqual(controller.modeStore.keyboardNavigation.zone, .subBar)
        XCTAssertTrue(controller.subBarController.isShowing)

        // Arrow right to sub2, then Return executes sub2 and dismisses.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 124)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 36)))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(performedIDs.value, ["test.group.two"])
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(controller.panel?.allowsKey, false)
    }

    func testEscapeOnMainBarDismissesAndShiftReturnSetsSecondaryIntent() async {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer {
            coordinator.replaceActions(matching: { _ in true }, with: originalActions)
        }

        let capturedSecondary = LockedBox<[Bool]>([])
        let leaf = MockPerformAction(id: "test.intent.leaf", title: "IntentLeaf", performedIDs: nil) { context in
            capturedSecondary.append(context.isSecondaryClick)
        }
        coordinator.replaceActions(matching: { _ in true }, with: [leaf])

        let controller = PopupWindowController(
            resultHandler: MockNavResultHandler(),
            pasteProbe: NavImmediatePasteProbe(),
            settingsStore: MemorySettingsStore()
        )
        activeController = controller

        let selection = SelectionContext(
            text: "world",
            sourceApp: AppIdentity(bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", processIdentifier: 9002)
        )
        controller.show(for: selection, pasteAvailable: true)
        XCTAssertTrue(controller.enterBarKeyboardNavigation())

        // Shift+Return invokes secondary intent.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 36, modifiers: [.shift])))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(capturedSecondary.value, [true])

        // Re-show and Escape on main bar dismisses in one press.
        controller.show(for: selection, pasteAvailable: true)
        XCTAssertTrue(controller.enterBarKeyboardNavigation())
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 53)))
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(controller.panel?.allowsKey, false)
    }

    // MARK: - Helpers

    private func makeKeyEvent(keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    private func makeMouseMovedEvent() -> NSEvent? {
        NSEvent.mouseEvent(
            with: .mouseMoved,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 0,
            pressure: 0
        )
    }
}

private struct MockNavAction: Action, Sendable {
    let id: String
    let title: String
    let isDisplayOnly: Bool

    init(id: String, title: String, isContextual: Bool = false, isDisplayOnly: Bool = false) {
        self.id = id
        self.title = title
        self.isDisplayOnly = isDisplayOnly
    }

    var icon: ActionIcon { .symbol("star") }
    var chrome: ActionChrome {
        ActionChrome(
            rowStyle: .standard,
            isInlineResult: isDisplayOnly,
            displayOnly: isDisplayOnly
        )
    }

    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .none }
}

private struct MockSubActionParent: Action, SubActionProviding, Sendable {
    let id: String
    let title: String
    var icon: ActionIcon { .symbol("folder") }
    var chrome: ActionChrome { ActionChrome(popupBehavior: .showSubActions) }

    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .none }
    @MainActor func subActions(in catalog: [any Action]) -> [any Action] {
        catalog.filter { $0.id.hasPrefix("\(id).") }
    }
}

private struct MockPerformAction: Action, Sendable {
    let id: String
    let title: String
    let performedIDs: LockedBox<[String]>?
    let onPerform: (@MainActor @Sendable (ActionContext) -> Void)?

    init(
        id: String,
        title: String,
        performedIDs: LockedBox<[String]>? = nil,
        onPerform: (@MainActor @Sendable (ActionContext) -> Void)? = nil
    ) {
        self.id = id
        self.title = title
        self.performedIDs = performedIDs
        self.onPerform = onPerform
    }

    var icon: ActionIcon { .symbol("bolt") }
    var chrome: ActionChrome { ActionChrome(popupBehavior: .perform) }

    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult {
        performedIDs?.append(id)
        onPerform?(context)
        return .toast(StatusFeedback(message: title, style: .success))
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ initial: T) {
        self.storage = initial
    }

    var value: T {
        lock.withLock { storage }
    }

    func append<Element>(_ element: Element) where T == [Element] {
        lock.withLock { storage.append(element) }
    }
}

private struct NavImmediatePasteProbe: PasteAvailabilityProbing {
    func canPaste(in app: NSRunningApplication?, policy: AppPolicyContext) async -> Bool? { true }
}

private struct MockNavResultHandler: ActionResultHandler {
    @MainActor func handle(_ result: ActionResult, in view: NSView?) async throws {}
    @MainActor func handleWithoutDismissal(_ result: ActionResult, in view: NSView?) async {}
}
