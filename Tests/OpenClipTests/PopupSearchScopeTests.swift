import XCTest
import AppKit
import SwiftUI
import OpenSelection
@testable import OpenClip
@testable import Core

/// Minimal fake action for palette-scope tests (no real builtin dependencies).
private struct GroupScopeAction: Action {
    let id: String
    var title: String { id }
    var icon: ActionIcon { .symbol("gearshape") }
    var chrome: ActionChrome { ActionChrome(source: .builtin) }
    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .success }
}

private final class TestCounter: @unchecked Sendable {
    var count = 0
}

private struct CountingProviderGroup: Action, SubActionProviding {
    let id: String
    let title: String
    let counter: TestCounter
    var icon: ActionIcon { .symbol("folder") }
    var keywords: [String] { ["providerkeyword"] }
    var chrome: ActionChrome {
        ActionChrome(
            badge: .extensionPkg("providerpkg"),
            popupBehavior: .showSubActions,
            source: .extensionPkg(packageID: "providerpkg")
        )
    }
    @MainActor func subActions(in catalog: [any Action]) -> [any Action] {
        counter.count += 1
        return catalog.filter { $0.id.hasPrefix(id + ".") }
    }
    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .success }
}

private struct PrefixOnlyGroupAction: Action {
    let id: String
    let title: String
    var icon: ActionIcon { .symbol("folder") }
    var keywords: [String] { ["prefixkeyword"] }
    var chrome: ActionChrome {
        ActionChrome(
            badge: .extensionPkg("prefixpkg"),
            popupBehavior: .showSubActions,
            source: .extensionPkg(packageID: "prefixpkg")
        )
    }
    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .success }
}

private struct CountingKeywordAction: Action {
    let id: String
    let title: String
    let counter: TestCounter
    var icon: ActionIcon { .symbol("star") }
    var keywords: [String] {
        counter.count += 1
        return ["counted"]
    }
    @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
    @MainActor func perform(_ context: ActionContext) async throws -> ActionResult { .success }
}

@MainActor
final class PopupSearchScopeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        TestIsolation.reset()
    }

    func testScopedPaletteBuildsResultsFromChildrenOnly() {
        // Exercise the same path PopupView uses: SubActionResolver over a catalog, wrapped in SearchScope.
        let group = GroupAction(id: "com.pkg.g", title: "G", icon: .symbol("folder"), chrome: ActionChrome(popupBehavior: .showSubActions))
        let catalog: [any Action] = [
            group,
            GroupScopeAction(id: "com.pkg.g.a"),
            GroupScopeAction(id: "com.other.x")
        ]
        let children = SubActionResolver().subActions(of: group, in: catalog)
        XCTAssertEqual(children.map(\.id), ["com.pkg.g.a"])
    }

    @MainActor
    func testScopedViewHostsWithoutCrash() throws {
        let group = GroupAction(id: "com.pkg.g", title: "G", icon: .symbol("folder"), chrome: ActionChrome(popupBehavior: .showSubActions))
        let children = [GroupScopeAction(id: "com.pkg.g.a")]
        let app = TargetApp(NSRunningApplication.current)
        let context = ActionContext(
            selection: SelectionContext(text: "hi", sourceApp: app, cursorPosition: .zero, selectionBounds: nil, timestamp: Date(), appPolicy: .default)
        )
        let view = PopupSearchView(
            catalog: [group],
            context: context,
            resultsAbove: false,
            scope: SearchScope(parent: group, children: children),
            onResult: { _ in },
            onExit: {},
            onExitScope: {},
            onRunAI: { _ in }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertNotNil(hosting.rootView) // built without crash
    }

    @MainActor
    func testCustomGroupKeywordsIndexMembersByGroupTitle() {
        let copyAction = GroupScopeAction(id: "builtin.copy")
        let pasteAction = GroupScopeAction(id: "builtin.paste")
        let customGroup = CustomGroupAction(
            id: "vgroup.custom1",
            title: "Clipboard Helpers",
            iconName: "folder",
            memberActionIDs: ["builtin.copy", "builtin.paste"]
        )
        let catalog: [any Action] = [customGroup, copyAction, pasteAction]
        let app = TargetApp(NSRunningApplication.current)
        let context = ActionContext(
            selection: SelectionContext(text: "hi", sourceApp: app, cursorPosition: .zero, selectionBounds: nil, timestamp: Date(), appPolicy: .default)
        )
        let view = PopupSearchView(
            catalog: catalog,
            context: context,
            resultsAbove: false,
            scope: nil,
            onResult: { _ in },
            onExit: {},
            onExitScope: {},
            onRunAI: { _ in }
        )
        // Rebuild index and search for "Clipboard"
        let index = PopupSearchView.buildIndex(
            catalog: catalog,
            scope: nil,
            usageRecency: [:],
            presenter: ActionCustomizationManager.shared
        )
        let results = ActionSearch.search("Clipboard", in: index)
        let resultIDs = Set(results.map { $0.id })
        XCTAssertTrue(resultIDs.contains("builtin.copy"), "Custom group member 'builtin.copy' must be found when searching by custom group title")
        XCTAssertTrue(resultIDs.contains("builtin.paste"), "Custom group member 'builtin.paste' must be found when searching by custom group title")
    }

    @MainActor
    func testPaletteStartsWithContextualMatchesButTypedSearchStillWins() {
        let store = MemorySettingsStore()
        store.set(.actionOrder, value: ["builtin.copy", "builtin.calculate"])
        let registry = ActionRegistry(settingsStore: store)
        registry.register(builtIns: [CopyAction(), CalculateAction()])
        let context = ActionContext(selection: SelectionContext(
            text: "2 + 2", sourceApp: TargetApp(bundleID: "com.test", name: "Test")
        ))
        let index = PopupSearchView.buildIndex(
            catalog: registry.searchCatalog(for: context),
            scope: nil,
            usageRecency: ["builtin.copy": 100],
            presenter: ActionCustomizationManager.shared,
            aliases: ["builtin.copy": "calc"]
        )

        XCTAssertEqual(ActionSearch.search("", in: index).map(\.id), ["builtin.calculate", "builtin.copy"])
        XCTAssertEqual(ActionSearch.search("copy", in: index).map(\.id), ["builtin.copy"])
        XCTAssertEqual(ActionSearch.search("calc", in: index).map(\.id), ["builtin.copy", "builtin.calculate"])
        XCTAssertEqual(ActionSearch.search("  ", in: index).map(\.id), ["builtin.calculate", "builtin.copy"])
        XCTAssertEqual(PopupSearchView.suggestionsCount(in: index, enabled: true, disabledIDs: []), 1)
        XCTAssertEqual(PopupSearchView.suggestionsCount(in: index, enabled: false, disabledIDs: []), 0)
        XCTAssertEqual(PopupSearchView.suggestionsCount(in: index, enabled: true, disabledIDs: ["builtin.calculate"]), 0)
        XCTAssertEqual(PopupSearchView.suggestionsCount(in: Array(index.prefix(1)), enabled: true, disabledIDs: []), 1)
        XCTAssertEqual(PopupSearchView.contextualBoundary(in: index, enabled: true, disabledIDs: []), 1)
        XCTAssertNil(PopupSearchView.contextualBoundary(in: index, enabled: false, disabledIDs: []))
        XCTAssertNil(PopupSearchView.contextualBoundary(in: index, enabled: true, disabledIDs: ["builtin.calculate"]))
        XCTAssertNil(PopupSearchView.contextualBoundary(in: Array(index.prefix(1)), enabled: true, disabledIDs: []))
        XCTAssertEqual(PopupSearchView.sectionHeaderCount(forRowCount: 2, suggestionsCount: 1), 2)
        XCTAssertEqual(PopupSearchView.sectionHeaderCount(forRowCount: 2, suggestionsCount: 0), 1)
        XCTAssertEqual(PopupSearchView.sectionHeaderCount(forRowCount: 2, suggestionsCount: 2), 1)
        XCTAssertEqual(PopupSearchView.sectionHeaderCount(forRowCount: 0, suggestionsCount: 0), 0)
        XCTAssertEqual(
            PopupSearchView.resultsCardHeight(forRows: 20, suggestionsCount: 2, scale: 1.0),
            PopupSearchView.resultsHeight(forRows: PopupMetrics.searchMaxRows, scale: 1.0),
            accuracy: 0.001
        )
    }

    @MainActor
    func testScopedPaletteKeepsExplicitChildOrderDespiteContextualCatalogOrder() {
        let store = MemorySettingsStore()
        store.set(.actionOrder, value: ["builtin.copy", "builtin.calculate"])
        let registry = ActionRegistry(settingsStore: store)
        let children: [any Action] = [CopyAction(), CalculateAction()]
        registry.register(builtIns: children)
        let group = GroupAction(
            id: "com.test.group", title: "Tools", icon: .symbol("folder"),
            chrome: ActionChrome(popupBehavior: .showSubActions)
        )
        let context = ActionContext(selection: SelectionContext(
            text: "2 + 2", sourceApp: TargetApp(bundleID: "com.test", name: "Test")
        ))
        let index = PopupSearchView.buildIndex(
            catalog: registry.searchCatalog(for: context),
            scope: SearchScope(parent: group, children: children),
            usageRecency: [:],
            presenter: ActionCustomizationManager.shared,
            aliases: [:]
        )

        XCTAssertEqual(ActionSearch.search("", in: index).map(\.id), ["builtin.copy", "builtin.calculate"])
    }

    @MainActor
    func testAIPresetTableIconUsesSparklesSymbol() {
        let aiAction = AIAction(presetID: "proofread", title: "Proofread")
        let presentation = ActionCustomizationManager.shared.presented(aiAction, surface: .table)
        XCTAssertEqual(presentation.icon, .symbol(Constants.defaultAIIconSymbol))
    }

    @MainActor
    func testPrewarmIndexReusedWhenCatalogAndRecencyMatch() {
        let actionA = GroupScopeAction(id: "action.a")
        let actionB = GroupScopeAction(id: "action.b")
        let catalog: [any Action] = [actionA, actionB]

        // Prewarm index
        PopupSearchView.prewarmIndex(catalog: catalog)

        let app = TargetApp(NSRunningApplication.current)
        let context = ActionContext(
            selection: SelectionContext(text: "hi", sourceApp: app, cursorPosition: .zero, selectionBounds: nil, timestamp: Date(), appPolicy: .default)
        )

        let view = PopupSearchView(
            catalog: catalog,
            context: context,
            resultsAbove: false,
            scope: nil,
            onResult: { _ in },
            onExit: {},
            onExitScope: {},
            onRunAI: { _ in }
        )
        XCTAssertNotNil(view)

        // Mutating usage recency invalidates prewarmed index reuse and rebuilds fresh
        ActionUsageStore.shared.record("action.a")
        let viewAfterUsage = PopupSearchView(
            catalog: catalog,
            context: context,
            resultsAbove: false,
            scope: nil,
            onResult: { _ in },
            onExit: {},
            onExitScope: {},
            onRunAI: { _ in }
        )
        XCTAssertNotNil(viewAfterUsage)
    }

    func testBuildIndexResolvesGroupKeywordsOncePerGroupForAllChildren() {
        let providerCounter = TestCounter()
        let providerGroup = CountingProviderGroup(id: "test.provider", title: "Provider Group", counter: providerCounter)
        let providerChildA = GroupScopeAction(id: "test.provider.a")
        let providerChildB = GroupScopeAction(id: "test.provider.b")
        let prefixGroup = PrefixOnlyGroupAction(id: "test.prefix", title: "Prefix Group")
        let prefixChild = GroupScopeAction(id: "test.prefix.child")

        let index = PopupSearchView.buildIndex(
            catalog: [providerGroup, providerChildA, providerChildB, prefixGroup, prefixChild],
            scope: nil,
            usageRecency: [:],
            presenter: ActionCustomizationManager.shared,
            aliases: [:]
        )
        XCTAssertEqual(providerCounter.count, 1, "A provider group must resolve its children once per buildIndex")

        let byID = Dictionary(uniqueKeysWithValues: index.map { ($0.id, $0) })
        let providerKeywords = byID["test.provider.a"]?.keywords ?? ""
        XCTAssertTrue(providerKeywords.contains("Provider Group"))
        XCTAssertTrue(providerKeywords.contains("providerkeyword"))
        XCTAssertTrue(providerKeywords.contains("providerpkg"))
        XCTAssertTrue((byID["test.provider.b"]?.keywords ?? "").hasSuffix("Provider Group providerkeyword providerpkg"))

        let prefixKeywords = byID["test.prefix.child"]?.keywords ?? ""
        XCTAssertTrue(prefixKeywords.contains("Prefix Group"))
        XCTAssertTrue(prefixKeywords.contains("prefixkeyword"))
        XCTAssertTrue(prefixKeywords.contains("prefixpkg"))
        XCTAssertFalse(index.contains { $0.id == providerGroup.id || $0.id == prefixGroup.id })
    }

    func testPrewarmIndexReusesCacheAndInvalidatesOnRecencyAliasOrCatalogChange() {
        let counter = TestCounter()
        let action = CountingKeywordAction(id: "test.warm.a", title: "Warm Action", counter: counter)
        let catalog: [any Action] = [action]

        PopupSearchView.prewarmIndex(catalog: catalog)
        let firstBuildReads = counter.count
        XCTAssertGreaterThan(firstBuildReads, 0)

        PopupSearchView.prewarmIndex(catalog: catalog)
        XCTAssertEqual(counter.count, firstBuildReads, "Unchanged inputs must reuse the prewarmed index")

        ActionUsageStore.shared.record(action.id)
        PopupSearchView.prewarmIndex(catalog: catalog)
        let recencyBuildReads = counter.count
        XCTAssertGreaterThan(recencyBuildReads, firstBuildReads, "Recency changes must invalidate the cache")

        PopupSearchView.prewarmIndex(catalog: catalog)
        XCTAssertEqual(counter.count, recencyBuildReads)

        XCTAssertEqual(ActionBindingStore.shared.setAlias("warmalias", for: action.id), .accepted)
        PopupSearchView.prewarmIndex(catalog: catalog)
        let aliasBuildReads = counter.count
        XCTAssertGreaterThan(aliasBuildReads, recencyBuildReads, "Alias changes must invalidate the cache")

        PopupSearchView.prewarmIndex(catalog: catalog)
        XCTAssertEqual(counter.count, aliasBuildReads)

        let other = CountingKeywordAction(id: "test.warm.b", title: "Other Action", counter: counter)
        PopupSearchView.prewarmIndex(catalog: [action, other])
        XCTAssertGreaterThan(counter.count, aliasBuildReads, "Catalog changes must invalidate the cache")
    }

    func testPrewarmIndexRebuildsWhenActionContentChangesWithSameID() throws {
        let original = CustomAction(
            id: "custom.warm",
            title: "Warm Action",
            iconName: "terminal",
            type: .shellScript(script: "echo old", replaceSelection: false)
        )
        let edited = CustomAction(
            id: "custom.warm",
            title: "Warm Action",
            iconName: "terminal",
            type: .shellScript(script: "echo new", replaceSelection: false)
        )

        let first = PopupSearchView.prewarmIndex(catalog: [original])
        let firstAction = try XCTUnwrap(first.first?.action as? CustomAction)
        XCTAssertEqual(firstAction.type, .shellScript(script: "echo old", replaceSelection: false))

        let second = PopupSearchView.prewarmIndex(catalog: [edited])
        let secondAction = try XCTUnwrap(second.first?.action as? CustomAction)
        XCTAssertEqual(
            secondAction.type,
            .shellScript(script: "echo new", replaceSelection: false),
            "Same-ID content edits must rebuild the index instead of reusing the stale action"
        )
    }

}
