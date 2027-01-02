// PopupPageLayoutTests.swift
// OpenClipTests

import XCTest
import SwiftUI
@testable import OpenClip
@testable import Core

@MainActor
final class PopupPageLayoutTests: XCTestCase {
    private struct StubAction: Action, Sendable {
        let id: String
        let title: String
        let icon: ActionIcon
        var chrome: ActionChrome { ActionChrome(badge: .none, rowStyle: .standard, popupBehavior: .perform, source: .builtin) }
        @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
        @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .none }
    }

    private struct InlineStubAction: Action, Sendable {
        let id: String
        let title: String
        let icon: ActionIcon = .symbol("wand.and.stars")
        var chrome: ActionChrome { ActionChrome(badge: .none, rowStyle: .standard, popupBehavior: .perform, source: .builtin, isInlineResult: true) }
        @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
        @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .none }
    }

    func testScaleMultiplierLevels() {
        XCTAssertEqual(PopupMetrics.scaleMultiplier(for: 1), 1.00, accuracy: 0.001)
        XCTAssertEqual(PopupMetrics.scaleMultiplier(for: 2), 1.10, accuracy: 0.001)
        XCTAssertEqual(PopupMetrics.scaleMultiplier(for: 3), 1.22, accuracy: 0.001)
        XCTAssertEqual(PopupMetrics.scaleMultiplier(for: 4), 1.35, accuracy: 0.001)
        XCTAssertEqual(PopupMetrics.scaleMultiplier(for: 5), 1.35, accuracy: 0.001)
        XCTAssertEqual(PopupMetrics.scaleMultiplier(for: 99), 1.35, accuracy: 0.001)
        XCTAssertEqual(PopupMetrics.scaleMultiplier(for: 0), 1.10, accuracy: 0.001)
    }

    func testSearchAndResultCardScaling() {
        let baseHeight = PopupSearchView.resultsHeight(forRows: 4, scale: 1.0)
        let scaledHeight = PopupSearchView.resultsHeight(forRows: 4, scale: 1.35)
        let expectedWindowScale = PopupMetrics.paletteWindowScale(for: 1.35)
        XCTAssertEqual(expectedWindowScale, 1.1575, accuracy: 0.001)
        XCTAssertEqual(scaledHeight, baseHeight * expectedWindowScale, accuracy: 0.001)

        let baseCardWidth = ResultCardView.cardWidth(
            naturalTextWidth: 0,
            showsFollowUp: false,
            isUserSized: false,
            userWidth: nil,
            scale: 1.0
        )
        let scaledCardWidth = ResultCardView.cardWidth(
            naturalTextWidth: 0,
            showsFollowUp: false,
            isUserSized: false,
            userWidth: nil,
            scale: 1.22
        )
        XCTAssertEqual(baseCardWidth, PopupMetrics.aiCardMinWidth, accuracy: 0.001)
        XCTAssertEqual(scaledCardWidth, PopupMetrics.aiCardMinWidth * 1.22, accuracy: 0.001)
    }

    func testEstimatedItemWidth() {
        let symbol = StubAction(id: "1", title: "Copy", icon: .symbol("doc.on.doc"))
        let shortText = StubAction(id: "2", title: "OK", icon: .text("OK"))
        let longText = StubAction(id: "3", title: "Formal Tone", icon: .text("Formal Tone"))

        XCTAssertEqual(PopupPageLayout.estimatedItemWidth(for: symbol), PopupMetrics.actionButtonWidth)
        XCTAssertEqual(PopupPageLayout.estimatedItemWidth(for: shortText), PopupMetrics.actionButtonWidth)
        let longWidth = PopupPageLayout.estimatedItemWidth(for: longText)
        XCTAssertGreaterThan(longWidth, PopupMetrics.actionButtonWidth)
        XCTAssertLessThanOrEqual(longWidth, 144.0)

        // Scale scaling
        let scaledSymbol = PopupPageLayout.estimatedItemWidth(for: symbol, scale: 1.2)
        XCTAssertEqual(scaledSymbol, PopupMetrics.actionButtonWidth * 1.2, accuracy: 0.001)
    }

    func testCJKTextWidthIsNotUnderestimated() {
        let twoCJK = StubAction(id: "cjk2", title: "翻译", icon: .text("翻译"))
        let fourCJK = StubAction(id: "cjk4", title: "正式语气", icon: .text("正式语气"))
        let fourLatin = StubAction(id: "lat4", title: "Copy", icon: .text("Copy"))
        XCTAssertGreaterThan(PopupPageLayout.estimatedItemWidth(for: twoCJK), PopupMetrics.actionButtonWidth)
        XCTAssertGreaterThan(PopupPageLayout.estimatedItemWidth(for: fourCJK),
                             PopupPageLayout.estimatedItemWidth(for: fourLatin))
    }

    func testEmojiTextWidthIsNotUnderestimated() {
        let emoji = StubAction(id: "emoji3", title: "x", icon: .text("👍👍👍"))
        let latin = StubAction(id: "lat3", title: "x", icon: .text("abc"))
        XCTAssertGreaterThan(PopupPageLayout.estimatedItemWidth(for: emoji),
                             PopupPageLayout.estimatedItemWidth(for: latin))
    }

    func testComputePagesSinglePageFit() {
        let actions = (0..<4).map {
            StubAction(id: "act.\($0)", title: "Action \($0)", icon: .symbol("star"))
        }

        let pages = PopupPageLayout.computePages(
            actions: actions,
            leadingWidth: 0,
            trailingWidth: PopupMetrics.actionButtonWidth,
            maxBudget: 340.0
        )

        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages.first?.count, 4)
    }

    func testComputePagesMultiPagePackingWithChevrons() {
        // 12 icon actions = 12 * actionButtonWidth > 340pt
        let actions = (0..<12).map {
            StubAction(id: "act.\($0)", title: "Action \($0)", icon: .symbol("star"))
        }

        let pages = PopupPageLayout.computePages(
            actions: actions,
            leadingWidth: PopupPageLayout.chevronWidth, // completion chevron
            trailingWidth: PopupMetrics.actionButtonWidth, // search button
            maxBudget: 340.0
        )

        XCTAssertGreaterThan(pages.count, 1, "Must split across multiple pages when total width exceeds budget")
        let flat = pages.flatMap { $0.map(\.id) }
        XCTAssertEqual(flat, actions.map(\.id), "All actions must be preserved across pages without loss")
    }

    func testComputePagesWithWideTextActions() {
        let textActions = (0..<6).map {
            StubAction(id: "ai.\($0)", title: "Text Action \($0)", icon: .text("Very Long Action Label \($0)"))
        }

        let pages = PopupPageLayout.computePages(
            actions: textActions,
            leadingWidth: 0,
            trailingWidth: 0,
            maxBudget: 260.0 // Compact budget
        )

        XCTAssertGreaterThan(pages.count, 1)
        for page in pages {
            let width = PopupPageLayout.measuredBarWidth(
                actions: page,
                hasLeftChevron: true,
                hasRightChevron: true
            )
            XCTAssertLessThanOrEqual(width, 260.0 + 2 * PopupPageLayout.chevronWidth)
        }
    }

    func testInlinePreviewRepacksPagesAtRenderedWidth() {
        let actions = (0..<6).map { InlineStubAction(id: "inline.\($0)", title: "Inline \($0)") }
        let results = Dictionary(uniqueKeysWithValues: actions.map { ($0.id, InlineResultValue.text("1,234,567.89 USD")) })

        // Six icon buttons fit the budget; the rendered preview text does not.
        let iconPacked = PopupPageLayout.computePages(actions: actions, maxBudget: 260.0)
        let previewPacked = PopupPageLayout.computePages(actions: actions, inlineResults: results, maxBudget: 260.0)

        XCTAssertEqual(iconPacked.count, 1)
        XCTAssertGreaterThan(previewPacked.count, 1, "Preview text must re-pack the page at its rendered width")
        XCTAssertEqual(iconPacked.flatMap { $0.map(\.id) }, previewPacked.flatMap { $0.map(\.id) }, "No action may be lost across re-packing")

        let width = PopupPageLayout.estimatedItemWidth(for: actions[0], inlineResult: .text("1,234,567.89 USD"))
        XCTAssertGreaterThan(width, PopupMetrics.actionButtonWidth)
        XCTAssertLessThanOrEqual(width, PopupMetrics.inlineResultMaxWidth + 2 * PopupMetrics.inlineResultHorizontalPadding + 0.001)
    }

    func testMeasuredBarWidth() {
        let a1 = StubAction(id: "1", title: "A", icon: .symbol("star"))
        let a2 = StubAction(id: "2", title: "B", icon: .symbol("star"))

        let withoutChevrons = PopupPageLayout.measuredBarWidth(
            actions: [a1, a2],
            hasLeftChevron: false,
            hasRightChevron: false,
            leadingWidth: PopupPageLayout.chevronWidth,
            trailingWidth: PopupMetrics.actionButtonWidth
        )
        XCTAssertEqual(withoutChevrons, PopupPageLayout.chevronWidth + PopupMetrics.actionButtonWidth + 2 * PopupMetrics.actionButtonWidth)

        let withChevrons = PopupPageLayout.measuredBarWidth(
            actions: [a1, a2],
            hasLeftChevron: true,
            hasRightChevron: true,
            leadingWidth: PopupPageLayout.chevronWidth,
            trailingWidth: PopupMetrics.actionButtonWidth
        )
        XCTAssertEqual(withChevrons, PopupPageLayout.chevronWidth + PopupMetrics.actionButtonWidth + 2 * PopupMetrics.actionButtonWidth + 2 * PopupPageLayout.chevronWidth)
    }

    private func makePopupContext(text: String = "hello") -> ActionContext {
        ActionContext(selection: SelectionContext(
            text: text,
            sourceApp: TargetApp(bundleID: "com.test", name: "Test"),
            cursorPosition: CGPoint(x: 300, y: 300)
        ))
    }

    @MainActor
    func testPopupViewCachesDisplayActionsPagesAndVisibleBarActions() {
        let settings = MemorySettingsStore()
        settings.set(.popupPageSize, value: 2)
        settings.set(.showSearchAllActions, value: false)
        let actions: [any Action] = (0..<5).map {
            StubAction(id: "act.\($0)", title: "Action \($0)", icon: .symbol("star"))
        }
        let modeStore = PopupModeStore()
        let view = PopupView(
            settingsStore: settings,
            actions: actions,
            context: makePopupContext(),
            screenWidth: 1200,
            modeStore: modeStore,
            onResult: { _ in }
        )

        XCTAssertEqual(view.displayActions.map(\.id), actions.map(\.id))
        XCTAssertEqual(view.pages.map(\.count), [2, 2, 1])
        XCTAssertEqual(view.pagedStandardActions.map(\.id), ["act.0", "act.1"])
        XCTAssertEqual(view.visibleBarActions.map(\.id), ["act.0", "act.1"])
        XCTAssertEqual(view.pages.flatMap { $0 }.map(\.id), actions.map(\.id))
        // Repeated reads are served from the memoized layout snapshot.
        XCTAssertEqual(view.visibleBarActions.map(\.id), ["act.0", "act.1"])
    }

    @MainActor
    func testPopupViewCachedPagesUpdateWithInlineResults() {
        let settings = MemorySettingsStore()
        settings.set(.popupPageSize, value: 6)
        settings.set(.showSearchAllActions, value: false)
        let actions: [any Action] = (0..<5).map {
            InlineStubAction(id: "inline.\($0)", title: "Inline \($0)")
        }
        let modeStore = PopupModeStore()
        let view = PopupView(
            settingsStore: settings,
            actions: actions,
            context: makePopupContext(),
            screenWidth: 700,
            modeStore: modeStore,
            onResult: { _ in }
        )
        XCTAssertEqual(view.pages.count, 1)
        XCTAssertEqual(view.pages.flatMap { $0 }.map(\.id), actions.map(\.id))

        modeStore.inlineResults = Dictionary(uniqueKeysWithValues: actions.map {
            ($0.id, InlineResultValue.text("1,234,567.89 USD"))
        })
        XCTAssertGreaterThan(view.pages.count, 1, "Inline preview updates must invalidate and re-pack the cached pages")
        XCTAssertEqual(view.pages.flatMap { $0 }.map(\.id), actions.map(\.id))
        XCTAssertFalse(view.pagedStandardActions.isEmpty)
    }

    @MainActor
    func testPopupViewCachedVisibleBarActionsRespectContextualIslandPosition() {
        let actions: [any Action] = [
            StubAction(id: "std.a", title: "A", icon: .symbol("star")),
            StubAction(id: "builtin.calculate", title: "Calculate", icon: .symbol("plus")),
            StubAction(id: "std.b", title: "B", icon: .symbol("star"))
        ]

        func visibleIDs(position: ContextualPillPosition) -> (visible: [String], contextual: [String]) {
            let settings = MemorySettingsStore()
            settings.set(.contextualActionsEnabled, value: true)
            settings.set(.contextualPillPosition, value: position.rawValue)
            settings.set(.showSearchAllActions, value: false)
            let view = PopupView(
                settingsStore: settings,
                actions: actions,
                context: makePopupContext(),
                screenWidth: 1200,
                modeStore: PopupModeStore(),
                onResult: { _ in }
            )
            return (
                view.visibleBarActions.map(\.id),
                view.visibleContextualIslandActions.map(\.id)
            )
        }

        let leading = visibleIDs(position: .left)
        XCTAssertEqual(leading.contextual, ["builtin.calculate"])
        XCTAssertEqual(leading.visible, ["builtin.calculate", "std.a", "std.b"])

        let trailing = visibleIDs(position: .right)
        XCTAssertEqual(trailing.contextual, ["builtin.calculate"])
        XCTAssertEqual(trailing.visible, ["std.a", "std.b", "builtin.calculate"])
    }

    func testMaxScreenFractionAndMaxBarWidth() {
        XCTAssertEqual(PopupMetrics.maxScreenFraction, 0.50)
        XCTAssertEqual(PopupMetrics.maxBarWidth(for: 1440.0), 720.0)
        XCTAssertEqual(PopupMetrics.maxBarWidth(for: 1920.0), 960.0)
    }

    func testComputePagesLimitsByMaxItemsPerPage() {
        // 10 icon actions. Even if maxBudget is enormous (e.g. 2000pt),
        // maxItemsPerPage: 4 must paginate into chunks of at most 4 items.
        let actions = (0..<10).map {
            StubAction(id: "act.\($0)", title: "Action \($0)", icon: .symbol("star"))
        }

        let pages = PopupPageLayout.computePages(
            actions: actions,
            maxBudget: 2000.0,
            maxItemsPerPage: 4
        )

        XCTAssertEqual(pages.count, 3)
        XCTAssertEqual(pages[0].count, 4)
        XCTAssertEqual(pages[1].count, 4)
        XCTAssertEqual(pages[2].count, 2)
        let flat = pages.flatMap { $0.map { $0.id } }
        XCTAssertEqual(flat, actions.map(\.id))
    }

    func testComputePagesPaginatesWhenBudgetExceededBeforeMaxItemsPerPage() {
        // 10 icon actions with maxItemsPerPage: 8.
        // But maxBudget is 150pt (fits ~3 icon actions plus chevrons).
        let actions = (0..<10).map {
            StubAction(id: "act.\($0)", title: "Action \($0)", icon: .symbol("star"))
        }

        let pages = PopupPageLayout.computePages(
            actions: actions,
            maxBudget: 150.0,
            maxItemsPerPage: 8
        )

        // Must split into more than 2 pages because budget < 8 * actionButtonWidth
        XCTAssertGreaterThan(pages.count, 2)
        for page in pages {
            XCTAssertLessThanOrEqual(page.count, 8)
        }
        let flat = pages.flatMap { $0.map { $0.id } }
        XCTAssertEqual(flat, actions.map(\.id))
    }

    func testUnlimitedItemsPerPageExceedsTwelveAndStillPaginatesAtDifferentScales() {
        let actions = (0..<26).map {
            StubAction(id: "act.\($0)", title: "Action \($0)", icon: .symbol("star"))
        }
        let widePages = PopupPageLayout.computePages(
            actions: actions, maxBudget: 864, maxItemsPerPage: Int.max)
        XCTAssertGreaterThan(widePages[0].count, 12)
        for scale in [CGFloat(0.85), 1.0, 1.22] {
            let pages = PopupPageLayout.computePages(
                actions: actions, maxBudget: 300, maxItemsPerPage: Int.max, scale: scale)
            XCTAssertGreaterThan(pages.count, 1)
            XCTAssertEqual(pages.flatMap { $0.map(\.id) }, actions.map(\.id))
            for (index, page) in pages.enumerated() {
                let chevrons = (index > 0 ? 1 : 0) + (index < pages.count - 1 ? 1 : 0)
                let width = CGFloat(page.count) * PopupMetrics.actionButtonWidth * scale
                    + CGFloat(chevrons) * PopupPageLayout.chevronWidth * scale
                XCTAssertLessThanOrEqual(width, 300)
            }
        }
    }

    func testComputePagesClampsZeroOrNegativeMaxItemsPerPage() {
        let actions = (0..<4).map {
            StubAction(id: "act.\($0)", title: "Action \($0)", icon: .symbol("star"))
        }

        // A restored 0 or negative pageSize must not fragment into 1-action pages when all 4 fit
        let pagesZero = PopupPageLayout.computePages(actions: actions, maxBudget: 2000.0, maxItemsPerPage: 0)
        XCTAssertEqual(pagesZero.count, 1)
        XCTAssertEqual(pagesZero[0].count, 4)

        let pagesNeg = PopupPageLayout.computePages(actions: actions, maxBudget: 2000.0, maxItemsPerPage: -5)
        XCTAssertEqual(pagesNeg.count, 1)
        XCTAssertEqual(pagesNeg[0].count, 4)
    }

    func testEstimatedItemWidthForBothAndTitleBarDisplay() {
        struct ChromeStubAction: Action, Sendable {
            let id: String
            let title: String
            let icon: ActionIcon
            let chrome: ActionChrome
            @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
            @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .none }
        }

        let manager = ActionCustomizationManager(settingsStore: MemorySettingsStore())
        let bothAction = ChromeStubAction(
            id: "ext.both",
            title: "Translate",
            icon: .symbol("globe"),
            chrome: ActionChrome(source: .extensionPkg(packageID: "ext"), barDisplay: .both)
        )
        let titleAction = ChromeStubAction(
            id: "ext.title",
            title: "Translate",
            icon: .symbol("globe"),
            chrome: ActionChrome(source: .extensionPkg(packageID: "ext"), barDisplay: .title)
        )
        let iconAction = ChromeStubAction(
            id: "ext.icon",
            title: "Translate",
            icon: .symbol("globe"),
            chrome: ActionChrome(source: .extensionPkg(packageID: "ext"), barDisplay: .icon)
        )

        let iconWidth = PopupPageLayout.estimatedItemWidth(for: iconAction, presenter: manager)
        let titleWidth = PopupPageLayout.estimatedItemWidth(for: titleAction, presenter: manager)
        let bothWidth = PopupPageLayout.estimatedItemWidth(for: bothAction, presenter: manager)

        XCTAssertEqual(iconWidth, PopupMetrics.actionButtonWidth)
        XCTAssertGreaterThan(titleWidth, iconWidth)
        XCTAssertGreaterThan(bothWidth, titleWidth)
        XCTAssertLessThanOrEqual(bothWidth, 164.0)
    }

    func testComputePagesReservesTrailingDividerWidthNearBudgetLimit() {
        let scale = PopupMetrics.scaleMultiplier(for: 3)
        let budget = PopupMetrics.maxBarWidth(for: 1440.0)
        let dividerWidth = PopupPageLayout.trailingControlsDividerWidth(scale: scale)
        let searchWidth = PopupMetrics.actionButtonWidth * scale

        // 14 icon-only actions + search fit at 713.7 pt, but the divider pushes it to 722.02 pt (> 720 pt).
        let fourteen = (0..<14).map {
            StubAction(id: "act.\($0)", title: "Action \($0)", icon: .symbol("star"))
        }
        let withSearchPages = PopupPageLayout.computePages(
            actions: fourteen,
            trailingWidth: searchWidth,
            trailingDividerWidth: dividerWidth,
            maxBudget: budget,
            scale: scale
        )
        XCTAssertEqual(withSearchPages.count, 2, "Divider width must force pagination when single page would exceed budget")
        XCTAssertEqual(withSearchPages.flatMap { $0.map(\.id) }, fourteen.map(\.id))
        for (index, page) in withSearchPages.enumerated() {
            let width = PopupPageLayout.measuredBarWidth(
                actions: page,
                hasLeftChevron: index > 0,
                hasRightChevron: index < withSearchPages.count - 1,
                trailingWidth: searchWidth,
                trailingDividerWidth: dividerWidth,
                scale: scale
            )
            XCTAssertLessThanOrEqual(width, budget)
        }

        // Without search, 15 actions fit on one page with no chevrons and no divider.
        let fifteen = (0..<15).map {
            StubAction(id: "act.\($0)", title: "Action \($0)", icon: .symbol("star"))
        }
        let singlePageNoSearch = PopupPageLayout.computePages(
            actions: fifteen,
            trailingWidth: 0,
            trailingDividerWidth: dividerWidth,
            maxBudget: budget,
            scale: scale
        )
        XCTAssertEqual(singlePageNoSearch.count, 1)

        // With search hidden and pagination needed, every page still reserves the divider before chevrons.
        // Pick a budget where 3 actions + 1 chevron (183.61) fits, but + divider (191.93) overflows.
        let tightBudget = 3 * PopupMetrics.actionButtonWidth * scale + PopupPageLayout.chevronWidth * scale + 1.0
        let five = (0..<5).map {
            StubAction(id: "tight.\($0)", title: "Action \($0)", icon: .symbol("star"))
        }
        let paginatedNoSearch = PopupPageLayout.computePages(
            actions: five,
            trailingWidth: 0,
            trailingDividerWidth: dividerWidth,
            maxBudget: tightBudget,
            scale: scale
        )
        XCTAssertGreaterThan(paginatedNoSearch.count, 1)
        XCTAssertEqual(paginatedNoSearch.flatMap { $0.map(\.id) }, five.map(\.id))
        for (index, page) in paginatedNoSearch.enumerated() {
            let width = PopupPageLayout.measuredBarWidth(
                actions: page,
                hasLeftChevron: index > 0,
                hasRightChevron: index < paginatedNoSearch.count - 1,
                trailingWidth: 0,
                trailingDividerWidth: dividerWidth,
                scale: scale
            )
            XCTAssertLessThanOrEqual(width, tightBudget)
        }
    }
}
