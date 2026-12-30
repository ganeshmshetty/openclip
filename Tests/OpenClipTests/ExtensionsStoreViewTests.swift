// ExtensionsStoreViewTests.swift
// OpenClip
//
// Covers the catalog-backed Store view model: local search/sort, featured/new derivation,
// cached-first loading, refresh failure handling, and offline errors.
import XCTest
@testable import Core
@testable import OpenClip

private final class TestCatalogBox: @unchecked Sendable {
    var catalog: StoreCatalog?
    var cachedCatalog: StoreCatalog?
    var catalogError: Error?
    var catalogSource: StoreFetchSource = .network
    var fetchDelayNanos: UInt64 = 0
    var fetchCount = 0

    var details: ExtensionDetails?
    var cachedDetails: ExtensionDetails?
    var detailsError: Error?
    var detailsFetchCount = 0
}

private actor FakeCatalog: ExtensionCatalogFetching {
    let box: TestCatalogBox

    init(_ configure: @Sendable (TestCatalogBox) -> Void = { _ in }) {
        box = TestCatalogBox()
        configure(box)
    }

    func setCatalog(_ catalog: StoreCatalog?) { box.catalog = catalog }
    func setCachedCatalog(_ catalog: StoreCatalog?) { box.cachedCatalog = catalog }
    func setCatalogError(_ error: Error?) { box.catalogError = error }
    func setCatalogSource(_ source: StoreFetchSource) { box.catalogSource = source }
    func setFetchDelay(_ nanos: UInt64) { box.fetchDelayNanos = nanos }
    func fetchCount() -> Int { box.fetchCount }

    func fetchCatalog() async throws -> StoreFetchResult<StoreCatalog> {
        box.fetchCount += 1
        let delay = box.fetchDelayNanos
        if delay > 0 {
            try? await Task.sleep(nanoseconds: delay)
        }
        if let error = box.catalogError { throw error }
        guard let catalog = box.catalog else {
            throw ExtensionCatalogError.networkFailure(url: nil, reason: "No test catalogue configured")
        }
        return StoreFetchResult(value: catalog, source: box.catalogSource, etag: nil)
    }

    func cachedCatalog() async -> StoreCatalog? {
        box.cachedCatalog
    }

    func fetchDetails(for item: ExtensionItem, catalogBaseURL: URL?) async throws -> StoreFetchResult<ExtensionDetails> {
        box.detailsFetchCount += 1
        if let error = box.detailsError { throw error }
        guard let details = box.details else {
            throw ExtensionCatalogError.invalidDetails(id: item.id, reason: "No test details configured")
        }
        return StoreFetchResult(value: details, source: .network, etag: nil)
    }

    func cachedDetails(forID id: String) async -> ExtensionDetails? {
        box.cachedDetails
    }
}

final class ExtensionsStoreViewTests: XCTestCase {
    private func makeItem(
        _ id: String,
        name: String? = nil,
        description: String = "",
        author: String = "OpenClip Team",
        downloads: Int = 0,
        version: String? = "1.0.0",
        addedAt: String? = nil,
        keywords: [String]? = nil,
        details: String? = nil
    ) -> ExtensionItem {
        ExtensionItem(
            id: id,
            name: name ?? id,
            description: description,
            author: author,
            icon: "icon.svg",
            downloadCount: downloads,
            downloadURL: "https://github.com/ganeshmshetty/openclip-extensions/releases/download/\(id)/package.zip",
            version: version,
            addedAt: addedAt,
            keywords: keywords,
            details: details ?? "details/\(id.lowercased()).json"
        )
    }

    private func makeCatalog(
        featured: [String] = [],
        extensions: [ExtensionItem]
    ) -> StoreCatalog {
        StoreCatalog(generatedAt: "2026-12-30T00:00:00Z", featured: featured, extensions: extensions)
    }

    @MainActor
    func testInitialState() {
        let viewModel = ExtensionsStoreViewModel(catalog: FakeCatalog())
        XCTAssertEqual(viewModel.searchQuery, "")
        XCTAssertTrue(viewModel.extensions.isEmpty)
        XCTAssertEqual(viewModel.currentPage, 1)
        XCTAssertFalse(viewModel.isLoading)
        XCTAssertNil(viewModel.networkError)
        XCTAssertFalse(viewModel.isShowingStaleData)
    }

    @MainActor
    func testLoadCatalogDerivesFeaturedAndNewShowcaseFromCatalogFixture() async throws {
        let fixture = try StoreCatalogFixtures.catalog()
        let catalog = FakeCatalog { $0.catalog = fixture }
        let viewModel = ExtensionsStoreViewModel(catalog: catalog)

        await viewModel.loadAll()

        XCTAssertEqual(viewModel.extensions.count, fixture.extensions.count)
        XCTAssertEqual(viewModel.featuredItems.map(\.id), [
            "com.openclip.render-mermaid",
            "com.openclip.qrcode",
            "com.openclip.shortenlink"
        ])
        XCTAssertEqual(viewModel.newItems.map(\.id), [
            "com.openclip.base64",
            "io.appwrite.openclip"
        ])
        XCTAssertEqual(viewModel.featuredSectionItems.map(\.id), viewModel.featuredItems.map(\.id))
        XCTAssertEqual(viewModel.newSectionItems.map(\.id), viewModel.newItems.map(\.id))
        XCTAssertFalse(viewModel.remainingAllSectionItems.contains { item in
            viewModel.featuredSectionItems.contains { $0.id == item.id }
                || viewModel.newSectionItems.contains { $0.id == item.id }
        })
        let fetchCount = await catalog.fetchCount()
        XCTAssertEqual(fetchCount, 1)
    }

    @MainActor
    func testNewShowcasePicksFourNewestNonFeaturedWithStableTiebreak() async {
        let items = [
            makeItem("featured-newest", addedAt: "2026-12-30T00:00:00Z"),
            makeItem("oldest", addedAt: "2026-01-01T00:00:00Z"),
            makeItem("new-b", version: "1.1.0", addedAt: "2026-12-20T00:00:00Z"),
            makeItem("new-a", version: "1.2.0", addedAt: "2026-12-20T00:00:00Z"),
            makeItem("mid", addedAt: "2026-12-01T00:00:00Z"),
            makeItem("undated", version: "1.0.0", addedAt: nil),
            makeItem("recent", addedAt: "2026-12-25T00:00:00Z")
        ]
        let catalog = makeCatalog(featured: ["featured-newest"], extensions: items)
        let viewModel = ExtensionsStoreViewModel(catalog: FakeCatalog { $0.catalog = catalog })

        await viewModel.loadAll()

        XCTAssertEqual(viewModel.newItems.map(\.id), ["recent", "new-a", "new-b", "mid"])
        XCTAssertEqual(Set(viewModel.newItems.map(\.id)).intersection(["featured-newest"]), [])
    }

    @MainActor
    func testLocalSearchMatchesNameDescriptionAuthorAndKeywordsWithoutNetwork() async {
        let items = [
            makeItem("com.a.one", name: "Alpha", description: "First tool", author: "Alice", keywords: ["spectrum"]),
            makeItem("com.b.two", name: "Beta", description: "Second helper", author: "Bob", keywords: ["barcode"]),
            makeItem("com.c.three", name: "Gamma", description: "Third thing", author: "Carol")
        ]
        let catalog = FakeCatalog { box in
            box.catalog = StoreCatalog(generatedAt: "2026-12-30T00:00:00Z", extensions: items)
        }
        let viewModel = ExtensionsStoreViewModel(catalog: catalog)
        await viewModel.loadAll()
        let loadedFetchCount = await catalog.fetchCount()
        XCTAssertEqual(loadedFetchCount, 1)

        viewModel.searchQuery = "alpha"
        viewModel.queryDidChange()
        XCTAssertEqual(viewModel.flatDisplayedExtensions.map(\.id), ["com.a.one"])

        viewModel.searchQuery = "HELPER"
        viewModel.queryDidChange()
        XCTAssertEqual(viewModel.flatDisplayedExtensions.map(\.id), ["com.b.two"])

        viewModel.searchQuery = "carol"
        viewModel.queryDidChange()
        XCTAssertEqual(viewModel.flatDisplayedExtensions.map(\.id), ["com.c.three"])

        viewModel.searchQuery = "spectrum"
        viewModel.queryDidChange()
        XCTAssertEqual(viewModel.flatDisplayedExtensions.map(\.id), ["com.a.one"])

        viewModel.searchQuery = "nothing-matches"
        viewModel.queryDidChange()
        XCTAssertTrue(viewModel.flatDisplayedExtensions.isEmpty)
        let finalFetchCount = await catalog.fetchCount()
        XCTAssertEqual(finalFetchCount, 1, "local typing must never trigger catalog network calls")
    }

    @MainActor
    func testSortOptionsMapToCatalogOrderingAndKeepSearchOrder() async {
        let items = [
            makeItem("com.a.a", name: "Bravo", downloads: 5, addedAt: "2026-01-01T00:00:00Z"),
            makeItem("com.a.b", name: "alpha", downloads: 500, addedAt: "2026-03-01T00:00:00Z"),
            makeItem("com.a.c", name: "Charlie", downloads: 150, addedAt: "2026-02-01T00:00:00Z")
        ]
        let catalog = FakeCatalog { box in
            box.catalog = StoreCatalog(generatedAt: "2026-12-30T00:00:00Z", extensions: items)
        }
        let viewModel = ExtensionsStoreViewModel(catalog: catalog)
        await viewModel.loadAll()

        XCTAssertEqual(viewModel.displayedExtensions.map(\.id), ["com.a.a", "com.a.b", "com.a.c"])

        viewModel.selectedSort = .downloads
        XCTAssertEqual(viewModel.displayedExtensions.map(\.id), ["com.a.b", "com.a.c", "com.a.a"])

        viewModel.selectedSort = .name
        XCTAssertEqual(viewModel.displayedExtensions.map(\.name), ["alpha", "Bravo", "Charlie"])

        viewModel.selectedSort = .recentlyAdded
        XCTAssertEqual(viewModel.displayedExtensions.map(\.id), ["com.a.b", "com.a.c", "com.a.a"])

        viewModel.searchQuery = "a"
        viewModel.selectedSort = .downloads
        XCTAssertEqual(viewModel.displayedExtensions.map(\.id), ["com.a.b", "com.a.c", "com.a.a"])
    }

    @MainActor
    func testCachedCatalogIsShownImmediatelyWhileNetworkFetchIsInFlight() async {
        let item = makeItem("com.test.cached", name: "Cached")
        let catalog = makeCatalog(extensions: [item])
        let fake = FakeCatalog { box in
            box.catalog = catalog
            box.cachedCatalog = catalog
            box.fetchDelayNanos = 200_000_000
        }
        let viewModel = ExtensionsStoreViewModel(catalog: fake)

        let load = Task { await viewModel.loadAll() }
        try? await waitUntil { !viewModel.extensions.isEmpty }

        XCTAssertEqual(viewModel.extensions.map(\.id), ["com.test.cached"])
        XCTAssertTrue(viewModel.isLoading)
        await load.value
        XCTAssertFalse(viewModel.isLoading)
        let fetchCount = await fake.fetchCount()
        XCTAssertEqual(fetchCount, 1)
    }

    @MainActor
    func testConcurrentAppearLoadsOnlyFetchTheCatalogOnce() async {
        let item = makeItem("com.test.once", name: "Once")
        let fake = FakeCatalog { box in
            box.catalog = StoreCatalog(generatedAt: "2026-12-30T00:00:00Z", extensions: [item])
            box.fetchDelayNanos = 100_000_000
        }
        let viewModel = ExtensionsStoreViewModel(catalog: fake)

        let first = Task { await viewModel.loadAll() }
        try? await waitUntil { viewModel.isLoading }
        let second = Task { await viewModel.loadAll() }
        await second.value
        await first.value

        let fetchCount = await fake.fetchCount()
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(viewModel.extensions.map(\.id), ["com.test.once"])
    }

    @MainActor
    func testRefreshFailureKeepsExistingDataAndShowsStaleState() async {
        let item = makeItem("com.test.keep", name: "Keep")
        let fake = FakeCatalog { box in
            box.catalog = StoreCatalog(generatedAt: "2026-12-30T00:00:00Z", extensions: [item])
        }
        let viewModel = ExtensionsStoreViewModel(catalog: fake)
        await viewModel.loadAll()
        XCTAssertEqual(viewModel.extensions.map(\.id), ["com.test.keep"])

        await fake.setCatalogError(URLError(.notConnectedToInternet))
        await viewModel.refreshCatalog()

        let fetchCount = await fake.fetchCount()
        XCTAssertEqual(fetchCount, 2)
        XCTAssertEqual(viewModel.extensions.map(\.id), ["com.test.keep"])
        XCTAssertTrue(viewModel.isShowingStaleData)
        XCTAssertNotNil(viewModel.networkError)
        XCTAssertFalse(viewModel.isLoading)
    }

    @MainActor
    func testOfflineWithoutCacheSurfacesError() async {
        let fake = FakeCatalog { box in
            box.catalogError = URLError(.notConnectedToInternet)
        }
        let viewModel = ExtensionsStoreViewModel(catalog: fake)

        await viewModel.loadAll()

        XCTAssertTrue(viewModel.extensions.isEmpty)
        XCTAssertFalse(viewModel.isLoading)
        XCTAssertNotNil(viewModel.networkError)
        XCTAssertFalse(viewModel.isShowingStaleData)
    }

    @MainActor
    func testStaleCacheSourceMarksStoreAsStale() async {
        let item = makeItem("com.test.stale", name: "Stale")
        let fake = FakeCatalog { box in
            box.catalog = StoreCatalog(generatedAt: "2026-12-30T00:00:00Z", extensions: [item])
            box.catalogSource = .staleCache
        }
        let viewModel = ExtensionsStoreViewModel(catalog: fake)

        await viewModel.loadAll()

        XCTAssertEqual(viewModel.extensions.map(\.id), ["com.test.stale"])
        XCTAssertTrue(viewModel.isShowingStaleData)
        XCTAssertNil(viewModel.networkError)
    }

    @MainActor
    func testFlatNewPageUsesTheNewSelectionNotTheWholeCatalogue() async {
        var items: [ExtensionItem] = []
        for i in 0..<20 {
            let added = i < 2 ? "2026-12-29T00:00:00Z" : "2026-08-01T00:00:00Z"
            items.append(makeItem("ext-\(i)", name: "Ext \(i)", addedAt: added))
        }
        let catalog = StoreCatalog(generatedAt: "2026-12-30T00:00:00Z", extensions: items)
        let fake = FakeCatalog { box in
            box.catalog = catalog
        }
        let viewModel = ExtensionsStoreViewModel(catalog: fake)
        await viewModel.loadAll()

        viewModel.selectedSort = .recentlyAdded
        XCTAssertEqual(viewModel.flatDisplayedExtensions.count, 12)
        XCTAssertTrue(viewModel.flatDisplayedExtensions.contains { $0.id == "ext-0" })

        viewModel.selectedSort = .downloads
        XCTAssertEqual(viewModel.flatDisplayedExtensions.count, 20)
    }

    @MainActor
    func testNewPageSearchIncludesEveryMatchWithoutTheFloor() async {
        let items = (0..<15).map { makeItem("matching-\($0)", name: "Matching \($0)", addedAt: "2020-01-01T00:00:00Z") }
            + [makeItem("other", name: "Other", addedAt: "2026-12-30T00:00:00Z")]
        let fake = FakeCatalog { box in
            box.catalog = StoreCatalog(generatedAt: "2026-12-30T00:00:00Z", extensions: items)
        }
        let viewModel = ExtensionsStoreViewModel(catalog: fake)
        await viewModel.loadAll()
        viewModel.selectedSort = .recentlyAdded
        viewModel.searchQuery = "matching"

        XCTAssertEqual(viewModel.flatDisplayedExtensions.count, 15)
        XCTAssertTrue(viewModel.flatDisplayedExtensions.allSatisfy { $0.id.hasPrefix("matching-") })
    }

    @MainActor
    func testIsNewUsesStableAddedDateAcrossUpdates() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-08T00:00:00Z"))
        func item(_ version: String?, _ added: String?) -> ExtensionItem {
            makeItem("x", version: version, addedAt: added)
        }
        XCTAssertTrue(ExtensionsStoreViewModel.isNew(
            item("1.2.0", "2026-10-05T00:00:00Z"), now: now),
            "added 3 days ago and since updated is still new")
        XCTAssertTrue(ExtensionsStoreViewModel.isNew(
            item("1.0.0", "2026-10-07T00:00:00Z"), now: now))
        XCTAssertFalse(ExtensionsStoreViewModel.isNew(
            item("1.2.0", "2026-08-01T00:00:00Z"), now: now),
            "an old extension is not revived by a recent update")
        XCTAssertFalse(ExtensionsStoreViewModel.isNew(
            item("1.0.0", "2026-09-01T00:00:00Z"), now: now))
    }

    @MainActor
    func testNewSelectionUsesWindowWithFloor() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-08T00:00:00Z"))
        let recentUpdated = makeItem("recent-updated", version: "1.1.0", addedAt: "2026-10-05T00:00:00Z")
        var pool = [recentUpdated]
        for i in 0..<20 { pool.append(makeItem("old-\(i)", addedAt: "2026-08-01T00:00:00Z")) }

        let floored = ExtensionsStoreViewModel.newSelection(pool, now: now)
        XCTAssertEqual(floored.count, 12)
        XCTAssertEqual(floored.first?.id, "recent-updated")
    }

    @MainActor
    func testDerivedStoreListsStayStableAndUpdateWhenInputsChange() {
        let viewModel = ExtensionsStoreViewModel(catalog: FakeCatalog())
        let featured = makeItem("com.openclip.quick-translate", name: "Quick Translate", downloads: 20)
        let fresh = makeItem("com.openclip.fresh", name: "Fresh", downloads: 3, version: "1.0.0")
        let other = makeItem("com.openclip.other", name: "Other", downloads: 1)
        viewModel.extensions = [featured, fresh, other]
        viewModel.newItems = [fresh]

        let firstFeatured = viewModel.featuredSectionItems
        let firstNewDisplay = viewModel.newDisplayItems
        let firstNewSection = viewModel.newSectionItems
        let firstRemaining = viewModel.remainingAllSectionItems
        let firstLastID = viewModel.lastRenderedSectionedItemID

        XCTAssertEqual(viewModel.featuredSectionItems.map(\.id), firstFeatured.map(\.id))
        XCTAssertEqual(viewModel.newDisplayItems.map(\.id), firstNewDisplay.map(\.id))
        XCTAssertEqual(viewModel.newSectionItems.map(\.id), firstNewSection.map(\.id))
        XCTAssertEqual(viewModel.remainingAllSectionItems.map(\.id), firstRemaining.map(\.id))
        XCTAssertEqual(viewModel.lastRenderedSectionedItemID, firstLastID)
        XCTAssertEqual(viewModel.featuredSectionItems.map(\.id), ["com.openclip.quick-translate"])
        XCTAssertEqual(viewModel.newSectionItems.map(\.id), ["com.openclip.fresh"])
        XCTAssertEqual(viewModel.lastRenderedSectionedItemID, viewModel.remainingAllSectionItems.last?.id
            ?? viewModel.newSectionItems.last?.id
            ?? viewModel.featuredSectionItems.last?.id)

        viewModel.newItems = []
        viewModel.featuredItems = [other, featured]
        viewModel.extensions = [other]
        XCTAssertEqual(viewModel.featuredSectionItems.map(\.id), ["com.openclip.other", "com.openclip.quick-translate"])
        XCTAssertTrue(viewModel.newDisplayItems.map(\.id).contains("com.openclip.other"))
    }

    @MainActor
    func testFeaturedLookupAndRemainingSections() async {
        let featured = makeItem("com.a.f", name: "Featured")
        let new = makeItem("com.a.n", name: "New", addedAt: "2026-12-29T00:00:00Z")
        let newer = (1...3).map { makeItem("com.a.n\($0)", name: "New \($0)", addedAt: "2026-12-2\($0)T00:00:00Z") }
        let other = makeItem("com.a.o", name: "Other", addedAt: "2026-01-01T00:00:00Z")
        let fake = FakeCatalog { box in
            box.catalog = StoreCatalog(
                generatedAt: "2026-12-30T00:00:00Z",
                featured: [featured.id],
                extensions: [featured, new] + newer + [other]
            )
        }
        let viewModel = ExtensionsStoreViewModel(catalog: fake)
        await viewModel.loadAll()

        XCTAssertTrue(viewModel.isFeatured(featured))
        XCTAssertFalse(viewModel.isFeatured(new))
        XCTAssertEqual(viewModel.remainingAllSectionItems.map(\.id), ["com.a.o"])
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 2) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}
