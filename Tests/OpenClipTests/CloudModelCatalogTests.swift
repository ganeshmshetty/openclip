import XCTest
@testable import OpenClip
import Core

final class CloudModelCatalogTests: XCTestCase {
    func testNonChatModelsAreFilteredOut() {
        XCTAssertTrue(CloudModelCatalog.isChatModel("gpt-6.1-terra"))
        XCTAssertTrue(CloudModelCatalog.isChatModel("claude-sonnet-5-5"))
        XCTAssertFalse(CloudModelCatalog.isChatModel("text-embedding-3-large"))
        XCTAssertFalse(CloudModelCatalog.isChatModel("whisper-1"))
        XCTAssertFalse(CloudModelCatalog.isChatModel("gpt-4o-mini-tts"))
        XCTAssertFalse(CloudModelCatalog.isChatModel("gemini-2.5-flash-image"))
        XCTAssertFalse(CloudModelCatalog.isChatModel("example-video-1"))
        XCTAssertFalse(CloudModelCatalog.isChatModel("example-voice-1"))
    }

    func testOrderingIsNewestFirstAndDeduplicated() {
        let byDate = CloudModelCatalog.ordered([
            .init(id: "old", created: 100), .init(id: "new", created: 300), .init(id: "mid", created: 200), .init(id: "new", created: 300)
        ])
        XCTAssertEqual(byDate, ["new", "mid", "old"])

        let byName = CloudModelCatalog.ordered([
            .init(id: "gemini-2.5-pro", created: nil), .init(id: "gemini-3.1-pro", created: nil), .init(id: "gemini-10-pro", created: nil)
        ])
        XCTAssertEqual(byName, ["gemini-10-pro", "gemini-3.1-pro", "gemini-2.5-pro"])
    }

    func testCacheRoundTripAndFreshness() {
        let store = MemorySettingsStore()
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertNil(CloudModelCatalog.cached(for: .openai, store: store))
        CloudModelCatalog.save(["a", "b"], for: .openai, now: now, store: store)
        CloudModelCatalog.save([], for: .google, now: now, store: store)
        let snapshot = CloudModelCatalog.cached(for: .openai, store: store)
        XCTAssertEqual(snapshot?.models, ["a", "b"])
        XCTAssertNil(CloudModelCatalog.cached(for: .google, store: store))
        XCTAssertTrue(CloudModelCatalog.isFresh(snapshot!, now: now.addingTimeInterval(3_600)))
        XCTAssertFalse(CloudModelCatalog.isFresh(snapshot!, now: now.addingTimeInterval(CloudModelCatalog.cacheLifetime + 1)))
    }

    func testInvalidateRemovesOnlyThatProvidersCache() {
        let store = MemorySettingsStore()
        let now = Date(timeIntervalSince1970: 1_000_000)
        CloudModelCatalog.save(["a"], for: .openai, now: now, store: store)
        CloudModelCatalog.save(["b"], for: .google, now: now, store: store)

        CloudModelCatalog.invalidate(for: .openai, store: store)

        XCTAssertNil(CloudModelCatalog.cached(for: .openai, store: store))
        XCTAssertEqual(CloudModelCatalog.cached(for: .google, store: store)?.models, ["b"])
    }

    func testChoicesPreferLiveThenCacheThenFallbackAndKeepSavedModel() {
        let cached = CloudModelCatalog.Snapshot(fetchedAt: Date(), models: ["cached-1"])
        XCTAssertEqual(CloudModelCatalog.choices(live: ["live-1"], cached: cached, provider: .openai, current: nil), ["live-1"])
        XCTAssertEqual(CloudModelCatalog.choices(live: [], cached: cached, provider: .openai, current: nil), ["cached-1"])
        XCTAssertEqual(CloudModelCatalog.choices(live: [], cached: nil, provider: .openai, current: nil), CloudServiceProvider.openai.defaultModels)
        XCTAssertEqual(CloudModelCatalog.choices(live: ["live-1"], cached: nil, provider: .openai, current: "retired").first, "retired")
    }

    func testDefaultModelsAreNeverMarkedRetired() {
        for provider in CloudServiceProvider.allCases {
            for model in provider.defaultModels {
                XCTAssertNil(provider.replacementForRetiredModel(model), "\(provider.rawValue): \(model)")
            }
        }
    }

    func testRetiredModelLookupNormalizesInputAndScopesByProvider() throws {
        let canonical = try XCTUnwrap(CloudServiceProvider.openai.replacementForRetiredModel("gpt-5-mini"))
        XCTAssertEqual(CloudServiceProvider.openai.replacementForRetiredModel(" GPT-5-MINI "), canonical)
        XCTAssertNil(CloudServiceProvider.openrouter.replacementForRetiredModel("gpt-5-mini"))
    }

    func testPresetsRequireAnAPIKeyBeforeListingModels() async {
        for provider in [CloudServiceProvider.mistral, .xai, .cerebras, .together, .fireworks, .opencode, .opencodeGo] {
            do {
                _ = try await CloudAPIProvider.fetchAvailableModels(apiKey: "  ", provider: provider)
                XCTFail("expected a missing API key for \(provider.rawValue)")
            } catch let error as AIError {
                XCTAssertEqual(error, .missingAPIKey, provider.rawValue)
            } catch {
                XCTFail("unexpected error for \(provider.rawValue): \(error)")
            }
        }
    }

    func testModelQueryFiltersBySubstringAndKeepsTheCurrentSelection() {
        let models = ["default", "openai/gpt-oss-120b", "meta-llama/llama-3.3-70b", "qwen/qwen3"]
        XCTAssertEqual(CloudModelCatalog.matching(models, query: "  "), models)
        XCTAssertEqual(CloudModelCatalog.matching(models, query: "QWEN"), ["qwen/qwen3"])
        XCTAssertEqual(
            CloudModelCatalog.matching(models, query: "llama", keeping: "openai/gpt-oss-120b"),
            ["openai/gpt-oss-120b", "meta-llama/llama-3.3-70b"]
        )
        XCTAssertEqual(
            CloudModelCatalog.matching(models, query: "llama", keeping: "custom"),
            ["meta-llama/llama-3.3-70b"]
        )
        XCTAssertEqual(
            CloudModelCatalog.matching(models, query: "Default", label: { $0 == "default" ? "Default" : $0 }),
            ["default"]
        )
    }

    func testUnlistedCheckUsesLiveListOrCachedFallback() {
        let cached = CloudModelCatalog.Snapshot(fetchedAt: Date(), models: ["cached-a", "cached-b"])
        XCTAssertFalse(CloudModelCatalog.isUnlisted(nil, live: ["live-a"], cached: cached))
        XCTAssertFalse(CloudModelCatalog.isUnlisted("", live: ["live-a"], cached: cached))
        XCTAssertFalse(CloudModelCatalog.isUnlisted("default", live: ["live-a"], cached: cached))
        XCTAssertFalse(CloudModelCatalog.isUnlisted("custom", live: ["live-a"], cached: cached))
        XCTAssertFalse(CloudModelCatalog.isUnlisted("anything", live: [], cached: nil))
        XCTAssertTrue(CloudModelCatalog.isUnlisted("retired", live: [], cached: cached))
        XCTAssertFalse(CloudModelCatalog.isUnlisted("cached-a", live: [], cached: cached))
        XCTAssertTrue(CloudModelCatalog.isUnlisted("cached-a", live: ["live-a"], cached: cached))
        XCTAssertFalse(CloudModelCatalog.isUnlisted("live-a", live: ["live-a"], cached: cached))
    }

    @MainActor
    func testCloudProviderResolvesRetiredModelOnlyOnDefaultEndpoint() throws {
        let replacement = try XCTUnwrap(CloudServiceProvider.openai.replacementForRetiredModel("gpt-5-mini"))
        let official = CloudAPIProvider(apiKey: "k", model: "gpt-5-mini", serviceProvider: .openai)
        XCTAssertEqual(official.model, replacement)
        let proxied = CloudAPIProvider(apiKey: "k", model: "gpt-5-mini", serviceProvider: .openai, customBaseURL: "http://localhost:8080/v1")
        XCTAssertEqual(proxied.model, "gpt-5-mini")
    }
}

final class CloudEndpointSettingsTests: XCTestCase {
    func testLegacyURLOnlyAppliesToCustom() {
        let store = MemorySettingsStore()
        store.set(.aiCloudCustomURL, value: "https://api.inceptionlabs.ai/v1")

        XCTAssertEqual(CloudEndpointSettings.customURL(for: .custom, store: store), "https://api.inceptionlabs.ai/v1")
        XCTAssertEqual(CloudEndpointSettings.customURL(for: .opencodeGo, store: store), "")
    }

    func testOverridesAreScopedByProvider() {
        let store = MemorySettingsStore()
        CloudEndpointSettings.setCustomURL("https://opencode.ai/zen/go/v1", for: .opencodeGo, store: store)

        XCTAssertEqual(CloudEndpointSettings.customURL(for: .opencodeGo, store: store), "https://opencode.ai/zen/go/v1")
        XCTAssertEqual(CloudEndpointSettings.customURL(for: .openai, store: store), "")
        XCTAssertEqual(CloudEndpointSettings.customURL(for: .custom, store: store), "")
    }

    func testSettingCustomMirrorsLegacyKey() {
        let store = MemorySettingsStore()
        CloudEndpointSettings.setCustomURL("https://proxy.example/v1", for: .custom, store: store)

        XCTAssertEqual(store.get(.aiCloudCustomURL), "https://proxy.example/v1")
        XCTAssertEqual(CloudEndpointSettings.customURL(for: .custom, store: store), "https://proxy.example/v1")
    }

    func testClearingCustomDoesNotResurrectLegacyValue() {
        let store = MemorySettingsStore()
        store.set(.aiCloudCustomURL, value: "https://old.example/v1")
        CloudEndpointSettings.setCustomURL("", for: .custom, store: store)

        XCTAssertEqual(CloudEndpointSettings.customURL(for: .custom, store: store), "")
    }

    func testMigrationMovesLegacyURLToCustomAndClearsModelCacheOnce() {
        let store = MemorySettingsStore()
        store.set(.aiCloudCustomURL, value: "https://api.inceptionlabs.ai/v1")
        CloudModelCatalog.save(["mercury"], for: .opencodeGo, store: store)

        CloudEndpointSettings.migrateLegacyCustomURLIfNeeded(store: store)

        XCTAssertEqual(CloudEndpointSettings.customURL(for: .custom, store: store), "https://api.inceptionlabs.ai/v1")
        XCTAssertEqual(CloudEndpointSettings.customURL(for: .opencodeGo, store: store), "")
        XCTAssertNil(CloudModelCatalog.cached(for: .opencodeGo, store: store))

        CloudModelCatalog.save(["fresh"], for: .opencodeGo, store: store)
        CloudEndpointSettings.migrateLegacyCustomURLIfNeeded(store: store)
        XCTAssertEqual(CloudModelCatalog.cached(for: .opencodeGo, store: store)?.models, ["fresh"])
    }

    func testMigrationClearsModelCacheWithoutLegacyURL() {
        let store = MemorySettingsStore()
        CloudModelCatalog.save(["stale"], for: .opencodeGo, store: store)
        XCTAssertNil(store.rawObject(forKey: SettingKey.aiCloudCustomURLs.name))

        CloudEndpointSettings.migrateLegacyCustomURLIfNeeded(store: store)

        XCTAssertNil(CloudModelCatalog.cached(for: .opencodeGo, store: store))
        XCTAssertEqual(CloudEndpointSettings.customURL(for: .custom, store: store), "")

        CloudModelCatalog.save(["fresh"], for: .opencodeGo, store: store)
        CloudEndpointSettings.migrateLegacyCustomURLIfNeeded(store: store)
        XCTAssertEqual(CloudModelCatalog.cached(for: .opencodeGo, store: store)?.models, ["fresh"])
    }

    func testSettingsCatalogIncludesPerProviderOverrides() {
        XCTAssertTrue(SettingsCatalog.aiKeys.contains { $0.name == "aiCloudCustomURLs" })
    }
}
