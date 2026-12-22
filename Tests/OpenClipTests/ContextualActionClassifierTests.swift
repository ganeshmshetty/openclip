import XCTest
@testable import Core

private struct StubAction: Action {
    let id: String
    var title: String { id }
    var icon: ActionIcon { .symbol("circle") }

    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .success }
}

private struct RulesAction: Action, ActionWithRules {
    let id: String
    let rules: ExtensionActionRules?
    let chrome: ActionChrome

    init(
        id: String = "com.test.rule",
        requirements: ActionRequirements? = nil,
        legacyRegex: String? = nil
    ) {
        self.id = id
        self.rules = ExtensionActionRules(requirements: requirements, legacyRegex: legacyRegex)
        self.chrome = ActionChrome()
    }

    var title: String { id }
    var icon: ActionIcon { .symbol("circle") }

    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .success }
}

final class ContextualActionClassifierTests: XCTestCase {

    private func urlTemplate(regex: String?) -> URLTemplateAction {
        URLTemplateAction(
            id: "ext.search",
            title: "Search",
            icon: .symbol("magnifyingglass"),
            urlTemplate: "https://example.com/?q={query}",
            regexPattern: regex
        )
    }

    private func customOpenURL(regex: String?) -> CustomAction {
        CustomAction(
            id: "custom.open",
            title: "Open",
            iconName: "link",
            type: .openURL(urlTemplate: "https://example.com"),
            rules: regex.map { ExtensionActionRules(legacyRegex: $0) }
        )
    }

    private func contentAction() -> CustomAction {
        CustomAction(
            id: "custom.script",
            title: "Links",
            iconName: "terminal",
            type: .shellScript(script: "true", replaceSelection: false),
            rules: ExtensionActionRules(requirements: ActionRequirements(content: [.url, .email]))
        )
    }

    private func assertAgreement(
        _ action: any Action,
        contextual: Bool,
        description: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(action.isContextual, contextual, file: file, line: line)
        XCTAssertEqual(ContextualActionClassifier.hasAutomaticTrigger(action), contextual, file: file, line: line)
        XCTAssertEqual(action.contextualTriggerDescription != nil, contextual, file: file, line: line)
        if let description {
            XCTAssertEqual(action.contextualTriggerDescription, description, file: file, line: line)
        } else if !contextual {
            XCTAssertNil(action.contextualTriggerDescription, file: file, line: line)
        }
    }

    func testURLTemplateWithoutPatternIsNotContextual() {
        let action = urlTemplate(regex: nil)
        assertAgreement(action, contextual: false)
        XCTAssertEqual(action.chrome.badge, .url)
    }

    func testURLTemplateWithPatternIsContextual() {
        let action = urlTemplate(regex: "^https?://")
        assertAgreement(action, contextual: true, description: "Matches pattern: ^https?://")
    }

    func testCustomOpenURLWithoutPatternIsNotContextual() {
        let action = customOpenURL(regex: nil)
        assertAgreement(action, contextual: false)
    }

    func testCustomOpenURLWithPatternIsContextual() {
        let action = customOpenURL(regex: "^https?://")
        assertAgreement(action, contextual: true, description: "Matches pattern: ^https?://")
    }

    func testCustomOpenURLWithRequirementsRegexIsContextual() {
        let action = CustomAction(
            id: "custom.open",
            title: "Open",
            iconName: "link",
            type: .openURL(urlTemplate: "https://example.com"),
            rules: ExtensionActionRules(requirements: ActionRequirements(regex: "^https?://"))
        )
        assertAgreement(action, contextual: true, description: "Matches pattern: ^https?://")
    }

    /// URL-template extensions default to a `.url` badge, so the badge alone must not make an
    /// action contextual — otherwise every generic web-search action jumps ahead of the user's
    /// saved action order.
    func testURLBadgeAloneIsNotContextual() {
        let action = urlTemplate(regex: nil)
        XCTAssertEqual(action.chrome.badge, .url)
        XCTAssertFalse(action.isContextual)
    }

    func testNativeContentRequirementMakesScriptContextual() {
        let action = contentAction()
        assertAgreement(action, contextual: true, description: "Detected content: url, email")
    }

    func testBuiltInIDsAreContextual() {
        let ids = [
            "builtin.calculate",
            "builtin.openurl",
            "builtin.open_url",
            "builtin.calendar",
            "builtin.reveal_in_finder",
            "builtin.revealinfinder",
            "builtin.define",
            "BUILTIN.CALCULATE",
        ]
        for id in ids {
            XCTAssertTrue(ContextualActionClassifier.isBuiltInContextual(id), id)
            XCTAssertNotNil(ContextualActionClassifier.builtInTriggerDescription(for: id), id)
            assertAgreement(StubAction(id: id), contextual: true)
        }
        assertAgreement(CalculateAction(), contextual: true, description: "Math expressions")
    }

    func testNonBuiltInIDIsNotContextual() {
        let id = "builtin.copy"
        XCTAssertFalse(ContextualActionClassifier.isBuiltInContextual(id))
        XCTAssertNil(ContextualActionClassifier.builtInTriggerDescription(for: id))
        assertAgreement(StubAction(id: id), contextual: false)
    }

    func testRulesRegexAndLegacyRegexAreContextual() {
        assertAgreement(
            RulesAction(requirements: ActionRequirements(regex: "^https?://")),
            contextual: true,
            description: "Matches pattern: ^https?://"
        )
        assertAgreement(
            RulesAction(legacyRegex: "^https?://"),
            contextual: true,
            description: "Matches pattern: ^https?://"
        )
        assertAgreement(RulesAction(requirements: ActionRequirements(regex: "")), contextual: false)
        assertAgreement(RulesAction(legacyRegex: ""), contextual: false)
    }

    func testMenuRelevanceRegexIsContextual() {
        assertAgreement(
            MenuDecoratedAction(base: StubAction(id: "com.test.plain"), menuRelevanceRegex: "\\S"),
            contextual: true,
            description: "Matches pattern: \\S"
        )
        assertAgreement(
            MenuDecoratedAction(base: StubAction(id: "com.test.plain"), menuRelevanceRegex: nil),
            contextual: false
        )
        assertAgreement(
            MenuDecoratedAction(base: StubAction(id: "com.test.plain"), menuRelevanceRegex: ""),
            contextual: false
        )
    }

    func testDecoratedActionsAgreeWithBaseTrigger() {
        let content = contentAction()
        assertAgreement(
            MenuDecoratedAction(base: content, menuRelevanceRegex: nil),
            contextual: true,
            description: "Detected content: url, email"
        )
        assertAgreement(
            KeywordDecoratedAction(base: content, keywords: ["links"]),
            contextual: true,
            description: "Detected content: url, email"
        )
        assertAgreement(
            DeliveryDecoratedAction(base: content, delivery: .none),
            contextual: true,
            description: "Detected content: url, email"
        )
        assertAgreement(
            KeywordDecoratedAction(base: StubAction(id: "com.test.plain"), keywords: ["plain"]),
            contextual: false
        )
        assertAgreement(
            DeliveryDecoratedAction(base: StubAction(id: "com.test.plain"), delivery: .none),
            contextual: false
        )
    }
}
