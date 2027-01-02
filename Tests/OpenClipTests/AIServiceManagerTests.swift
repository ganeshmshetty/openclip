import XCTest
@testable import Core
@testable import OpenClip

/// Regression coverage for issue #42: reverting `cloudAPIKey` after a failed `SecretStore` write
/// must not re-enter the `didSet` observer. When persisting both the new value and the reverted old
/// value fails, the naive revert ping-pongs and exhausts the stack.
@MainActor
final class AIServiceManagerPersistenceTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        SecretStore.setFileURLForTesting(tempDir.appendingPathComponent("secrets.json"))
    }

    override func tearDown() async throws {
        // Clear the in-memory singleton while the test store is still installed (whether it works or
        // not), then restore the real store location so later suites never touch the test path.
        AIServiceManager.shared.cloudAPIKey = ""
        SecretStore.setFileURLForTesting(Constants.secretsFileURL)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try await super.tearDown()
    }

    func testFailedPersistenceRevertsWithoutRecursing() throws {
        let manager = AIServiceManager.shared
        manager.cloudAPIKey = "old-key"
        XCTAssertEqual(manager.cloudAPIKey, "old-key")

        // Point the store at a path whose parent is a regular file, so every write fails at open().
        let blocker = tempDir.appendingPathComponent("blocker")
        try Data("not a directory".utf8).write(to: blocker)
        SecretStore.setFileURLForTesting(blocker.appendingPathComponent("secrets.json"))

        manager.cloudAPIKey = "new-key"

        XCTAssertEqual(manager.cloudAPIKey, "old-key", "A failed write must revert to the previous value, not recurse")
    }
}

@MainActor
final class AIServiceManagerPresetCacheTests: XCTestCase {
    private func makeManager() -> (manager: AIServiceManager, store: MemorySettingsStore) {
        let store = MemorySettingsStore()
        return (AIServiceManager(settingsStore: store), store)
    }

    private func encoded(_ presets: [AIActionPreset]) throws -> String {
        let data = try JSONEncoder().encode(presets)
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }

    func testPresetCacheUpdatesAfterSetterDirectPropertyAndSettingsStoreWrites() throws {
        let (manager, store) = makeManager()

        let alpha = AIActionPreset(id: "alpha", title: "Alpha", prompt: "p", isEnabled: true)
        manager.presets = [alpha]
        XCTAssertEqual(manager.presets, [alpha])
        XCTAssertEqual(manager.preset(id: "alpha"), alpha)
        XCTAssertEqual(manager.preset(forActionID: "ai.preset.alpha"), alpha)

        let beta = AIActionPreset(id: "beta", title: "Beta", prompt: "p", isEnabled: false)
        manager.actionPresetsJSON = try encoded([beta])
        XCTAssertEqual(manager.presets, [beta])
        XCTAssertEqual(manager.preset(id: "beta"), beta)
        XCTAssertNil(manager.preset(id: "alpha"))

        let gamma = AIActionPreset(id: "gamma", title: "Gamma", prompt: "p", isEnabled: true)
        store.set(.aiActionPresetsJSON, value: try encoded([gamma]))
        XCTAssertEqual(manager.presets, [gamma])
        XCTAssertEqual(manager.preset(id: "gamma"), gamma)
        XCTAssertEqual(manager.preset(forActionID: "ai.preset.gamma"), gamma)
    }

    func testPresetCacheFallsBackToDefaultsOnEmptyOrCorruptJSON() throws {
        let (manager, store) = makeManager()

        manager.presets = [AIActionPreset(id: "custom", title: "Custom", prompt: "p")]
        manager.actionPresetsJSON = ""
        XCTAssertEqual(manager.presets, AIServiceManager.defaultPresets)
        XCTAssertEqual(manager.preset(id: "proofread")?.id, "proofread")
        XCTAssertNil(manager.preset(id: "custom"))

        store.set(.aiActionPresetsJSON, value: "{not valid json")
        XCTAssertEqual(manager.presets, AIServiceManager.defaultPresets)
        XCTAssertEqual(manager.preset(id: "rewrite")?.id, "rewrite")
    }

    func testDuplicatePresetIDsResolveAndUpdateFirstEntry() {
        let (manager, _) = makeManager()
        let first = AIActionPreset(id: "duplicate", title: "First", prompt: "p", isEnabled: true)
        let second = AIActionPreset(id: "duplicate", title: "Second", prompt: "p", isEnabled: true)
        manager.presets = [first, second]

        XCTAssertEqual(manager.preset(id: "duplicate"), first)

        var updated = first
        updated.title = "Updated First"
        updated.isEnabled = false
        manager.updatePreset(updated)

        XCTAssertEqual(manager.preset(id: "duplicate")?.title, "Updated First")
        XCTAssertEqual(manager.preset(id: "duplicate")?.isEnabled, false)
        XCTAssertEqual(manager.presets.map(\.title), ["Updated First", "Second"])
    }

    func testAIActionEnablementTracksPresetToggleAndGlobalAISwitch() {
        let (manager, _) = makeManager()
        let context = ActionContext(selection: SelectionContext(text: "input"))
        let action = AIAction(presetID: "toggle", title: "Toggle", manager: manager)

        manager.isAIEnabled = true
        manager.presets = [AIActionPreset(id: "toggle", title: "Toggle", prompt: "p", isEnabled: true)]
        XCTAssertTrue(action.isEnabled(for: context))

        manager.presets = [AIActionPreset(id: "toggle", title: "Toggle", prompt: "p", isEnabled: false)]
        XCTAssertFalse(action.isEnabled(for: context))

        manager.presets = [AIActionPreset(id: "toggle", title: "Toggle", prompt: "p", isEnabled: true)]
        XCTAssertTrue(action.isEnabled(for: context))

        manager.isAIEnabled = false
        XCTAssertFalse(action.isEnabled(for: context))
    }
}

@MainActor
final class AISettingsSiblingImportTests: XCTestCase {
    func testSiblingBundleIDPairsDevAndRelease() {
        XCTAssertEqual(AIServiceManager.siblingBundleID(of: "com.openclip.OpenClip.dev"), "com.openclip.OpenClip")
        XCTAssertEqual(AIServiceManager.siblingBundleID(of: "com.openclip.OpenClip"), "com.openclip.OpenClip.dev")
        XCTAssertNil(AIServiceManager.siblingBundleID(of: "com.example.Other"))
    }

    func testUnconfiguredBuildAdoptsTheOtherBuildsSettings() {
        let source = MemorySettingsStore()
        source.set(.aiActiveProvider, value: "cloud")
        source.set(.aiCloudService, value: "google")
        source.set(.aiCloudModel, value: "gemini-flash-latest")
        let store = MemorySettingsStore()

        XCTAssertTrue(AIServiceManager.importAISettings(into: store, from: source))
        XCTAssertEqual(store.get(.aiActiveProvider), "cloud")
        XCTAssertEqual(store.get(.aiCloudService), "google")
        XCTAssertEqual(store.get(.aiCloudModel), "gemini-flash-latest")
    }

    func testConfiguredBuildKeepsItsOwnChoice() {
        let source = MemorySettingsStore()
        source.set(.aiActiveProvider, value: "cloud")
        let store = MemorySettingsStore()
        store.set(.aiActiveProvider, value: "local")

        XCTAssertFalse(AIServiceManager.importAISettings(into: store, from: source))
        XCTAssertEqual(store.get(.aiActiveProvider), "local")
    }

    func testNothingToImportWhenTheOtherBuildIsUnconfigured() {
        XCTAssertFalse(AIServiceManager.importAISettings(into: MemorySettingsStore(), from: MemorySettingsStore()))
    }
}
