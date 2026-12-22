import XCTest
@testable import Core
@testable import OpenClip

@MainActor
final class AIServiceManagerPresetCacheTests: XCTestCase {
    override func setUp() {
        super.setUp()
        TestIsolation.reset()
    }

    private func encoded(_ presets: [AIActionPreset]) throws -> String {
        let data = try JSONEncoder().encode(presets)
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }

    func testPresetCacheUpdatesAfterSetterDirectPropertyAndSettingsStoreWrites() throws {
        let manager = AIServiceManager.shared
        let savedRaw = manager.actionPresetsJSON
        defer {
            DefaultSettingsStore.shared.set(.aiActionPresetsJSON, value: savedRaw)
        }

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
        DefaultSettingsStore.shared.set(.aiActionPresetsJSON, value: try encoded([gamma]))
        XCTAssertEqual(manager.presets, [gamma])
        XCTAssertEqual(manager.preset(id: "gamma"), gamma)
        XCTAssertEqual(manager.preset(forActionID: "ai.preset.gamma"), gamma)
    }

    func testPresetCacheFallsBackToDefaultsOnEmptyOrCorruptJSON() throws {
        let manager = AIServiceManager.shared
        let savedRaw = manager.actionPresetsJSON
        defer {
            DefaultSettingsStore.shared.set(.aiActionPresetsJSON, value: savedRaw)
        }

        manager.presets = [AIActionPreset(id: "custom", title: "Custom", prompt: "p")]
        manager.actionPresetsJSON = ""
        XCTAssertEqual(manager.presets, AIServiceManager.defaultPresets)
        XCTAssertEqual(manager.preset(id: "proofread")?.id, "proofread")
        XCTAssertNil(manager.preset(id: "custom"))

        DefaultSettingsStore.shared.set(.aiActionPresetsJSON, value: "{not valid json")
        XCTAssertEqual(manager.presets, AIServiceManager.defaultPresets)
        XCTAssertEqual(manager.preset(id: "rewrite")?.id, "rewrite")
    }

    func testAIActionEnablementTracksPresetToggleAndGlobalAISwitch() {
        let manager = AIServiceManager.shared
        let savedRaw = manager.actionPresetsJSON
        let savedAIEnabled = manager.isAIEnabled
        defer {
            DefaultSettingsStore.shared.set(.aiActionPresetsJSON, value: savedRaw)
            manager.isAIEnabled = savedAIEnabled
        }

        let context = ActionContext(selection: SelectionContext(text: "input"))
        let action = AIAction(presetID: "toggle", title: "Toggle")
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
