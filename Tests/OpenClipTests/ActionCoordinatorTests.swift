import XCTest
import Combine
@testable import Core

final class ActionCoordinatorTests: XCTestCase {
    private var tempDir: URL!
    private var tempExtensionsDir: URL!
    private var tempRulesURL: URL!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run { TestIsolation.reset() }
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ActionCoordinatorTests-\(UUID().uuidString)")
        tempExtensionsDir = tempDir.appendingPathComponent("extensions")
        tempRulesURL = tempDir.appendingPathComponent("rules.json")
        try FileManager.default.createDirectory(at: tempExtensionsDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        await MainActor.run { TestIsolation.reset() }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try await super.tearDown()
    }

    @MainActor
    func testActionCoordinatorResolvesActionsForContext() async {
        let settingsStore = MemorySettingsStore()
        let registry = ActionRegistry(settingsStore: settingsStore)
        let coordinator = ActionCoordinator(registry: registry, settingsStore: settingsStore)
        await coordinator.loadInitialState(
            extensionsDirectory: tempExtensionsDir,
            rulesURL: tempRulesURL
        )
        
        let app = TargetApp(bundleID: "com.apple.Safari", name: "Safari")
        let selection = SelectionContext(
            text: "Hello World",
            sourceApp: app,
            cursorPosition: .zero,
            timestamp: Date(),
            appPolicy: .default
        )
        let context = ActionContext(selection: selection, modifiers: [])
        
        let resolved = coordinator.resolveActions(for: context)
        XCTAssertFalse(resolved.isEmpty, "ActionCoordinator should resolve active actions for context")
    }
    
    @MainActor
    func testRegisteringCustomActionUpdatesActionsList() async {
        let coordinator = ActionCoordinator.shared
        struct MockAction: Action {
            let id = "test.mock"
            let title = "Mock"
            let icon = ActionIcon.symbol("star")
            func isEnabled(for context: ActionContext) -> Bool { true }
            func perform(_ context: ActionContext) async throws -> ActionResult { .none }
        }
        
        coordinator.register(action: MockAction())
        XCTAssertTrue(coordinator.actions.contains(where: { $0.id == "test.mock" }))
    }

    @MainActor
    func testCoordinatorPublishesActionsOncePerMutation() throws {
        let settingsStore = MemorySettingsStore()
        let registry = ActionRegistry(settingsStore: settingsStore)
        let coordinator = ActionCoordinator(registry: registry, settingsStore: settingsStore)
        var emissions = 0
        let cancellable = coordinator.$actions.dropFirst().sink { _ in emissions += 1 }
        defer { cancellable.cancel() }

        func action(_ id: String) -> CustomAction {
            CustomAction(id: id, title: id, iconName: "star", type: .textSnippet(template: id))
        }

        coordinator.replaceActions(matching: { _ in true }, with: [action("custom.base")])
        XCTAssertEqual(emissions, 1)
        XCTAssertEqual(coordinator.actions.map(\.id), ["custom.base"])

        emissions = 0
        coordinator.saveCustomAction(action("custom.save"))
        XCTAssertEqual(emissions, 1)
        XCTAssertTrue(coordinator.actions.contains { $0.id == "custom.save" })

        emissions = 0
        let duplicate = coordinator.duplicateCustomAction(actionID: "custom.save")
        let duplicateID = try XCTUnwrap(duplicate?.id)
        XCTAssertEqual(emissions, 1)
        XCTAssertTrue(coordinator.actions.contains { $0.id == duplicateID })

        emissions = 0
        coordinator.deleteCustomAction(actionID: "custom.save")
        XCTAssertEqual(emissions, 1)
        XCTAssertFalse(coordinator.actions.contains { $0.id == "custom.save" })
    }
}
