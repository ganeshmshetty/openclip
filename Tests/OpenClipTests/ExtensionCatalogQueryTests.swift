// ExtensionCatalogQueryTests.swift
// OpenClipTests
//
// Covers local catalog search/sort helpers against the checked-in real-shape fixture.
import XCTest
@testable import Core

final class ExtensionCatalogQueryTests: XCTestCase {
    private func fixtureItems() throws -> [ExtensionItem] {
        try StoreCatalogFixtures.catalog().extensions
    }

    func testEmptyQueryReturnsAllItemsInOrder() throws {
        let items = try fixtureItems()
        XCTAssertEqual(ExtensionCatalogQuery.filter(items, query: "").map(\.id), items.map(\.id))
        XCTAssertEqual(ExtensionCatalogQuery.filter(items, query: "   \n\t").map(\.id), items.map(\.id))
    }

    func testFilterMatchesNameDescriptionAuthorAndKeywordsCaseInsensitively() throws {
        let items = try fixtureItems()

        XCTAssertEqual(ExtensionCatalogQuery.filter(items, query: "qr").map(\.id), ["com.openclip.qrcode"])
        XCTAssertEqual(ExtensionCatalogQuery.filter(items, query: "SERVERLESS").map(\.id), ["io.appwrite.openclip"])
        XCTAssertEqual(ExtensionCatalogQuery.filter(items, query: "matej").map(\.id), ["io.appwrite.openclip"])
        XCTAssertEqual(ExtensionCatalogQuery.filter(items, query: "selected text").map(\.id), ["com.openclip.base64"])
        XCTAssertEqual(ExtensionCatalogQuery.filter(items, query: "二维码").map(\.id), ["com.openclip.qrcode"])
        XCTAssertEqual(ExtensionCatalogQuery.filter(items, query: "DiAgrAm").map(\.id), ["com.openclip.render-mermaid"])
        XCTAssertTrue(ExtensionCatalogQuery.filter(items, query: "no-such-token-xyz").isEmpty)
    }

    func testSortByPopularity() throws {
        let items = try fixtureItems()
        XCTAssertEqual(ExtensionCatalogQuery.sorted(items, by: .popularity).map(\.id), [
            "com.openclip.shortenlink",
            "com.openclip.qrcode",
            "com.openclip.render-mermaid",
            "com.openclip.base64",
            "io.appwrite.openclip"
        ])
    }

    func testSortByRecentlyAdded() throws {
        let items = try fixtureItems()
        XCTAssertEqual(ExtensionCatalogQuery.sorted(items, by: .recentlyAdded).map(\.id), [
            "com.openclip.render-mermaid",
            "com.openclip.base64",
            "com.openclip.qrcode",
            "io.appwrite.openclip",
            "com.openclip.shortenlink"
        ])
    }

    func testSortByName() throws {
        let items = try fixtureItems()
        XCTAssertEqual(ExtensionCatalogQuery.sorted(items, by: .name).map(\.name), [
            "Appwrite",
            "Base64",
            "QR Code",
            "Render Mermaid",
            "Shorten Link"
        ])
    }

    func testRecentlyAddedTieBreaksByVersionDescending() {
        let addedAt = "2026-01-01T00:00:00Z"
        func item(_ id: String, version: String) -> ExtensionItem {
            ExtensionItem(
                id: id,
                name: id,
                description: "",
                author: "",
                icon: "",
                downloadCount: 0,
                downloadURL: "",
                version: version,
                addedAt: addedAt
            )
        }
        let items = [
            item("a", version: "1.9.0"),
            item("b", version: "2.0.0"),
            item("c", version: "1.10.0")
        ]
        XCTAssertEqual(
            ExtensionCatalogQuery.sorted(items, by: .recentlyAdded).map(\.version),
            ["2.0.0", "1.10.0", "1.9.0"]
        )
    }

    func testSearchCombinesFilterAndSortWithoutMutatingInput() throws {
        let items = try fixtureItems()
        let originalIDs = items.map(\.id)

        let results = ExtensionCatalogQuery.search(items, query: "openclip", sort: .popularity)
        XCTAssertEqual(results.map(\.id), [
            "com.openclip.shortenlink",
            "com.openclip.qrcode",
            "com.openclip.render-mermaid",
            "com.openclip.base64"
        ])
        XCTAssertEqual(items.map(\.id), originalIDs)
        XCTAssertEqual(ExtensionCatalogQuery.search(items, query: "serverless").map(\.id), ["io.appwrite.openclip"])
    }

    func testPaginationHelper() throws {
        let items = try fixtureItems()
        XCTAssertEqual(ExtensionCatalogQuery.page(items, page: 1, pageSize: 2).map(\.id), [
            "io.appwrite.openclip",
            "com.openclip.base64"
        ])
        XCTAssertEqual(ExtensionCatalogQuery.page(items, page: 2, pageSize: 2).map(\.id), [
            "com.openclip.qrcode",
            "com.openclip.render-mermaid"
        ])
        XCTAssertEqual(ExtensionCatalogQuery.page(items, page: 3, pageSize: 2).map(\.id), ["com.openclip.shortenlink"])
        XCTAssertTrue(ExtensionCatalogQuery.page(items, page: 4, pageSize: 2).isEmpty)
        XCTAssertTrue(ExtensionCatalogQuery.page(items, page: 0, pageSize: 2).isEmpty)
        XCTAssertTrue(ExtensionCatalogQuery.page(items, page: 1, pageSize: 0).isEmpty)
    }
}
