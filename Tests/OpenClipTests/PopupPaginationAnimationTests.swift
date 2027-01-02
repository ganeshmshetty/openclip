import AppKit
import SwiftUI
import XCTest
@testable import Core
@testable import OpenClip

private struct PaginationTestAction: Action, Sendable {
    let id: String
    let title: String
    let isContextual: Bool
    var icon: ActionIcon { .symbol("star") }
    var chrome: ActionChrome {
        ActionChrome(
            badge: .none,
            rowStyle: .standard,
            popupBehavior: .perform,
            source: .builtin,
            requiresLiveSelection: true
        )
    }

    init(id: String, title: String, isContextual: Bool = false) {
        self.id = id
        self.title = title
        self.isContextual = isContextual
    }

    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .none }
}

private struct PaginationTestCompletionAction: Action, WordCompletionProviding, Sendable {
    let id = "builtin.wordCompletion"
    let title = "Word Completion"
    var icon: ActionIcon { .symbol("text.badge.plus") }
    var chrome: ActionChrome {
        ActionChrome(
            badge: .none,
            rowStyle: .standard,
            popupBehavior: .perform,
            source: .builtin,
            requiresLiveSelection: true
        )
    }
    let words: [String]

    init(words: [String]) {
        self.words = words
    }

    @MainActor func isEnabled(for context: ActionContext) -> Bool { !words.isEmpty }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .none }
    @MainActor func fetchCompletions(for text: String) -> [String] { words }
    @MainActor func resolvedCompletions(for context: ActionContext) -> [String] { words }
}

private struct PaginationTestPresenter: ActionPresenting {
    func displayTitle(for action: any Action) -> String { action.title }
    func popupIcon(for action: any Action) -> ActionIcon { action.icon }
    func tableIcon(for action: any Action) -> ActionIcon { action.icon }
}

@MainActor
private final class PaginationManualClock {
    struct Entry {
        let id: Int
        var isCancelled = false
        let action: @MainActor () -> Void
    }

    private var nextID = 0
    private(set) var nextTurnQueue: [Entry] = []
    private(set) var delayedQueue: [Entry] = []

    func makeClock() -> FloatingBarMorphClock {
        FloatingBarMorphClock(
            nextTurn: { [weak self] action in
                guard let self else { return FloatingBarMorphCancellable {} }
                let id = self.nextID
                self.nextID += 1
                self.nextTurnQueue.append(Entry(id: id, action: action))
                return FloatingBarMorphCancellable { [weak self] in
                    if let idx = self?.nextTurnQueue.firstIndex(where: { $0.id == id }) {
                        self?.nextTurnQueue[idx].isCancelled = true
                    }
                }
            },
            after: { [weak self] _, action in
                guard let self else { return FloatingBarMorphCancellable {} }
                let id = self.nextID
                self.nextID += 1
                self.delayedQueue.append(Entry(id: id, action: action))
                return FloatingBarMorphCancellable { [weak self] in
                    if let idx = self?.delayedQueue.firstIndex(where: { $0.id == id }) {
                        self?.delayedQueue[idx].isCancelled = true
                    }
                }
            }
        )
    }

    func flushNextTurns() {
        let snapshot = nextTurnQueue
        nextTurnQueue.removeAll()
        for entry in snapshot where !entry.isCancelled {
            entry.action()
        }
    }

    func flushDelayed() {
        let snapshot = delayedQueue
        delayedQueue.removeAll()
        for entry in snapshot where !entry.isCancelled {
            entry.action()
        }
    }
}

@MainActor
final class PopupPaginationAnimationTests: XCTestCase {
    override func setUp() {
        super.setUp()
        TestIsolation.reset()
    }

    func testDirectionalPageTransitionValuesForForwardAndBackwardDirections() {
        let forward = DirectionalPageTransition(direction: 1, travel: 14, reduceMotion: false)
        XCTAssertEqual(forward.xOffset(for: .willAppear), 14)
        XCTAssertEqual(forward.xOffset(for: .identity), 0)
        XCTAssertEqual(forward.xOffset(for: .didDisappear), -14)
        XCTAssertEqual(forward.scale(for: .willAppear), 0.95)
        XCTAssertEqual(forward.scale(for: .identity), 1.0)
        XCTAssertEqual(forward.scale(for: .didDisappear), 0.95)
        XCTAssertEqual(forward.blurRadius(for: .willAppear), 3.5)
        XCTAssertEqual(forward.blurRadius(for: .identity), 0.0)
        XCTAssertEqual(forward.blurRadius(for: .didDisappear), 3.5)
        XCTAssertEqual(forward.opacity(for: .willAppear), 0.0)
        XCTAssertEqual(forward.opacity(for: .identity), 1.0)
        XCTAssertEqual(forward.opacity(for: .didDisappear), 0.0)

        let backward = DirectionalPageTransition(direction: -1, travel: 14, reduceMotion: false)
        XCTAssertEqual(backward.xOffset(for: .willAppear), -14)
        XCTAssertEqual(backward.xOffset(for: .identity), 0)
        XCTAssertEqual(backward.xOffset(for: .didDisappear), 14)
    }

    func testDirectionalPageTransitionRespectsReduceMotion() {
        let reduced = DirectionalPageTransition(direction: 1, travel: 14, reduceMotion: true)
        XCTAssertEqual(reduced.xOffset(for: .willAppear), 0)
        XCTAssertEqual(reduced.xOffset(for: .identity), 0)
        XCTAssertEqual(reduced.xOffset(for: .didDisappear), 0)
        XCTAssertEqual(reduced.scale(for: .willAppear), 1.0)
        XCTAssertEqual(reduced.scale(for: .identity), 1.0)
        XCTAssertEqual(reduced.scale(for: .didDisappear), 1.0)
        XCTAssertEqual(reduced.blurRadius(for: .willAppear), 0.0)
        XCTAssertEqual(reduced.blurRadius(for: .identity), 0.0)
        XCTAssertEqual(reduced.blurRadius(for: .didDisappear), 0.0)
        XCTAssertEqual(reduced.opacity(for: .willAppear), 0.0)
        XCTAssertEqual(reduced.opacity(for: .identity), 1.0)
        XCTAssertEqual(reduced.opacity(for: .didDisappear), 0.0)
    }

    func testPagedStripLayoutSizesStrictlyToActivePage() {
        let shrinking = PagedStripLayout(activePage: 1) {
            Color.clear
                .frame(width: 300, height: 34)
                .layoutValue(key: PagedStripLayout.PageIndexKey.self, value: 0)
            Color.clear
                .frame(width: 120, height: 34)
                .layoutValue(key: PagedStripLayout.PageIndexKey.self, value: 1)
        }
        let shrinkingHosting = NSHostingView(rootView: shrinking)
        XCTAssertEqual(shrinkingHosting.fittingSize.width, 120, accuracy: 0.5)
        XCTAssertEqual(shrinkingHosting.fittingSize.height, 34, accuracy: 0.5)

        let growing = PagedStripLayout(activePage: 0) {
            Color.clear
                .frame(width: 300, height: 34)
                .layoutValue(key: PagedStripLayout.PageIndexKey.self, value: 0)
            Color.clear
                .frame(width: 120, height: 34)
                .layoutValue(key: PagedStripLayout.PageIndexKey.self, value: 1)
        }
        let growingHosting = NSHostingView(rootView: growing)
        XCTAssertEqual(growingHosting.fittingSize.width, 300, accuracy: 0.5)
        XCTAssertEqual(growingHosting.fittingSize.height, 34, accuracy: 0.5)
    }

    func testMainBarIslandLayoutIgnoresExitingContextualWidth() {
        let exiting = MainBarIslandLayout(showsContextual: false, contextualTrailing: false, spacing: 9) {
            Color.clear
                .frame(width: 78, height: 33.5)
                .layoutValue(key: MainBarIslandLayout.RoleKey.self, value: .contextual)
            Color.clear
                .frame(width: 190, height: 33.5)
                .layoutValue(key: MainBarIslandLayout.RoleKey.self, value: .standard)
        }
        let exitingHosting = NSHostingView(rootView: exiting)
        XCTAssertEqual(exitingHosting.fittingSize.width, 190, accuracy: 0.5)

        let leadingActive = MainBarIslandLayout(showsContextual: true, contextualTrailing: false, spacing: 9) {
            Color.clear
                .frame(width: 78, height: 33.5)
                .layoutValue(key: MainBarIslandLayout.RoleKey.self, value: .contextual)
            Color.clear
                .frame(width: 190, height: 33.5)
                .layoutValue(key: MainBarIslandLayout.RoleKey.self, value: .standard)
        }
        let leadingHosting = NSHostingView(rootView: leadingActive)
        XCTAssertEqual(leadingHosting.fittingSize.width, 277, accuracy: 0.5)

        let trailingActive = MainBarIslandLayout(showsContextual: true, contextualTrailing: true, spacing: 9) {
            Color.clear
                .frame(width: 190, height: 33.5)
                .layoutValue(key: MainBarIslandLayout.RoleKey.self, value: .standard)
            Color.clear
                .frame(width: 78, height: 33.5)
                .layoutValue(key: MainBarIslandLayout.RoleKey.self, value: .contextual)
        }
        let trailingHosting = NSHostingView(rootView: trailingActive)
        XCTAssertEqual(trailingHosting.fittingSize.width, 277, accuracy: 0.5)
    }

    func testPageMorphSettleDelayCoversTransitionDuration() {
        XCTAssertGreaterThan(PopupMetrics.pageMorphSettleDelay, .milliseconds(180))
    }

    func testPopupViewPaginatesThroughFloatingBarMorphWithExpectedAnchors() {
        let store = MemorySettingsStore()
        store.set(SettingKey.popupPageSize, value: 3)
        store.set(SettingKey.popupScale, value: 1)
        store.set(SettingKey.showSearchAllActions, value: true)
        store.set(SettingKey.contextualActionsEnabled, value: true)
        store.set(SettingKey.completionDisplayMode, value: CompletionDisplayMode.inline.rawValue)

        let modeStore = PopupModeStore()
        let shadowInset = PopupMetrics.popupShadowInset
        var panelFrame = NSRect(x: 300, y: 200, width: 300 + 2 * shadowInset, height: 40 + 2 * shadowInset)
        var appliedFrames: [NSRect] = []
        let clock = PaginationManualClock()
        let morph = FloatingBarMorph(
            host: FloatingBarMorphHost(
                currentFrame: { panelFrame },
                screenFrame: { NSRect(x: 0, y: 0, width: 1440, height: 900) },
                applyFrame: { frame, _ in
                    panelFrame = frame
                    appliedFrames.append(frame)
                },
                measureFittingSize: { nil }
            ),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: shadowInset,
            screenPadding: PopupMetrics.popupPadding,
            settleDelay: PopupMetrics.pageMorphSettleDelay,
            initialAnchor: .right
        )

        let actions: [any Action] = [
            PaginationTestCompletionAction(words: ["hello", "helpful"]),
            PaginationTestAction(id: "ctx.open", title: "Open", isContextual: true),
            PaginationTestAction(id: "std.1", title: "One"),
            PaginationTestAction(id: "std.2", title: "Two"),
            PaginationTestAction(id: "std.3", title: "Three"),
            PaginationTestAction(id: "std.4", title: "Four")
        ]
        var hiddenTooltips = 0
        var publishedPages: [Int] = []
        let view = PopupView(
            configuration: PopupViewConfiguration(
                settingsStore: store,
                actions: actions,
                context: ActionContext(selection: SelectionContext(text: "hel")),
                screenWidth: 1440,
                hoverState: PopupHoverState(),
                presenter: PaginationTestPresenter(),
                modeStore: modeStore,
                morph: morph,
                actionCallbacks: .init(onResult: { _ in }),
                interactionCallbacks: .init(
                    onBarNavigationContextChanged: { _, _, page in
                        publishedPages.append(page)
                    },
                    onHideTooltip: {
                        hiddenTooltips += 1
                    }
                )
            )
        )

        let window = NSWindow(
            contentRect: panelFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let hosting = ShadowInsetHostingView(rootView: view)
        hosting.widthMorph = morph
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        XCTAssertEqual(morph.anchor, .right)

        // Swiping while inline completions are expanded must not advance currentPage underneath.
        modeStore.requestPageStep(.next, on: .mainBar)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        clock.flushNextTurns()
        hosting.layoutSubtreeIfNeeded()
        XCTAssertFalse(morph.isMorphing)
        XCTAssertEqual(morph.anchor, .right)
        XCTAssertTrue(appliedFrames.isEmpty)
        XCTAssertEqual(hiddenTooltips, 0)

        // Inline mode opens with completions visible; collapse first to reach actions page 0.
        modeStore.requestCompletionToggle(show: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        clock.flushNextTurns()
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(morph.anchor, .left)
        XCTAssertEqual(publishedPages.last, 0)
        XCTAssertGreaterThanOrEqual(hiddenTooltips, 1)
        clock.flushDelayed()
        XCTAssertFalse(morph.isMorphing)

        // Switching anchor to .right (as a chevron click would) must be preserved by swipe/step requests.
        morph.setAnchor(.right)
        let tooltipsBeforeStep = hiddenTooltips
        modeStore.requestPageStep(.next, on: .mainBar)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        clock.flushNextTurns()
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(morph.anchor, .right)
        XCTAssertGreaterThan(hiddenTooltips, tooltipsBeforeStep)
        XCTAssertTrue(publishedPages.contains(1), "Expected page 1 to be published, got \(publishedPages)")

        // Settle completes cleanly with no stuck morph state.
        clock.flushDelayed()
        XCTAssertFalse(morph.isMorphing)
        XCTAssertNil(morph.activeLayout)

        // Re-expanding completions must switch anchor back to .left.
        modeStore.requestCompletionToggle(show: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        clock.flushNextTurns()
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(morph.anchor, .left)
        clock.flushDelayed()
        XCTAssertFalse(morph.isMorphing)

        // Verify no invalid negative/zero frames were ever applied during morphing.
        for frame in appliedFrames {
            XCTAssertGreaterThan(frame.width, 0)
            XCTAssertGreaterThan(frame.height, 0)
        }
        window.contentView = nil
    }

    func testSubBarExpectedCardWidthMatchesMeasuredBarWidthWithEndInsets() {
        let presenter = PaginationTestPresenter()
        let scale: CGFloat = 1.1
        let endInset = PopupMetrics.subBarEndInset * scale
        let pages: [[any Action]] = [
            [PaginationTestAction(id: "a", title: "Alpha"), PaginationTestAction(id: "b", title: "Beta")],
            [PaginationTestAction(id: "c", title: "Gamma")],
            [PaginationTestAction(id: "d", title: "Delta")]
        ]

        let page0 = GroupSubActionBarView.expectedCardWidth(pages: pages, pageIndex: 0, inlineResults: [:], scale: scale, presenter: presenter)
        let expected0 = PopupPageLayout.measuredBarWidth(
            actions: pages[0],
            hasLeftChevron: false,
            hasRightChevron: true,
            leadingWidth: endInset,
            trailingWidth: endInset,
            scale: scale,
            presenter: presenter
        )
        XCTAssertEqual(page0, expected0)

        let page1 = GroupSubActionBarView.expectedCardWidth(pages: pages, pageIndex: 1, inlineResults: [:], scale: scale, presenter: presenter)
        let expected1 = PopupPageLayout.measuredBarWidth(
            actions: pages[1],
            hasLeftChevron: true,
            hasRightChevron: true,
            leadingWidth: endInset,
            trailingWidth: endInset,
            scale: scale,
            presenter: presenter
        )
        XCTAssertEqual(page1, expected1)

        let page2 = GroupSubActionBarView.expectedCardWidth(pages: pages, pageIndex: 2, inlineResults: [:], scale: scale, presenter: presenter)
        let expected2 = PopupPageLayout.measuredBarWidth(
            actions: pages[2],
            hasLeftChevron: true,
            hasRightChevron: false,
            leadingWidth: endInset,
            trailingWidth: endInset,
            scale: scale,
            presenter: presenter
        )
        XCTAssertEqual(page2, expected2)
        XCTAssertNil(GroupSubActionBarView.expectedCardWidth(pages: pages, pageIndex: 3, inlineResults: [:], scale: scale, presenter: presenter))
    }

    func testSubBarPanelControllerWiresMorphSettleDelayAndPanelReference() {
        let controller = SubBarPanelController()
        XCTAssertEqual(controller.widthMorph.settleDelay, PopupMetrics.pageMorphSettleDelay)
        XCTAssertTrue(controller.panel.widthMorph === controller.widthMorph)
    }

    func testSubBarContentViewPaginatesThroughFloatingBarMorph() {
        let store = MemorySettingsStore()
        store.set(SettingKey.popupPageSize, value: 2)
        let scale: CGFloat = 1.0
        let shadowInset = PopupMetrics.popupShadowInset
        let presenter = PaginationTestPresenter()
        let modeStore = PopupModeStore()
        let hoverState = SubBarHoverState()

        let subActions: [any Action] = [
            PaginationTestAction(id: "s1", title: "One"),
            PaginationTestAction(id: "s2", title: "Two"),
            PaginationTestAction(id: "s3", title: "Three"),
            PaginationTestAction(id: "s4", title: "Four"),
            PaginationTestAction(id: "s5", title: "Five")
        ]
        let pages = GroupSubActionBarView.resolvePages(
            actions: subActions,
            inlineResults: [:],
            screenWidth: 1440,
            scale: scale,
            pageSize: 2,
            presenter: presenter
        )
        XCTAssertEqual(pages.count, 3)

        let page0CardWidth = GroupSubActionBarView.expectedCardWidth(
            pages: pages,
            pageIndex: 0,
            inlineResults: [:],
            scale: scale,
            presenter: presenter
        )!
        var panelFrame = NSRect(
            x: 300,
            y: 200,
            width: page0CardWidth + 2 * shadowInset,
            height: PopupMetrics.barButtonHeight * scale + 2 * shadowInset
        )
        var appliedFrames: [NSRect] = []
        let clock = PaginationManualClock()
        let morph = FloatingBarMorph(
            host: FloatingBarMorphHost(
                currentFrame: { panelFrame },
                screenFrame: { NSRect(x: 0, y: 0, width: 1440, height: 900) },
                applyFrame: { frame, _ in
                    panelFrame = frame
                    appliedFrames.append(frame)
                },
                measureFittingSize: { nil }
            ),
            clock: clock.makeClock(),
            reduceMotion: { false },
            shadowInset: shadowInset,
            screenPadding: PopupMetrics.popupPadding,
            settleDelay: PopupMetrics.pageMorphSettleDelay
        )

        var anchorCallbacks: [PopupPanel.HorizontalAnchor] = []
        var pageChanges: [Int] = []
        var hiddenTooltips = 0

        let contentView = SubBarContentView(
            groupID: "group.test",
            subActions: subActions,
            settingsStore: store,
            effectiveTheme: "dark",
            effectiveColorScheme: .dark,
            scale: scale,
            screenWidth: 1440,
            context: ActionContext(selection: SelectionContext(text: "hello")),
            presenter: presenter,
            modeStore: modeStore,
            morph: morph,
            hoverState: hoverState,
            onResult: { _ in },
            onRunAI: { _ in },
            onRunLoadingAction: { _, _ in },
            onWillPerformAction: { _, _ in true },
            onActionPerformed: { _ in },
            onClickIntent: { .primary },
            onPointerSelectedTarget: nil,
            onPageChanged: { pageChanges.append($0) },
            onHoverChange: { _ in },
            onPaginationAnchor: { anchorCallbacks.append($0) },
            onContentSizeChange: nil,
            onShowTooltip: { _, _, _, _ in },
            onHideTooltip: { hiddenTooltips += 1 }
        )

        let window = NSWindow(
            contentRect: panelFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let hosting = ShadowInsetHostingView(rootView: contentView)
        hosting.widthMorph = morph
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        // Swipe step from page 0 -> page 1 grows for the middle-page chevron using .center anchor.
        modeStore.requestPageStep(.next, on: .subBar)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(morph.anchor, .center)
        XCTAssertTrue(morph.isMorphing)
        XCTAssertTrue(anchorCallbacks.isEmpty, "Live morph must not invoke onPaginationAnchor")

        clock.flushNextTurns()
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(pageChanges, [1])
        XCTAssertEqual(hiddenTooltips, 1)

        // Clickable region excludes the transparent shadow ring and stays within panel bounds.
        let middleClickable = hosting.clickableRect()
        XCTAssertGreaterThan(middleClickable.width, 0)
        XCTAssertLessThanOrEqual(middleClickable.maxX, hosting.bounds.maxX - shadowInset + 0.5)
        XCTAssertGreaterThanOrEqual(middleClickable.minX, hosting.bounds.minX + shadowInset - 0.5)

        clock.flushDelayed()
        XCTAssertFalse(morph.isMorphing)
        XCTAssertNil(morph.activeLayout)

        // Keyboard nav jump back to page 0 uses .right anchor and clears tooltips.
        let tooltipsBeforeNav = hiddenTooltips
        var nav = PopupKeyboardNavigationState()
        nav.isActive = true
        nav.zone = .subBar
        nav.subBarPage = 0
        nav.subBarTarget = .subAction(0)
        modeStore.keyboardNavigation = nav
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(morph.anchor, .right)
        XCTAssertGreaterThan(hiddenTooltips, tooltipsBeforeNav)
        clock.flushNextTurns()
        hosting.layoutSubtreeIfNeeded()
        clock.flushDelayed()
        XCTAssertFalse(morph.isMorphing)
        XCTAssertNil(morph.activeLayout)

        for frame in appliedFrames {
            XCTAssertGreaterThan(frame.width, 0)
            XCTAssertGreaterThan(frame.height, 0)
        }
        window.contentView = nil
    }

    func testSubBarContentViewPaginationRespectsReduceMotion() {
        let store = MemorySettingsStore()
        store.set(SettingKey.popupPageSize, value: 2)
        let scale: CGFloat = 1.0
        let shadowInset = PopupMetrics.popupShadowInset
        let presenter = PaginationTestPresenter()
        let modeStore = PopupModeStore()
        let subActions: [any Action] = [
            PaginationTestAction(id: "r1", title: "One"),
            PaginationTestAction(id: "r2", title: "Two"),
            PaginationTestAction(id: "r3", title: "Three"),
            PaginationTestAction(id: "r4", title: "Four")
        ]
        let panelFrame = NSRect(x: 200, y: 200, width: 140 + 2 * shadowInset, height: 34 + 2 * shadowInset)
        let clock = PaginationManualClock()
        let morph = FloatingBarMorph(
            host: FloatingBarMorphHost(
                currentFrame: { panelFrame },
                screenFrame: { NSRect(x: 0, y: 0, width: 1440, height: 900) },
                applyFrame: { _, _ in },
                measureFittingSize: { nil }
            ),
            clock: clock.makeClock(),
            reduceMotion: { true },
            shadowInset: shadowInset,
            screenPadding: PopupMetrics.popupPadding,
            settleDelay: PopupMetrics.pageMorphSettleDelay
        )

        var pageChanges: [Int] = []
        var hiddenTooltips = 0
        let contentView = SubBarContentView(
            groupID: "group.reduce",
            subActions: subActions,
            settingsStore: store,
            effectiveTheme: "dark",
            effectiveColorScheme: .dark,
            scale: scale,
            screenWidth: 1440,
            context: ActionContext(selection: SelectionContext(text: "hello")),
            presenter: presenter,
            modeStore: modeStore,
            morph: morph,
            hoverState: SubBarHoverState(),
            onResult: { _ in },
            onRunAI: { _ in },
            onRunLoadingAction: { _, _ in },
            onWillPerformAction: { _, _ in true },
            onActionPerformed: { _ in },
            onClickIntent: { .primary },
            onPointerSelectedTarget: nil,
            onPageChanged: { pageChanges.append($0) },
            onHoverChange: { _ in },
            onPaginationAnchor: nil,
            onContentSizeChange: nil,
            onShowTooltip: { _, _, _, _ in },
            onHideTooltip: { hiddenTooltips += 1 }
        )

        let window = NSWindow(
            contentRect: panelFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let hosting = ShadowInsetHostingView(rootView: contentView)
        hosting.widthMorph = morph
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        modeStore.requestPageStep(.next, on: .subBar)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(morph.isMorphing)
        XCTAssertNil(morph.activeLayout)
        XCTAssertEqual(pageChanges, [1])
        XCTAssertGreaterThanOrEqual(hiddenTooltips, 1)
        XCTAssertTrue(clock.nextTurnQueue.isEmpty)
        XCTAssertTrue(clock.delayedQueue.isEmpty)
        window.contentView = nil
    }

    func testPopupViewAddsTrailingControlsDividerWidth() {
        let store = MemorySettingsStore()
        store.set(SettingKey.popupPageSize, value: 3)
        store.set(SettingKey.popupScale, value: 1)
        store.set(SettingKey.contextualActionsEnabled, value: false)
        store.set(SettingKey.completionDisplayMode, value: CompletionDisplayMode.contextual.rawValue)

        let shadowInset = PopupMetrics.popupShadowInset
        let dividerWidth: CGFloat = 1 + 6
        let buttonWidth = PopupMetrics.actionButtonWidth
        let chevronWidth = PopupPageLayout.chevronWidth

        func fittedCardWidth(actions: [any Action], showSearch: Bool) -> (fitted: CGFloat, expected: CGFloat?) {
            store.set(SettingKey.showSearchAllActions, value: showSearch)
            let view = PopupView(
                configuration: PopupViewConfiguration(
                    settingsStore: store,
                    actions: actions,
                    context: ActionContext(selection: SelectionContext(text: "hello")),
                    screenWidth: 1440,
                    hoverState: PopupHoverState(),
                    presenter: PaginationTestPresenter(),
                    modeStore: PopupModeStore(),
                    morph: .detached,
                    actionCallbacks: .init(onResult: { _ in })
                )
            )
            let hosting = NSHostingView(rootView: view)
            let fitted = hosting.fittingSize.width - 2 * shadowInset
            return (fitted, view.expectedCardWidth(forPage: 0))
        }

        let singlePageActions: [any Action] = [
            PaginationTestAction(id: "s1", title: "One"),
            PaginationTestAction(id: "s2", title: "Two")
        ]
        let singleNoSearch = fittedCardWidth(actions: singlePageActions, showSearch: false)
        XCTAssertEqual(singleNoSearch.expected ?? -1, 2 * buttonWidth, accuracy: 0.5)
        XCTAssertEqual(singleNoSearch.fitted, 2 * buttonWidth, accuracy: 0.5)

        let singleWithSearch = fittedCardWidth(actions: singlePageActions, showSearch: true)
        let expectedSingleWithSearch = 2 * buttonWidth + dividerWidth + buttonWidth
        XCTAssertEqual(singleWithSearch.expected ?? -1, expectedSingleWithSearch, accuracy: 0.5)
        XCTAssertEqual(singleWithSearch.fitted, expectedSingleWithSearch, accuracy: 0.5)

        let multiPageActions: [any Action] = [
            PaginationTestAction(id: "m1", title: "One"),
            PaginationTestAction(id: "m2", title: "Two"),
            PaginationTestAction(id: "m3", title: "Three"),
            PaginationTestAction(id: "m4", title: "Four")
        ]
        let multiWithSearch = fittedCardWidth(actions: multiPageActions, showSearch: true)
        let expectedMultiWithSearch = 3 * buttonWidth + dividerWidth + chevronWidth + buttonWidth
        XCTAssertEqual(multiWithSearch.expected ?? -1, expectedMultiWithSearch, accuracy: 0.5)
        XCTAssertEqual(multiWithSearch.fitted, expectedMultiWithSearch, accuracy: 0.5)

        let multiNoSearch = fittedCardWidth(actions: multiPageActions, showSearch: false)
        let expectedMultiNoSearch = 3 * buttonWidth + dividerWidth + chevronWidth
        XCTAssertEqual(multiNoSearch.expected ?? -1, expectedMultiNoSearch, accuracy: 0.5)
        XCTAssertEqual(multiNoSearch.fitted, expectedMultiNoSearch, accuracy: 0.5)
    }
}
