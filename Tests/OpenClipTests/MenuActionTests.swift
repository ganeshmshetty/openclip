import XCTest
@testable import Core
@testable import OpenClip

@MainActor
final class MenuActionTests: XCTestCase {
    private struct StubPredicateEvaluator: VisibilityPredicateEvaluating {
        let result: Bool?
        func evaluate(_ request: VisibilityPredicateRequest) -> Bool? { result }
    }

    private struct StubSubActionBase: Action, SubActionProviding, ActionWithRules {
        let id: String
        let title: String = "Group"
        let icon: ActionIcon = .symbol("folder")
        let chrome: ActionChrome = ActionChrome()
        let delivery: ActionDelivery?
        let rules: ExtensionActionRules?
        let children: [any Action]

        func isEnabled(for context: ActionContext) -> Bool { true }
        func perform(_ context: ActionContext) async throws -> ActionResult { .success }
        func subActions(in catalog: [any Action]) -> [any Action] { children }
    }

    private func makeContext(text: String) -> ActionContext {
        let selection = SelectionContext(
            text: text,
            sourceApp: TargetApp(bundleID: "com.test", name: "Test"),
            cursorPosition: .zero,
            timestamp: Date(),
            appPolicy: .default
        )
        return ActionContext(selection: selection, modifiers: [])
    }

    // MARK: - DecoratedAction: identity forwarding

    func testDecoratorForwardsIdentity() {
        let chrome = ActionChrome(badge: .extensionPkg("Pkg"), rowStyle: .actionGroup, popupBehavior: .showSubActions, source: .extensionPkg(packageID: "com.test.pkg"))
        let base = MockAction(id: "pkg.sub", shouldBeEnabled: true, chrome: chrome)
        let decorated = DecoratedAction(base: base, menuRelevanceRegex: "\\d+")

        XCTAssertEqual(decorated.id, base.id)
        XCTAssertEqual(decorated.title, base.title)
        XCTAssertEqual(decorated.icon, base.icon)
        XCTAssertEqual(decorated.chrome, base.chrome)
        XCTAssertEqual(decorated.actionOptions.count, base.actionOptions.count)
        XCTAssertEqual(decorated.isEnabled(for: makeContext(text: "x")), true)
    }

    func testDecoratorForwardsPerform() async throws {
        let base = MockAction(id: "pkg.run", shouldBeEnabled: true)
        let decorated = DecoratedAction(base: base)
        let result = try await decorated.perform(makeContext(text: "hi"))
        guard case .success = result else {
            return XCTFail("perform should delegate to the base action")
        }
        _ = result
    }

    // MARK: - DecoratedAction: relevance

    func testDecoratorAlwaysRelevantWithoutRegex() {
        let decorated = DecoratedAction(base: MockAction(id: "pkg.a", shouldBeEnabled: true))
        XCTAssertTrue(decorated.isRelevant(for: "anything at all"))
        XCTAssertTrue(decorated.isRelevant(for: ""))
    }

    func testDecoratorRelevanceRegexFilters() {
        let decorated = DecoratedAction(base: MockAction(id: "pkg.a", shouldBeEnabled: true), menuRelevanceRegex: "\\b\\d{5,}\\b")
        XCTAssertTrue(decorated.isRelevant(for: "zip 90210 now"))
        XCTAssertFalse(decorated.isRelevant(for: "no digits here"))
        XCTAssertTrue(decorated.isRelevant(for: ""))
    }

    func testDecoratorMalformedRegexIsRelevant() {
        let decorated = DecoratedAction(base: MockAction(id: "pkg.a", shouldBeEnabled: true), menuRelevanceRegex: "([unclosed")
        XCTAssertTrue(decorated.isRelevant(for: "anything"))
    }

    // MARK: - DecoratedAction: combined conformances and unwrapping

    func testSingleDecoratedActionSatisfiesAllProtocolsTogether() {
        let child = MockAction(id: "pkg.child", shouldBeEnabled: true)
        let expectedDelivery = ActionDelivery(primaryToast: StatusFeedback(message: "Done", style: .success))
        let predicateRules = ExtensionActionRules(requirements: ActionRequirements(regex: "^foo"), legacyRegex: nil)
        let base = StubSubActionBase(
            id: "pkg.group",
            delivery: expectedDelivery,
            rules: nil,
            children: [child]
        )
        let spec = VisibilityPredicateSpec(
            rules: predicateRules,
            predicatePath: "pred.js",
            packageRoot: URL(fileURLWithPath: "/tmp/pkg"),
            packageID: "pkg",
            evaluator: StubPredicateEvaluator(result: true)
        )
        let decorated = DecoratedAction(
            base: base,
            keywordsOverride: ["kw"],
            deliveryOverride: nil,
            menuRelevanceRegex: "^foo",
            visibilityPredicate: spec
        )

        XCTAssertTrue(decorated.isRelevant(for: "foobar"))
        XCTAssertFalse(decorated.isRelevant(for: "baz"))
        XCTAssertEqual(decorated.rules, predicateRules)
        XCTAssertEqual(decorated.subActions(in: []).map(\.id), ["pkg.child"])
        XCTAssertEqual(decorated.delivery?.primaryToast, expectedDelivery.primaryToast)
        XCTAssertEqual(decorated.keywords, ["kw"])
        XCTAssertTrue(decorated.isEnabled(for: makeContext(text: "foobar")))
        XCTAssertEqual(DecoratedAction.unwrap(decorated).id, "pkg.group")
    }

    func testActionEditorPageUnwrapsPredicateDecoratedAction() {
        let jsAction = JavaScriptAction(
            id: "pkg.js",
            title: "JS",
            scriptCode: "return { type: 'paste', value: input.text }",
            chrome: ActionChrome(source: .extensionPkg(packageID: "pkg"), outputKind: .text),
            optionStore: SettingsActionOptionStore(store: MemorySettingsStore())
        )
        let spec = VisibilityPredicateSpec(
            rules: ExtensionActionRules(requirements: nil, legacyRegex: nil),
            predicatePath: "check.js",
            packageRoot: URL(fileURLWithPath: "/tmp/pkg"),
            packageID: "pkg",
            evaluator: StubPredicateEvaluator(result: true)
        )
        let decorated = DecoratedAction(base: jsAction, visibilityPredicate: spec)

        XCTAssertTrue(ActionEditorPage.unwrapBase(decorated) is JavaScriptAction)
        XCTAssertTrue(
            ActionEditorPage.computeCanProduceTextOutput(
                for: decorated,
                manifestState: nil,
                customIsOpenURL: false
            )
        )
    }
}
