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

    func testRetiredOpenAIModelsMapToTheirReplacements() {
        XCTAssertEqual(CloudServiceProvider.openai.replacementForRetiredModel("gpt-5-mini"), "gpt-6.1-terra")
        XCTAssertEqual(CloudServiceProvider.openai.replacementForRetiredModel(" GPT-5 "), "gpt-6.2-sol")
        XCTAssertEqual(CloudServiceProvider.openai.replacementForRetiredModel("gpt-5-nano-2025-08-07"), "gpt-6-luna")
        XCTAssertNil(CloudServiceProvider.openai.replacementForRetiredModel("gpt-5-pro"))
        XCTAssertNil(CloudServiceProvider.openai.replacementForRetiredModel("gpt-6.1-terra"))
        XCTAssertNil(CloudServiceProvider.openrouter.replacementForRetiredModel("gpt-5-mini"))
        for model in CloudServiceProvider.openai.defaultModels {
            XCTAssertNil(CloudServiceProvider.openai.replacementForRetiredModel(model), model)
        }
    }

    @MainActor
    func testCloudProviderResolvesRetiredModelOnlyOnDefaultEndpoint() {
        let official = CloudAPIProvider(apiKey: "k", model: "gpt-5-mini", serviceProvider: .openai)
        XCTAssertEqual(official.model, "gpt-6.1-terra")
        let proxied = CloudAPIProvider(apiKey: "k", model: "gpt-5-mini", serviceProvider: .openai, customBaseURL: "http://localhost:8080/v1")
        XCTAssertEqual(proxied.model, "gpt-5-mini")
    }
}
