// GroupSubActionBarViewTests.swift
import XCTest
import SwiftUI
@testable import OpenClip
@testable import Core

final class GroupSubActionBarViewTests: XCTestCase {
    @MainActor
    func testPaginationThreshold() {
        let totalPages = GroupSubActionBarView.totalPages(actionCount: 3, pageSize: 5)
        XCTAssertEqual(totalPages, 1)
    }

    @MainActor
    func testPaginationNeeded() {
        let totalPages = GroupSubActionBarView.totalPages(actionCount: 8, pageSize: 5)
        XCTAssertEqual(totalPages, 2)
    }

    @MainActor
    func testPaginationZeroOrNegativePageSize() {
        let totalPages = GroupSubActionBarView.totalPages(actionCount: 5, pageSize: 0)
        XCTAssertEqual(totalPages, 5)
        let totalPagesNegative = GroupSubActionBarView.totalPages(actionCount: 5, pageSize: -1)
        XCTAssertEqual(totalPagesNegative, 5)
    }

    @MainActor
    func testComputePagesWidthBudgeting() {
        // Create 6 long-text actions each ~110pt
        let actions = (0..<6).map {
            TestAction(id: "act.\($0)", title: "Action \($0)", icon: .text("Very Long Action Label \($0)"))
        }

        let pages = GroupSubActionBarView.computePages(actions: actions, maxBudget: 340.0)
        // Since each is ~120pt, a 340pt budget fits at most 2-3 per page plus chevrons
        XCTAssertGreaterThan(pages.count, 1)
        // Flattened items match original actions
        let flatIDs = pages.flatMap { $0.map(\.id) }
        XCTAssertEqual(flatIDs, actions.map(\.id))
    }

    @MainActor
    func testSubBarHoverStateIsolation() {
        let subBarState = SubBarHoverState.shared
        let mainState = PopupHoverState.shared

        subBarState.location = CGPoint(x: 123, y: 456)
        mainState.location = CGPoint(x: 789, y: 101)

        XCTAssertEqual(subBarState.location, CGPoint(x: 123, y: 456))
        XCTAssertEqual(mainState.location, CGPoint(x: 789, y: 101))

        subBarState.location = nil
        XCTAssertNil(subBarState.location)
        XCTAssertEqual(mainState.location, CGPoint(x: 789, y: 101), "Modifying SubBarHoverState must not touch PopupHoverState")

        mainState.location = nil
    }

    @MainActor
    func testGroupSubActionBarViewCustomHoverStateInjection() {
        let customState = SubBarHoverState()
        customState.usesGlobalMouseMonitoring = true
        customState.location = CGPoint(x: 50, y: 20)

        let a1 = TestAction(id: "1", title: "A", icon: .symbol("star"))
        var page = 0
        let view = GroupSubActionBarView(
            subActions: [a1],
            currentPage: Binding(get: { page }, set: { page = $0 }),
            hoverState: customState,
            onResult: { _ in },
            onRunAI: { _ in },
            onRunLoadingAction: { _, _ in },
            onWillPerformAction: { _, _ in true },
            onActionPerformed: { _ in },
            onClickIntent: { .primary },
            context: ActionContext(selection: SelectionContext(text: "test", sourceApp: TargetApp(bundleID: "com.test", name: "Test"), cursorPosition: .zero, timestamp: Date(), appPolicy: .default)),
            presenter: ActionCustomizationManager.shared,
            effectiveTheme: "dark",
            hoveredTarget: nil,
            scale: 1.0
        )
        XCTAssertNotNil(view)
    }
}

private struct TestAction: Action, Sendable {
    let id: String
    let title: String
    let icon: ActionIcon
    var chrome: ActionChrome { ActionChrome(badge: .none, rowStyle: .standard, popupBehavior: .perform, source: .builtin) }
    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .none }
}
