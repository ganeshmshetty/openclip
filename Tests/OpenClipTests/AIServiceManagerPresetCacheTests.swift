import XCTest
@testable import Core
@testable import OpenClip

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
