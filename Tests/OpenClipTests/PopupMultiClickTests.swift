// PopupMultiClickTests.swift
// OpenClip
//
// Pins the popup-side half of triple-click handling: a third press must not dismiss the word
// popup that the second press opened, so the paragraph result can replace its content in place.
import AppKit
import XCTest
@testable import Core
@testable import OpenClip

@MainActor
final class PopupMultiClickTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run { TestIsolation.reset() }
    }

    private func context(text: String) -> SelectionContext {
        SelectionContext(
            text: text,
            sourceApp: TargetApp(bundleID: "com.test.source", pid: 99999),
            cursorPosition: CGPoint(x: 400, y: 300)
        )
    }

    private func thirdPress() -> NSEvent {
        NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            eventNumber: 1,
            clickCount: 3,
            pressure: 1
        )!
    }

    func testThirdPressKeepsWordPopupUpForParagraphReplacement() {
        let controller = PopupWindowController(settingsStore: MemorySettingsStore())
        defer { controller.hide() }
        controller.show(for: context(text: "word"))
        XCTAssertTrue(controller.isVisible)

        // Age the session past the 100 ms "gesture that opened it" grace so only the
        // clickCount>=3 rule can keep the popup up.
        controller.sessionShowTime = ProcessInfo.processInfo.systemUptime - 0.2
        controller.handleEvent(thirdPress())

        XCTAssertTrue(controller.isVisible, "a triple-click's third press must not dismiss the word popup")
        XCTAssertEqual(controller.currentActionContext?.selection.text, "word")

        controller.show(for: context(text: "paragraph text"))

        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.currentActionContext?.selection.text, "paragraph text")
    }

    private struct StubAction: Action, Sendable {
        let id: String
        let title: String
        let icon: ActionIcon
        var chrome: ActionChrome { ActionChrome(badge: .none, rowStyle: .standard, popupBehavior: .perform, source: .builtin) }
        @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
        @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .none }
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "Timed out waiting for SwiftUI state update", file: file, line: line)
    }

    func testShowResetsSwiftUIVisiblePageHoverAndLayoutOnNewSession() async throws {
        let settings = MemorySettingsStore()
        settings.set(.popupPageSize, value: 2)
        settings.set(.showSearchAllActions, value: false)
        settings.set(.contextualActionsEnabled, value: false)
        let firstActions: [any Action] = (0..<6).map {
            StubAction(id: "first.\($0)", title: "First \($0)", icon: .symbol("star"))
        }
        for action in firstActions {
            ActionCoordinator.shared.register(action: action)
        }
        let controller = PopupWindowController(settingsStore: settings)
        defer {
            controller.hide()
            for action in firstActions { ActionCoordinator.shared.unregister(actionID: action.id) }
            for index in 0..<6 { ActionCoordinator.shared.unregister(actionID: "second.\(index)") }
        }

        controller.show(for: context(text: "first"), pasteAvailable: true)
        let hosting = try XCTUnwrap(controller.panel?.contentView)
        XCTAssertTrue(hosting is PopupPanel.ContentView)
        try await waitUntil {
            controller.modeStore.mainBarNavigationLayout.slots.map(\.actionID) == firstActions.map(\.id)
                && controller.barHoverFrames[.action(0)] != nil
        }
        XCTAssertEqual(controller.lastVisibleMainBarPage, 0)

        controller.modeStore.requestPageStep(.next, on: .mainBar)
        try await waitUntil { controller.lastVisibleMainBarPage == 1 }

        let firstFrame = try XCTUnwrap(controller.barHoverFrames[.action(0)])
        PopupHoverState.shared.location = CGPoint(x: firstFrame.midX, y: firstFrame.midY)
        try await waitUntil { controller.hoveredBarTargetID == "first.2" }

        controller.hide()
        XCTAssertTrue(controller.panel?.contentView === hosting, "hide must keep the persistent main-bar hosting view")
        XCTAssertNil(PopupHoverState.shared.location)

        for action in firstActions {
            ActionCoordinator.shared.unregister(actionID: action.id)
        }
        let secondActions: [any Action] = (0..<6).map {
            StubAction(id: "second.\($0)", title: "Second \($0)", icon: .symbol("star"))
        }
        for action in secondActions {
            ActionCoordinator.shared.register(action: action)
        }

        controller.show(for: context(text: "second"), pasteAvailable: true)
        XCTAssertTrue(controller.panel?.contentView === hosting, "show must reuse the persistent main-bar hosting view")
        XCTAssertEqual(controller.currentActionContext?.selection.text, "second")
        try await waitUntil {
            controller.modeStore.mainBarNavigationLayout.slots.map(\.actionID) == secondActions.map(\.id)
                && controller.barHoverFrames[.action(0)] != nil
        }
        XCTAssertEqual(controller.lastVisibleMainBarPage, 0, "new session must render page zero")
        XCTAssertNil(controller.hoveredBarTargetID, "new session must not keep stale SwiftUI hover state")

        controller.modeStore.requestPageStep(.next, on: .mainBar)
        try await waitUntil { controller.lastVisibleMainBarPage == 1 }
        XCTAssertEqual(controller.lastVisibleMainBarPage, 1, "new session must step from page zero, not from a previous page")
    }
}
