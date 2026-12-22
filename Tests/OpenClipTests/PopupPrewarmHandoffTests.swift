import XCTest
@testable import Core
@testable import OpenClip

@MainActor
final class PopupPrewarmHandoffTests: XCTestCase {
    override func setUp() {
        super.setUp()
        TestIsolation.reset()
    }

    override func tearDown() {
        TestIsolation.reset()
        super.tearDown()
    }

    private func selection(text: String, bundleID: String = "com.test.source") -> SelectionContext {
        SelectionContext(
            text: text,
            sourceApp: TargetApp(bundleID: bundleID, pid: 99999),
            cursorPosition: CGPoint(x: 400, y: 300)
        )
    }

    func testVisibilityMemoIsReusedOnlyForMatchingSelectionAndPasteTarget() {
        let memo = VisibilityMemo()
        let prewarm = PopupPrewarmHandoff(
            selectionText: "alpha",
            sourceBundleID: "com.test.source",
            pasteTargetAvailable: true,
            visibilityMemo: memo,
            searchCatalog: []
        )
        let controller = PopupWindowController(settingsStore: MemorySettingsStore())
        defer { controller.hide() }

        controller.show(for: selection(text: "alpha"), pasteAvailable: true, prewarm: prewarm)
        XCTAssertTrue(controller.currentActionContext?.visibilityMemo === memo)

        controller.show(for: selection(text: "beta"), pasteAvailable: true, prewarm: prewarm)
        let changedTextMemo = controller.currentActionContext?.visibilityMemo
        XCTAssertNotNil(changedTextMemo)
        XCTAssertFalse(changedTextMemo === memo)

        controller.show(for: selection(text: "alpha"), pasteAvailable: false, prewarm: prewarm)
        let changedPasteMemo = controller.currentActionContext?.visibilityMemo
        XCTAssertNotNil(changedPasteMemo)
        XCTAssertFalse(changedPasteMemo === memo)

        controller.show(for: selection(text: "alpha", bundleID: "com.test.other"), pasteAvailable: true, prewarm: prewarm)
        let changedBundleMemo = controller.currentActionContext?.visibilityMemo
        XCTAssertNotNil(changedBundleMemo)
        XCTAssertFalse(changedBundleMemo === memo)
    }

    func testPopupRunActionPreservesVisibilityMemoInPerformContext() async {
        final class State: @unchecked Sendable {
            var memo: VisibilityMemo?
            var performed = false
        }
        struct MemoRecordingAction: Action {
            let id = "testmemorecordingaction"
            let title = "Memo Recorder"
            let icon = ActionIcon.symbol("record.circle")
            var chrome: ActionChrome { ActionChrome(isInlineResult: false) }
            let state: State

            @MainActor func isEnabled(for context: ActionContext) -> Bool { true }

            @MainActor func perform(_ context: ActionContext) async throws -> ActionResult {
                state.memo = context.visibilityMemo
                state.performed = true
                return .success
            }
        }

        let state = State()
        let memo = VisibilityMemo()
        let controller = PopupWindowController(settingsStore: MemorySettingsStore())
        defer { controller.hide() }
        let context = ActionContext(
            selection: selection(text: "alpha"),
            modifiers: [],
            visibilityMemo: memo
        )

        controller.runAction(MemoRecordingAction(state: state), with: context, isSecondaryClick: false)
        for _ in 0..<100 where !state.performed {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        XCTAssertTrue(state.performed)
        XCTAssertTrue(state.memo === memo)
    }
}
