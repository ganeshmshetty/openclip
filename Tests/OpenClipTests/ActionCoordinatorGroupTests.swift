import XCTest
import Combine
@testable import Core
@testable import OpenClip

@MainActor
final class ActionCoordinatorGroupTests: XCTestCase {
    private var settingsStore: MemorySettingsStore!
    private var coordinator: ActionCoordinator!
    private var registry: ActionRegistry!

    override func setUp() {
        super.setUp()
        settingsStore = MemorySettingsStore()
        registry = ActionRegistry(settingsStore: settingsStore)
        coordinator = ActionCoordinator(registry: registry, settingsStore: settingsStore)
        coordinator.register(action: DummyAction(id: "action.1", title: "Action 1"))
        coordinator.register(action: DummyAction(id: "action.2", title: "Action 2"))
        coordinator.register(action: DummyAction(id: "action.3", title: "Action 3"))
        coordinator.register(action: DummyAction(id: "action.4", title: "Action 4"))
        coordinator.register(action: DummyAction(id: "action.5", title: "Action 5"))
    }

    /// An empty group is a kept folder; only a group emptied by an action being taken out is removed.
    func testAGroupWithNoMembersIsKept() {
        let id = coordinator.createGroup(title: "Empty", iconName: "folder", memberActionIDs: [])
        XCTAssertEqual(coordinator.actionGroupDefs.count, 1)
        XCTAssertEqual(id, coordinator.actionGroupDefs.first?.id)
        XCTAssertEqual(coordinator.actionGroupDefs.first?.memberActionIDs, [])

        // Same when every id handed over turns out to be ineligible.
        let junkID = coordinator.createGroup(title: "Junk", iconName: "folder", memberActionIDs: ["", " ", "nope"])
        XCTAssertEqual(coordinator.actionGroupDefs.count, 2)
        XCTAssertEqual(junkID, coordinator.actionGroupDefs.last?.id)
        XCTAssertEqual(coordinator.actionGroupDefs.last?.memberActionIDs, [])
    }

    func testCreateGroupWithSingleMember() {
        let id = coordinator.createGroup(title: "Single", iconName: "folder", memberActionIDs: ["action.1"])
        XCTAssertEqual(coordinator.actionGroupDefs.count, 1)
        XCTAssertEqual(id, coordinator.actionGroupDefs.first?.id, "the caller is told which group it made")
        XCTAssertEqual(coordinator.actionGroupDefs.first?.memberActionIDs, ["action.1"])
        XCTAssertEqual(coordinator.actionGroupDefs.first?.title, "Single")
    }

    /// Groups are folders: one member is not required, and only a group emptied by a mutation dissolves (issue #44).
    func testGroupMembershipContractIsFolderRulesNotAMinimumOfTwo() {
        let emptyID = coordinator.createGroup(title: "Empty", iconName: "folder", memberActionIDs: [])
        let singleID = coordinator.createGroup(title: "Single", iconName: "folder", memberActionIDs: ["action.1"])
        XCTAssertNotNil(emptyID)
        XCTAssertNotNil(singleID)

        // An uninstall does not dissolve the group; re-registering the action heals the membership.
        coordinator.unregister(actionID: "action.1")
        XCTAssertEqual(coordinator.actionGroupDefs.first(where: { $0.id == singleID })?.memberActionIDs, ["action.1"],
                       "an unregistered member id is retained, not pruned")
        coordinator.register(action: DummyAction(id: "action.1", title: "Action 1"))
        XCTAssertEqual(coordinator.actionGroupDefs.first(where: { $0.id == singleID })?.memberActionIDs, ["action.1"])

        // Only a group emptied by a mutation is dissolved; the intentionally empty folder stays.
        coordinator.removeFromGroup(actionID: "action.1", groupID: singleID!)
        XCTAssertNil(coordinator.actionGroupDefs.first(where: { $0.id == singleID }))
        XCTAssertNotNil(coordinator.actionGroupDefs.first(where: { $0.id == emptyID }))
    }

    func testCreateGroupDedupesAndFiltersEmptyActionIDs() {
        coordinator.createGroup(title: "Duplicates", iconName: "folder", memberActionIDs: ["action.1", "action.1", "", " "])
        XCTAssertEqual(coordinator.actionGroupDefs.count, 1)
        XCTAssertEqual(coordinator.actionGroupDefs.first?.memberActionIDs, ["action.1"])

        coordinator.createGroup(title: "Deduped Valid", iconName: "folder", memberActionIDs: ["action.2", "action.3", "action.2", ""])
        XCTAssertEqual(coordinator.actionGroupDefs.count, 2)
        XCTAssertEqual(coordinator.actionGroupDefs.last?.memberActionIDs, ["action.2", "action.3"])
    }

    func testCreateGroupRemovesMembersFromExistingGroupsAndDropsOneItEmpties() {
        coordinator.createGroup(title: "Group 1", iconName: "folder", memberActionIDs: ["action.1", "action.2", "action.3"])
        XCTAssertEqual(coordinator.actionGroupDefs.count, 1)
        let group1ID = coordinator.actionGroupDefs[0].id

        // action.1 moves to Group 2; Group 1 keeps 2 and 3.
        coordinator.createGroup(title: "Group 2", iconName: "folder.fill", memberActionIDs: ["action.1", "action.4"])
        XCTAssertEqual(coordinator.actionGroupDefs.count, 2)
        XCTAssertEqual(coordinator.actionGroupDefs.first(where: { $0.id == group1ID })?.memberActionIDs, ["action.2", "action.3"])

        // Group 1 is emptied and removed.
        coordinator.createGroup(title: "Group 3", iconName: "star", memberActionIDs: ["action.2", "action.3"])
        XCTAssertEqual(coordinator.actionGroupDefs.count, 2)
        XCTAssertNil(coordinator.actionGroupDefs.first(where: { $0.id == group1ID }))
    }

    func testUpdateGroupUpdatesMetadataAndMembers() {
        coordinator.createGroup(title: "Original", iconName: "folder", memberActionIDs: ["action.1", "action.2"])
        let groupID = coordinator.actionGroupDefs[0].id

        coordinator.updateGroup(groupID: groupID, title: "Updated", iconName: "star", memberActionIDs: ["action.1", "action.2", "action.3"])
        XCTAssertEqual(coordinator.actionGroupDefs.count, 1)
        XCTAssertEqual(coordinator.actionGroupDefs[0].title, "Updated")
        XCTAssertEqual(coordinator.actionGroupDefs[0].iconName, "star")
        XCTAssertEqual(coordinator.actionGroupDefs[0].memberActionIDs, ["action.1", "action.2", "action.3"])
    }

    func testUpdateGroupKeepsGroupWithFewerThanTwoMembers() {
        coordinator.createGroup(title: "Original", iconName: "folder", memberActionIDs: ["action.1", "action.2", "action.3"])
        let groupID = coordinator.actionGroupDefs[0].id

        coordinator.updateGroup(groupID: groupID, title: "Updated", iconName: "folder", memberActionIDs: ["action.1"])
        XCTAssertEqual(coordinator.actionGroupDefs.count, 1)
        XCTAssertEqual(coordinator.actionGroupDefs[0].memberActionIDs, ["action.1"])
    }

    func testUngroupRemovesGroupDef() {
        coordinator.createGroup(title: "Group", iconName: "folder", memberActionIDs: ["action.1", "action.2"])
        let groupID = coordinator.actionGroupDefs[0].id

        coordinator.ungroup(groupID: groupID)
        XCTAssertTrue(coordinator.actionGroupDefs.isEmpty)
    }

    /// Taking the last action out of a group removes the group (e.g. dragging the last row to top level).
    func testRemovingTheLastMemberRemovesTheGroup() {
        coordinator.createGroup(title: "Valid", iconName: "folder", memberActionIDs: ["action.1", "action.2"])
        let groupID = coordinator.actionGroupDefs[0].id

        coordinator.removeFromGroup(actionID: "action.1", groupID: groupID)
        XCTAssertEqual(coordinator.actionGroupDefs.count, 1, "one left, so the group stays")
        XCTAssertEqual(coordinator.actionGroupDefs[0].memberActionIDs, ["action.2"])

        coordinator.removeFromGroup(actionID: "action.2", groupID: groupID)
        XCTAssertTrue(coordinator.actionGroupDefs.isEmpty, "nothing left, so neither is the group")
        XCTAssertEqual(ActionGroupDef.decodeOrEmpty(from: settingsStore.get(.actionGroups)).count, 0,
                       "and that is what is persisted")
    }

    /// Dragging the last member straight into another group counts as taking it out too.
    func testMovingTheLastMemberToAnotherGroupRemovesTheEmptiedOne() {
        coordinator.createGroup(title: "Source", iconName: "folder", memberActionIDs: ["action.1"])
        coordinator.createGroup(title: "Target", iconName: "star", memberActionIDs: ["action.2", "action.3"])
        let sourceID = coordinator.actionGroupDefs.first(where: { $0.title == "Source" })!.id
        let targetID = coordinator.actionGroupDefs.first(where: { $0.title == "Target" })!.id

        coordinator.addToGroup(actionID: "action.1", groupID: targetID)

        XCTAssertNil(coordinator.actionGroupDefs.first(where: { $0.id == sourceID }))
        XCTAssertEqual(coordinator.actionGroupDefs.first(where: { $0.id == targetID })?.memberActionIDs,
                       ["action.2", "action.3", "action.1"])
    }

    func testUnregisterExtensionRetainsGroupMembershipInDefs() {
        coordinator.createGroup(title: "Valid", iconName: "folder", memberActionIDs: ["action.1", "action.2"])
        coordinator.unregister(actionID: "action.1")

        XCTAssertEqual(coordinator.actionGroupDefs.count, 1)
        XCTAssertEqual(coordinator.actionGroupDefs[0].memberActionIDs, ["action.1", "action.2"])

        // Re-registering action restores it in group without mutating definitions
        coordinator.register(action: DummyAction(id: "action.1", title: "Action 1"))
        XCTAssertEqual(coordinator.actionGroupDefs[0].memberActionIDs, ["action.1", "action.2"])
    }

    func testLoadGroupDefsPreservesAllGroupMembersEvenIfTemporarilyUnregistered() throws {
        let defA = ActionGroupDef(id: "vgroup.a", title: "Group A", iconName: "folder", memberActionIDs: ["action.1", "action.2", "nonexistent.1"])
        let defB = ActionGroupDef(id: "vgroup.b", title: "Group B", iconName: "folder", memberActionIDs: ["action.3", "nonexistent.2"])
        let data = try ActionGroupDef.encode([defA, defB])
        settingsStore.set(.actionGroups, value: data)

        coordinator.loadGroupDefs()

        XCTAssertEqual(coordinator.actionGroupDefs.count, 2)
        XCTAssertEqual(coordinator.actionGroupDefs[0].id, "vgroup.a")
        XCTAssertEqual(coordinator.actionGroupDefs[0].memberActionIDs, ["action.1", "action.2", "nonexistent.1"])
        XCTAssertEqual(coordinator.actionGroupDefs[1].id, "vgroup.b")
        XCTAssertEqual(coordinator.actionGroupDefs[1].memberActionIDs, ["action.3", "nonexistent.2"])
    }

    func testResetClearsDefsAndSetting() {
        coordinator.createGroup(title: "Group", iconName: "folder", memberActionIDs: ["action.1", "action.2"])
        XCTAssertEqual(coordinator.actionGroupDefs.count, 1)
        XCTAssertNotNil(settingsStore.get(.actionGroups))

        coordinator.reset()
        XCTAssertTrue(coordinator.actionGroupDefs.isEmpty)
        XCTAssertNil(settingsStore.get(.actionGroups))
    }

    func testAddToGroupAppendsMemberAndPersists() {
        coordinator.createGroup(title: "Group 1", iconName: "folder", memberActionIDs: ["action.1", "action.2"])
        let groupID = coordinator.actionGroupDefs[0].id

        coordinator.addToGroup(actionID: "action.3", groupID: groupID)
        XCTAssertEqual(coordinator.actionGroupDefs[0].memberActionIDs, ["action.1", "action.2", "action.3"])

        let data = settingsStore.get(.actionGroups)
        let defs = ActionGroupDef.decodeOrEmpty(from: data)
        XCTAssertEqual(defs.first?.memberActionIDs, ["action.1", "action.2", "action.3"])
    }

    func testAddToGroupRemovesFromOtherGroupWithoutDisbanding() {
        coordinator.createGroup(title: "Group 1", iconName: "folder", memberActionIDs: ["action.1", "action.2"])
        coordinator.createGroup(title: "Group 2", iconName: "star", memberActionIDs: ["action.3", "action.4"])
        let group1ID = coordinator.actionGroupDefs.first(where: { $0.title == "Group 1" })!.id
        let group2ID = coordinator.actionGroupDefs.first(where: { $0.title == "Group 2" })!.id

        coordinator.addToGroup(actionID: "action.1", groupID: group2ID)
        XCTAssertEqual(coordinator.actionGroupDefs.count, 2)
        XCTAssertEqual(coordinator.actionGroupDefs.first(where: { $0.id == group1ID })?.memberActionIDs, ["action.2"])
        XCTAssertEqual(coordinator.actionGroupDefs.first(where: { $0.id == group2ID })?.memberActionIDs, ["action.3", "action.4", "action.1"])
    }

    func testAddToGroupInsertsAtIndex() {
        coordinator.createGroup(title: "Group 1", iconName: "folder", memberActionIDs: ["action.1", "action.2"])
        let groupID = coordinator.actionGroupDefs[0].id

        coordinator.addToGroup(actionID: "action.3", groupID: groupID, atIndex: 1)
        XCTAssertEqual(coordinator.actionGroupDefs[0].memberActionIDs, ["action.1", "action.3", "action.2"])
    }

    func testCoordinatorPreventsIneligibleActionsFromEnteringGroup() {
        let aiTools = DummyAction(
            id: "builtin.aiTools",
            title: "AI Tools",
            chrome: ActionChrome(popupBehavior: .perform, launchesAI: true)
        )
        let wordCompletion = DummyAction(
            id: "builtin.completion",
            title: "Word Completion",
            chrome: ActionChrome(popupBehavior: .provideCompletions)
        )
        let aiPreset = DummyAction(
            id: "preset.proofread",
            title: "Proofread",
            chrome: ActionChrome(popupBehavior: .perform, source: .ai)
        )
        coordinator.register(action: aiTools)
        coordinator.register(action: wordCompletion)
        coordinator.register(action: aiPreset)

        // Try creating group with ineligible actions
        coordinator.createGroup(
            title: "Mixed Group",
            iconName: "folder",
            memberActionIDs: ["action.1", "builtin.aiTools", "builtin.completion", "preset.proofread"]
        )
        let group = coordinator.actionGroupDefs.first(where: { $0.title == "Mixed Group" })
        XCTAssertNotNil(group)
        XCTAssertEqual(group?.memberActionIDs, ["action.1"])

        guard let groupID = group?.id else { return }

        // Try adding AI tools
        coordinator.addToGroup(actionID: "builtin.aiTools", groupID: groupID)
        XCTAssertFalse(coordinator.actionGroupDefs[0].memberActionIDs.contains("builtin.aiTools"))

        // Try adding word completion
        coordinator.addToGroup(actionID: "builtin.completion", groupID: groupID)
        XCTAssertFalse(coordinator.actionGroupDefs[0].memberActionIDs.contains("builtin.completion"))

        // Try adding AI preset
        coordinator.addToGroup(actionID: "preset.proofread", groupID: groupID)
        XCTAssertFalse(coordinator.actionGroupDefs[0].memberActionIDs.contains("preset.proofread"))

        // Try adding another group into this group
        coordinator.createGroup(title: "Other Group", iconName: "folder", memberActionIDs: ["action.2"])
        let otherGroupID = coordinator.actionGroupDefs.first(where: { $0.title == "Other Group" })!.id
        coordinator.addToGroup(actionID: otherGroupID, groupID: groupID)
        XCTAssertFalse(coordinator.actionGroupDefs.first(where: { $0.id == groupID })!.memberActionIDs.contains(otherGroupID))
    }

    func testCoordinatorSyncCatalogOrderOnGroupUpdate() {
        coordinator.createGroup(title: "Reorder Group", iconName: "folder", memberActionIDs: ["action.1", "action.2", "action.3"])
        guard let groupID = coordinator.actionGroupDefs.first?.id else { return XCTFail() }

        // Reverse order of members
        coordinator.updateGroup(groupID: groupID, title: "Reorder Group", iconName: "folder", memberActionIDs: ["action.3", "action.2", "action.1"])

        XCTAssertEqual(coordinator.actionGroupDefs.first?.memberActionIDs, ["action.3", "action.2", "action.1"])

        // Check catalog action order
        let catalogIDs = coordinator.actions.map(\.id)
        guard let gIndex = catalogIDs.firstIndex(of: groupID) else { return XCTFail("Group ID not found in catalog") }
        guard catalogIDs.count > gIndex + 3 else {
            return XCTFail("Expected three member entries after the group parent, got \(catalogIDs)")
        }
        XCTAssertEqual(Array(catalogIDs[(gIndex + 1)...(gIndex + 3)]), ["action.3", "action.2", "action.1"])
    }

    func testUpdateGroupRetainsUnregisteredExistingMember() {
        coordinator.createGroup(title: "Retain Test", iconName: "folder", memberActionIDs: ["action.1", "action.2"])
        guard let groupID = coordinator.actionGroupDefs.first?.id else { return XCTFail() }

        // Unregister action.1 (e.g. extension unloaded or disabled)
        coordinator.unregister(actionID: "action.1")
        XCTAssertFalse(coordinator.actions.contains(where: { $0.id == "action.1" }))

        // Update the group (e.g. renaming or reordering with action.1 still in member list)
        coordinator.updateGroup(
            groupID: groupID,
            title: "Retain Test Renamed",
            iconName: "folder",
            memberActionIDs: ["action.2", "action.1"]
        )

        // Verify that action.1 is retained even though it is currently unregistered
        let group = coordinator.actionGroupDefs.first(where: { $0.id == groupID })
        XCTAssertNotNil(group)
        XCTAssertEqual(group?.memberActionIDs, ["action.2", "action.1"])
        XCTAssertEqual(group?.title, "Retain Test Renamed")
    }

    func testExtensionGroupPackageActionsAreIneligibleForCustomGrouping() {
        // Extension group package with a .showSubActions parent and sub-actions
        let groupParent = DummyAction(
            id: "pkg.dev.tools",
            title: "Dev Tools",
            chrome: ActionChrome(
                rowStyle: .actionGroup,
                popupBehavior: .showSubActions,
                source: .extensionPkg(packageID: "pkg.dev")
            )
        )
        let groupChild = DummyAction(
            id: "pkg.dev.format",
            title: "Format Code",
            chrome: ActionChrome(
                popupBehavior: .perform,
                source: .extensionPkg(packageID: "pkg.dev")
            )
        )
        // Standalone unaffected extension action in another package without .showSubActions
        let standaloneAction = DummyAction(
            id: "pkg.standalone.run",
            title: "Run Script",
            chrome: ActionChrome(
                popupBehavior: .perform,
                source: .extensionPkg(packageID: "pkg.standalone")
            )
        )

        coordinator.register(action: groupParent)
        coordinator.register(action: groupChild)
        coordinator.register(action: standaloneAction)

        // Sub-actions and parents from extension group package must be ineligible
        XCTAssertFalse(coordinator.isEligibleForGrouping(actionID: "pkg.dev.format"))
        XCTAssertFalse(coordinator.isEligibleForGrouping(actionID: "pkg.dev.tools"))

        // Unaffected standalone extension action must preserve eligibility
        XCTAssertTrue(coordinator.isEligibleForGrouping(actionID: "pkg.standalone.run"))

        // Attempting to create group with ineligible child should filter it out
        coordinator.createGroup(
            title: "Custom Group",
            iconName: "folder",
            memberActionIDs: ["pkg.standalone.run", "pkg.dev.format"]
        )
        let group = coordinator.actionGroupDefs.first(where: { $0.title == "Custom Group" })
        XCTAssertNotNil(group)
        XCTAssertEqual(group?.memberActionIDs, ["pkg.standalone.run"])

        guard let groupID = group?.id else { return }

        // Attempting to addToGroup with ineligible child should be rejected
        coordinator.addToGroup(actionID: "pkg.dev.format", groupID: groupID)
        XCTAssertFalse(coordinator.actionGroupDefs[0].memberActionIDs.contains("pkg.dev.format"))

        // Attempting to updateGroup with ineligible child should reject it
        coordinator.updateGroup(
            groupID: groupID,
            title: "Custom Group",
            iconName: "folder",
            memberActionIDs: ["pkg.standalone.run", "pkg.dev.format"]
        )
        XCTAssertEqual(coordinator.actionGroupDefs[0].memberActionIDs, ["pkg.standalone.run"])
    }

    func testMemberActionIDsForCustomAndExtensionGroups() {
        // Custom group
        coordinator.createGroup(
            title: "Custom Group",
            iconName: "folder",
            memberActionIDs: ["action.1", "action.2"]
        )
        let customGroupID = coordinator.actionGroupDefs[0].id
        XCTAssertEqual(coordinator.memberActionIDs(for: customGroupID), ["action.1", "action.2"])

        // Extension group with sub-actions
        let groupParent = GroupAction(
            id: "com.test.group",
            title: "Test Group",
            icon: .symbol("folder"),
            chrome: ActionChrome(
                rowStyle: .actionGroup,
                popupBehavior: .showSubActions,
                source: .extensionPkg(packageID: "com.test.group")
            )
        )
        let subAction1 = DummyAction(
            id: "com.test.group.sub1",
            title: "Sub 1",
            chrome: ActionChrome(
                rowStyle: .standard,
                popupBehavior: .perform,
                source: .extensionPkg(packageID: "com.test.group")
            )
        )
        let subAction2 = DummyAction(
            id: "com.test.group.sub2",
            title: "Sub 2",
            chrome: ActionChrome(
                rowStyle: .standard,
                popupBehavior: .perform,
                source: .extensionPkg(packageID: "com.test.group")
            )
        )
        coordinator.register(action: groupParent)
        coordinator.register(action: subAction1)
        coordinator.register(action: subAction2)

        XCTAssertEqual(
            coordinator.memberActionIDs(for: "com.test.group"),
            ["com.test.group.sub1", "com.test.group.sub2"]
        )

        // Non-existent group
        XCTAssertEqual(coordinator.memberActionIDs(for: "unknown.group"), [])
    }
}

final class ActionCoordinatorStartupTests: XCTestCase {
    let packageID = "com.custom.startup.test"
    var tempDir: URL!
    private var savedActionOrder: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        savedActionOrder = await MainActor.run { () -> [String] in
            let saved = DefaultSettingsStore.shared.get(.actionOrder)
            TestIsolation.reset()
            ExtensionManager.shared.actionFactory = DefaultActionFactory()
            return saved
        }
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        let pid = packageID
        let restoredOrder = savedActionOrder
        await MainActor.run {
            ActionRegistry.shared.unregister(actionID: pid)
            ExtensionManager.shared.actionFactory = nil
            DefaultSettingsStore.shared.set(.actionOrder, value: restoredOrder)
        }
        if let tempDir = tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try await super.tearDown()
    }

    @MainActor
    func testLoadInitialStateLoadsManifestPackage() async throws {
        let action = CustomAction(
            id: packageID,
            title: "Startup Action",
            iconName: "star",
            type: .textSnippet(template: "hello")
        )
        try CustomActionManifestWriter.write(action: action, to: tempDir)

        let rulesURL = tempDir.appendingPathComponent("rules.json")
        try #"{"rules":[]}"#.data(using: .utf8)?.write(to: rulesURL)

        ActionRegistry.shared.unregister(actionID: packageID)
        XCTAssertFalse(ActionRegistry.shared.actions.contains(where: { $0.id == packageID }))

        let coordinator = ActionCoordinator()
        await coordinator.loadInitialState(extensionsDirectory: tempDir, rulesURL: rulesURL)

        let registeredActions = ActionRegistry.shared.actions
        XCTAssertTrue(registeredActions.contains(where: { $0.id == packageID }))
    }
}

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
        coordinator.register(action: TestStubAction(id: "test.mock", title: "Mock"))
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

private typealias DummyAction = TestStubAction
