// ExtensionDetailsViewModelTests.swift
// OpenClipTests
//
// Covers the in-app extension details sheet model: cached-first loading, success, error and retry,
// plus localization coverage for the details/sheet strings.
import XCTest
@testable import Core
@testable import OpenClip

private final class DetailsCatalogBox: @unchecked Sendable {
    var details: ExtensionDetails?
    var cachedDetails: ExtensionDetails?
    var error: Error?
    var fetchDelayNanos: UInt64 = 0
    var fetchCount = 0
}

private actor FakeDetailsCatalog: ExtensionCatalogFetching {
    let box: DetailsCatalogBox

    init(_ configure: @Sendable (DetailsCatalogBox) -> Void = { _ in }) {
        box = DetailsCatalogBox()
        configure(box)
    }

    func setDetails(_ details: ExtensionDetails?) { box.details = details }
    func setError(_ error: Error?) { box.error = error }
    func fetchCount() -> Int { box.fetchCount }

    func fetchCatalog() async throws -> StoreFetchResult<StoreCatalog> {
        throw ExtensionCatalogError.emptyCatalog
    }

    func cachedCatalog() async -> StoreCatalog? { nil }

    func fetchDetails(for item: ExtensionItem, catalogBaseURL: URL?) async throws -> StoreFetchResult<ExtensionDetails> {
        box.fetchCount += 1
        let delay = box.fetchDelayNanos
        if delay > 0 {
            try? await Task.sleep(nanoseconds: delay)
        }
        if let error = box.error { throw error }
        guard let details = box.details else {
            throw ExtensionCatalogError.invalidDetails(id: item.id, reason: "No test details configured")
        }
        return StoreFetchResult(value: details, source: .network, etag: nil)
    }

    func cachedDetails(forID id: String) async -> ExtensionDetails? {
        box.cachedDetails
    }
}

final class ExtensionDetailsViewModelTests: XCTestCase {
    private func sampleItem() -> ExtensionItem {
        ExtensionItem(
            id: "com.openclip.shortenlink",
            name: "Shorten Link",
            description: "Shorten links",
            author: "OpenClip Team",
            icon: "icon.svg",
            downloadCount: 1500,
            downloadURL: "https://github.com/ganeshmshetty/openclip-extensions/releases/download/com.openclip.shortenlink@1.2.4/ShortenLink.openclipext.zip",
            version: "1.2.4",
            details: "details/com.openclip.shortenlink.json"
        )
    }

    private func sampleDetails() throws -> ExtensionDetails {
        try StoreCatalogFixtures.details(id: "com.openclip.shortenlink")
    }

    @MainActor
    func testLoadFetchesDetailsAndClearsLoading() async throws {
        let details = try sampleDetails()
        let catalog = FakeDetailsCatalog { $0.details = details }
        let viewModel = ExtensionDetailsViewModel(item: sampleItem(), catalog: catalog)

        await viewModel.load()

        XCTAssertEqual(viewModel.details, details)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertFalse(viewModel.isLoading)
        let fetchCount = await catalog.fetchCount()
        XCTAssertEqual(fetchCount, 1)
    }

    @MainActor
    func testCachedDetailsAreShownImmediatelyWhileFetchIsInFlight() async throws {
        let details = try sampleDetails()
        let catalog = FakeDetailsCatalog { box in
            box.details = details
            box.cachedDetails = details
            box.fetchDelayNanos = 200_000_000
        }
        let viewModel = ExtensionDetailsViewModel(item: sampleItem(), catalog: catalog)

        let load = Task { await viewModel.load() }
        try await waitUntil { viewModel.details != nil }

        XCTAssertEqual(viewModel.details?.id, details.id)
        XCTAssertFalse(viewModel.isLoading)
        await load.value
        let fetchCount = await catalog.fetchCount()
        XCTAssertEqual(fetchCount, 1)
    }

    @MainActor
    func testErrorWithoutCacheSurfacesMessageAndRetryRecovers() async throws {
        let details = try sampleDetails()
        let error = ExtensionCatalogError.httpStatus(code: 503, url: nil)
        let catalog = FakeDetailsCatalog { box in
            box.error = error
        }
        let viewModel = ExtensionDetailsViewModel(item: sampleItem(), catalog: catalog)

        await viewModel.load()
        XCTAssertNil(viewModel.details)
        XCTAssertEqual(viewModel.errorMessage, error.localizedDescription)
        XCTAssertFalse(viewModel.isLoading)

        await catalog.setDetails(details)
        await catalog.setError(nil)
        await viewModel.retry()

        XCTAssertEqual(viewModel.details, details)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertFalse(viewModel.isLoading)
        let fetchCount = await catalog.fetchCount()
        XCTAssertEqual(fetchCount, 2)
    }

    @MainActor
    func testErrorKeepsCachedDetailsVisible() async throws {
        let details = try sampleDetails()
        let catalog = FakeDetailsCatalog { box in
            box.cachedDetails = details
            box.error = ExtensionCatalogError.networkFailure(url: nil, reason: "offline")
        }
        let viewModel = ExtensionDetailsViewModel(item: sampleItem(), catalog: catalog)

        await viewModel.load()

        XCTAssertEqual(viewModel.details, details)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertFalse(viewModel.isLoading)
    }

    func testNewDetailsAndChecksumStringsCoverEveryCompleteLocale() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalogURL = repoRoot.appendingPathComponent("Sources/OpenClip/Resources/Localizable.xcstrings")
        let rosterURL = repoRoot.appendingPathComponent("scripts/supported-languages.json")
        let catalogData = try Data(contentsOf: catalogURL)
        let rosterData = try Data(contentsOf: rosterURL)
        let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: catalogData) as? [String: Any])
        let strings = try XCTUnwrap(catalog["strings"] as? [String: [String: Any]])
        let roster = try XCTUnwrap(JSONSerialization.jsonObject(with: rosterData) as? [String: Any])
        let requiredLocales = try XCTUnwrap(roster["complete"] as? [String])

        let expectedKeys = [
            "Details",
            "Loading details…",
            "Unable to Load Details",
            "Retry",
            "README",
            "Action Type",
            "Minimum Version",
            "Source",
            "Files",
            "Requirements",
            "Sub-actions",
            "Requires selection",
            "Requires paste target",
            "Input",
            "Regular Expression",
            "Apps",
            "Required Options",
            "Allowed Values",
            "The downloaded extension failed checksum verification and was not installed."
        ]

        for key in expectedKeys {
            let entry = try XCTUnwrap(strings[key], "Missing localization key \(key)")
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any], "Missing localizations for \(key)")
            for locale in requiredLocales {
                let localized = try XCTUnwrap(localizations[locale] as? [String: Any], "\(key) missing \(locale)")
                let unit = try XCTUnwrap(localized["stringUnit"] as? [String: Any], "\(key) \(locale) missing stringUnit")
                let value = try XCTUnwrap(unit["value"] as? String, "\(key) \(locale) missing value")
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(key) \(locale) empty")
            }
        }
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
