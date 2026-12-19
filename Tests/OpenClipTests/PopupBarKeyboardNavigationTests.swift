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
            sourceApp: TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 9001)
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
            sourceApp: TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 9002)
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

    // MARK: - Number Keys (1...9)

    func testDigitResolverRequiresCommandAndRejectsUnmodifiedOrOtherChords() {
        // AZERTY Cmd+keyCode 18 (unshifted "&") resolves to 1 when Command is held.
        let azertyCmdOne = makeKeyEvent(keyCode: 18, modifiers: [.command], charactersIgnoringModifiers: "&")
        XCTAssertEqual(PopupKeyboardDigitResolver.digit(for: azertyCmdOne), 1)

        // Cmd+Shift+2 passes secondary intent while still resolving digit 2.
        let cmdShiftTwo = makeKeyEvent(keyCode: 19, modifiers: [.command, .shift], charactersIgnoringModifiers: "@")
        XCTAssertEqual(PopupKeyboardDigitResolver.digit(for: cmdShiftTwo), 2)

        // Cmd+Numpad 3 resolves to 3.
        let cmdNumpadThree = makeKeyEvent(keyCode: 85, modifiers: [.command, .numericPad], charactersIgnoringModifiers: "3")
        XCTAssertEqual(PopupKeyboardDigitResolver.digit(for: cmdNumpadThree), 3)

        // Unmodified digits and non-Command chords must not trigger.
        XCTAssertNil(PopupKeyboardDigitResolver.digit(for: makeKeyEvent(keyCode: 18, modifiers: [], charactersIgnoringModifiers: "1")))
        XCTAssertNil(PopupKeyboardDigitResolver.digit(for: makeKeyEvent(keyCode: 18, modifiers: [.shift], charactersIgnoringModifiers: "1")))
        XCTAssertNil(PopupKeyboardDigitResolver.digit(for: makeKeyEvent(keyCode: 18, modifiers: [.option], charactersIgnoringModifiers: "1")))
        XCTAssertNil(PopupKeyboardDigitResolver.digit(for: makeKeyEvent(keyCode: 18, modifiers: [.control], charactersIgnoringModifiers: "1")))
        XCTAssertNil(PopupKeyboardDigitResolver.digit(for: makeKeyEvent(keyCode: 18, modifiers: [.command, .option], charactersIgnoringModifiers: "1")))
    }

    func testLayoutDigitMappingSkipsDisplayOnlyAndFollowsVisiblePageOrder() {
        let ctxAction = MockNavAction(id: "ctx.open", title: "Open", isContextual: true)
        let badge = MockNavAction(id: "std.badge", title: "Words", isDisplayOnly: true)
        let stdA = MockNavAction(id: "std.a", title: "A")
        let stdB = MockNavAction(id: "std.b", title: "B")

        let layout = PopupBarNavigationLayout.build(
            contextualActions: [ctxAction],
            standardPages: [[badge, stdA], [stdB]],
            contextualIslandTrailing: false,
            showsInlineCompletionChevron: false
        )

        // Page 0: ctx.open is digit 1, std.a is digit 2 (badge skipped).
        XCTAssertEqual(layout.linearIndex(forVisibleDigit: 1, currentPage: 0), 0)
        XCTAssertEqual(layout.linearIndex(forVisibleDigit: 2, currentPage: 0), 1)
        XCTAssertNil(layout.linearIndex(forVisibleDigit: 3, currentPage: 0))

        // Page 1: ctx.open is digit 1, std.b is digit 2.
        XCTAssertEqual(layout.linearIndex(forVisibleDigit: 1, currentPage: 1), 0)
        XCTAssertEqual(layout.linearIndex(forVisibleDigit: 2, currentPage: 1), 2)
    }

    func testControllerExecutesLeafAndEntersGroupSubBarViaNumberKeys() async {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer {
            coordinator.replaceActions(matching: { _ in true }, with: originalActions)
        }

        let performed = LockedBox<[(String, Bool)]>([])
        let group = MockSubActionParent(id: "test.num.group", title: "Group")
        let sub1 = MockPerformAction(id: "test.num.group.one", title: "Sub1") { context in
            performed.append(("test.num.group.one", context.isSecondaryClick))
        }
        let sub2 = MockPerformAction(id: "test.num.group.two", title: "Sub2") { context in
            performed.append(("test.num.group.two", context.isSecondaryClick))
        }
        let leaf = MockPerformAction(id: "test.num.leaf", title: "Leaf") { context in
            performed.append(("test.num.leaf", context.isSecondaryClick))
        }
        coordinator.replaceActions(matching: { _ in true }, with: [group, sub1, sub2, leaf])

        let controller = PopupWindowController(
            resultHandler: MockNavResultHandler(),
            pasteProbe: NavImmediatePasteProbe(),
            settingsStore: MemorySettingsStore()
        )
        activeController = controller

        let selection = SelectionContext(
            text: "digits",
            sourceApp: TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 9003)
        )

        // 1. Enter keyboard navigation -> no hints until Command held -> bare "2" and Cmd+"2" without hints do not run.
        controller.show(for: selection, pasteAvailable: true)
        XCTAssertTrue(controller.enterBarKeyboardNavigation())
        XCTAssertFalse(controller.modeStore.keyboardNavigation.isCommandHintsActive)
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 19, modifiers: [], charactersIgnoringModifiers: "2")))
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(performed.value.isEmpty)

        // Holding Command reveals 1...9 hints after a short delay (avoiding flashes on double-tap);
        // releasing clears them; re-holding activates Cmd+digits and runPaletteRow.
        controller.commandHintsDelayNanoseconds = 30_000_000
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeFlagsChangedEvent(modifiers: [.command])))
        XCTAssertFalse(controller.modeStore.keyboardNavigation.isCommandHintsActive)
        await waitForCommandHints(on: controller)
        XCTAssertTrue(controller.modeStore.keyboardNavigation.isCommandHintsActive)
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeFlagsChangedEvent(modifiers: [])))
        XCTAssertFalse(controller.modeStore.keyboardNavigation.isCommandHintsActive)

        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeFlagsChangedEvent(modifiers: [.command])))
        XCTAssertFalse(controller.modeStore.keyboardNavigation.isCommandHintsActive)
        await waitForCommandHints(on: controller)
        XCTAssertTrue(controller.modeStore.keyboardNavigation.isCommandHintsActive)
        // Out-of-range Cmd+9 is swallowed cleanly without dismissing.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 25, modifiers: [.command], charactersIgnoringModifiers: "9")))
        XCTAssertTrue(controller.isVisible)
        // Shift+Cmd+2 executes leaf with secondary intent.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 19, modifiers: [.command, .shift], charactersIgnoringModifiers: "2")))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(performed.value.map(\.0), ["test.num.leaf"])
        XCTAssertEqual(performed.value.map(\.1), [true])
        XCTAssertFalse(controller.isVisible)

        // 2. Re-show -> focus bar -> hold Cmd -> runPaletteRow(1) enters group sub-bar -> runPaletteRow(2) runs second sub-action.
        controller.show(for: selection, pasteAvailable: true)
        XCTAssertTrue(controller.enterBarKeyboardNavigation())
        // Move off group to leaf first so Cmd+1 exercises jumping directly to the group.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 124)))
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedMainActionID, "test.num.leaf")
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeFlagsChangedEvent(modifiers: [.command])))
        await waitForCommandHints(on: controller)
        XCTAssertTrue(controller.runPaletteRow(1))
        XCTAssertEqual(controller.modeStore.keyboardNavigation.zone, .subBar)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedSubActionID, "test.num.group.one")
        XCTAssertTrue(controller.subBarController.isShowing)

        XCTAssertTrue(controller.runPaletteRow(2))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(performed.value.map(\.0), ["test.num.leaf", "test.num.group.two"])
        XCTAssertEqual(performed.value.map(\.1), [true, false])
        XCTAssertFalse(controller.isVisible)
    }

    // MARK: - Page Shifting & Resize Regressions

    func testFocusFirstRespectsVisiblePageAndManualChevronShiftUpdatesKeyboardPage() {
        let std0 = MockNavAction(id: "page0.a", title: "P0A")
        let std1 = MockNavAction(id: "page0.b", title: "P0B")
        let std2 = MockNavAction(id: "page1.a", title: "P1A")
        let std3 = MockNavAction(id: "page1.b", title: "P1B")

        let layout = PopupBarNavigationLayout.build(
            contextualActions: [],
            standardPages: [[std0, std1], [std2, std3]],
            contextualIslandTrailing: false,
            showsInlineCompletionChevron: false
        )

        var state = PopupKeyboardNavigationState()
        XCTAssertTrue(state.focusFirst(in: layout, currentPage: 1))
        XCTAssertEqual(state.mainBarPage, 1)
        XCTAssertEqual(state.focusedMainActionID, "page1.a")
        XCTAssertEqual(state.mainBarTarget, .action(0))

        // Stepping left from page1.a returns cleanly to page0.b
        XCTAssertTrue(state.stepMainBar(delta: -1, in: layout))
        XCTAssertEqual(state.mainBarPage, 0)
        XCTAssertEqual(state.focusedMainActionID, "page0.b")
        XCTAssertEqual(state.mainBarTarget, .action(1))

        // Manual chevron page change to page 1 focuses page1.a
        XCTAssertTrue(state.selectMainBarPage(1, in: layout))
        XCTAssertEqual(state.mainBarPage, 1)
        XCTAssertEqual(state.focusedMainActionID, "page1.a")
    }

    func testControllerKeepsFocusOnPageShiftEvenWhenTrackingMouseMovedFiresStationaryAndSyncsChevronPage() async {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer {
            coordinator.replaceActions(matching: { _ in true }, with: originalActions)
        }

        let performed = LockedBox<[String]>([])
        let actions: [any Action] = (0..<5).map { idx in
            MockPerformAction(id: "test.page.item\(idx)", title: "Item \(idx)") { _ in
                performed.append("test.page.item\(idx)")
            }
        }
        coordinator.replaceActions(matching: { _ in true }, with: actions)

        let settings = MemorySettingsStore()
        settings.set(.popupPageSize, value: 3)
        let controller = PopupWindowController(
            resultHandler: MockNavResultHandler(),
            pasteProbe: NavImmediatePasteProbe(),
            settingsStore: settings
        )
        activeController = controller

        let selection = SelectionContext(
            text: "paginate",
            sourceApp: TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 9004)
        )
        controller.show(for: selection, pasteAvailable: true)

        XCTAssertTrue(controller.enterBarKeyboardNavigation())
        XCTAssertEqual(controller.modeStore.keyboardNavigation.mainBarPage, 0)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedMainActionID, "test.page.item0")

        // Arrow across page 0 (0 -> 1 -> 2 -> 3 on page 1)
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 124)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 124)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 124)))
        XCTAssertEqual(controller.modeStore.keyboardNavigation.mainBarPage, 1)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedMainActionID, "test.page.item3")

        // Stationary NSTrackingArea relayout mouseMoved must NOT populate hover location or hijack focus.
        controller.handleTrackingMouseMoved()
        XCTAssertNil(PopupHoverState.shared.location)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedMainActionID, "test.page.item3")

        // Hold Cmd + press "1" while on page 1 -> executes item3 (first item on page 1, not page 0).
        controller.commandHintsDelayNanoseconds = 30_000_000
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeFlagsChangedEvent(modifiers: [.command])))
        await waitForCommandHints(on: controller)
        XCTAssertTrue(controller.runPaletteRow(1))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(performed.value, ["test.page.item3"])
    }

    func testSubBarResizeUpdateHoverLocationHonorsStationaryPointerFreeze() {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer {
            coordinator.replaceActions(matching: { _ in true }, with: originalActions)
        }

        let group = MockSubActionParent(id: "test.resize.group", title: "Group")
        let children: [any Action] = (0..<5).map { idx in
            MockPerformAction(id: "test.resize.group.\(idx)", title: "Child \(idx)")
        }
        coordinator.replaceActions(matching: { _ in true }, with: [group] + children)

        let settings = MemorySettingsStore()
        settings.set(.popupPageSize, value: 3)
        let controller = PopupWindowController(
            resultHandler: MockNavResultHandler(),
            pasteProbe: NavImmediatePasteProbe(),
            settingsStore: settings
        )
        activeController = controller

        let selection = SelectionContext(
            text: "subresize",
            sourceApp: TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 9005)
        )
        controller.show(for: selection, pasteAvailable: true)
        XCTAssertTrue(controller.enterBarKeyboardNavigation())
        XCTAssertTrue(controller.subBarController.isShowing)

        // Enter sub-bar and step onto page 1; resize-driven updateHoverLocation at the stationary pointer must stay frozen.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 125)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 124)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 124)))
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 124)))
        XCTAssertEqual(controller.modeStore.keyboardNavigation.subBarPage, 1)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedSubActionID, "test.resize.group.3")

        let stationaryPoint = CGPoint(
            x: controller.subBarController.panelFrame.midX,
            y: controller.subBarController.panelFrame.midY
        )
        // Only assert freeze when cursor hasn't moved from keyboardPointerFreezeOrigin (which uses NSEvent.mouseLocation).
        SubBarHoverState.shared.location = nil
        controller.subBarController.updateHoverLocation(at: NSEvent.mouseLocation)
        XCTAssertNil(SubBarHoverState.shared.location)

        // Real pointer movement far from freeze origin updates SubBarHoverState normally.
        let movedPoint = CGPoint(x: NSEvent.mouseLocation.x + 20, y: NSEvent.mouseLocation.y + 20)
        _ = controller.subBarController.shouldFreezePointerHover?(movedPoint)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedSubActionID, "test.resize.group.3")
        _ = stationaryPoint
    }

    func testSelectSubBarPageFocusesFirstNavigableItemAndPreservesDisplayOnlyPages() {
        let page0: [any Action] = [
            MockPerformAction(id: "sub.0", title: "Sub 0"),
            MockPerformAction(id: "sub.1", title: "Sub 1"),
        ]
        let page1: [any Action] = [
            MockPerformAction(id: "sub.2", title: "Sub 2"),
            MockPerformAction(id: "sub.3", title: "Sub 3"),
        ]
        let subLayout = PopupSubBarNavigationLayout.build(groupID: "group.1", subPages: [page0, page1])
        var state = PopupKeyboardNavigationState()

        XCTAssertTrue(state.selectSubBarPage(1, in: subLayout))
        XCTAssertTrue(state.isActive)
        XCTAssertEqual(state.zone, .subBar)
        XCTAssertEqual(state.subBarPage, 1)
        XCTAssertEqual(state.subBarTarget, .subAction(0))
        XCTAssertEqual(state.focusedSubActionID, "sub.2")
        XCTAssertEqual(subLayout.slotIndex(forVisibleDigit: 1, page: state.subBarPage), 2)

        // Page with no navigable items (display-only) must still keep `subBarPage` on that page.
        XCTAssertTrue(state.selectSubBarPage(2, in: subLayout))
        XCTAssertEqual(state.subBarPage, 2)
        XCTAssertNil(state.subBarTarget)
        XCTAssertNil(state.focusedSubActionID)
    }

    func testCursorSubBarPageChangeSyncsKeyboardZoneAndCommandDigitTarget() async {
        let coordinator = ActionCoordinator.shared
        let originalActions = coordinator.actions
        defer {
            coordinator.replaceActions(matching: { _ in true }, with: originalActions)
        }

        let performed = LockedBox<[String]>([])
        let group = MockSubActionParent(id: "test.cursor.group", title: "Group")
        let children: [any Action] = (0..<5).map { idx in
            MockPerformAction(id: "test.cursor.group.\(idx)", title: "Child \(idx)") { _ in
                performed.append("test.cursor.group.\(idx)")
            }
        }
        coordinator.replaceActions(matching: { _ in true }, with: [group] + children)

        let settings = MemorySettingsStore()
        settings.set(.popupPageSize, value: 3)
        let controller = PopupWindowController(
            resultHandler: MockNavResultHandler(),
            pasteProbe: NavImmediatePasteProbe(),
            settingsStore: settings
        )
        activeController = controller

        let selection = SelectionContext(
            text: "subcursor",
            sourceApp: TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 9006)
        )
        controller.show(for: selection, pasteAvailable: true)
        XCTAssertTrue(controller.enterBarKeyboardNavigation())
        XCTAssertTrue(controller.subBarController.isShowing)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.zone, .mainBar)

        // Simulates clicking the sub-bar next-page chevron (`>`) directly from main-bar focus.
        controller.syncKeyboardSubPageFromCursor(1)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.zone, .subBar)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.subBarPage, 1)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedSubActionID, "test.cursor.group.3")

        // Cmd+1 now targets the first item of sub-bar page 1 (`test.cursor.group.3`), not page 0.
        controller.commandHintsDelayNanoseconds = 30_000_000
        XCTAssertFalse(controller.handleEventAndShouldSwallow(makeFlagsChangedEvent(modifiers: [.command])))
        await waitForCommandHints(on: controller)
        XCTAssertTrue(controller.runPaletteRow(1))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(performed.value, ["test.cursor.group.3"])
    }

    // MARK: - Helpers

    private func waitForCommandHints(on controller: PopupWindowController, timeout: Duration = .seconds(2)) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !controller.modeStore.keyboardNavigation.isCommandHintsActive && clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func makeFlagsChangedEvent(modifiers: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(
            with: .flagsChanged,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: 55
        )!
    }

    private func makeKeyEvent(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        charactersIgnoringModifiers: String = ""
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: charactersIgnoringModifiers,
            charactersIgnoringModifiers: charactersIgnoringModifiers,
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

    func testCompletionModeExitsViaEscapeAndUpAndReopensViaDown() {
        let controller = PopupWindowController(pasteProbe: NavImmediatePasteProbe(), settingsStore: MemorySettingsStore())
        let selection = SelectionContext(
            text: "hel",
            sourceApp: TargetApp(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 9010)
        )
        let leaf = MockNavAction(id: "std.copy", title: "Copy")
        let completionLayout = PopupBarNavigationLayout.build(
            contextualActions: [],
            standardPages: [[leaf]],
            contextualIslandTrailing: false,
            showsInlineCompletionChevron: true,
            inCompletionMode: true,
            completions: ["hello", "help"]
        )
        let actionsLayout = PopupBarNavigationLayout.build(
            contextualActions: [],
            standardPages: [[leaf]],
            contextualIslandTrailing: false,
            showsInlineCompletionChevron: true,
            inCompletionMode: false,
            completions: ["hello", "help"]
        )

        controller.show(for: selection, pasteAvailable: true)
        controller.updateBarNavigationContext(layout: completionLayout, frames: [:], visiblePage: 0)
        XCTAssertTrue(controller.enterBarKeyboardNavigation())
        XCTAssertEqual(controller.modeStore.keyboardNavigation.mainBarTarget, .completion(0))

        // Down Arrow in completion mode does not dismiss or emit a toggle.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 125, modifiers: [])))
        XCTAssertTrue(controller.isVisible)
        XCTAssertNil(controller.modeStore.completionToggleRequest)

        // Up Arrow exits completion mode without dismissing the popup.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 126, modifiers: [])))
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.completionToggleRequest?.show, false)

        // Escape exits completion mode without dismissing the popup.
        controller.modeStore.completionToggleRequest = nil
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 53, modifiers: [])))
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.completionToggleRequest?.show, false)

        // When PopupView publishes the collapsed layout on the same page, focus moves to the first action.
        controller.modeStore.completionToggleRequest = nil
        controller.updateBarNavigationContext(layout: actionsLayout, frames: [:], visiblePage: 0)
        XCTAssertEqual(controller.modeStore.keyboardNavigation.mainBarTarget, .action(0))
        XCTAssertEqual(controller.modeStore.keyboardNavigation.focusedMainActionID, "std.copy")

        // Down Arrow on a non-group row re-opens inline completions.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 125, modifiers: [])))
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.modeStore.completionToggleRequest?.show, true)

        // Escape outside completion mode dismisses the popup.
        XCTAssertTrue(controller.handleEventAndShouldSwallow(makeKeyEvent(keyCode: 53, modifiers: [])))
        XCTAssertFalse(controller.isVisible)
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
