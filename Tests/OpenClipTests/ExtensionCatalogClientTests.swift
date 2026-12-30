// ExtensionCatalogClientTests.swift
// OpenClipTests
//
// Covers conditional GET caching, ETag persistence, stale fallback, details resolution,
// schema validation, and offline behavior without real networking.
import XCTest
@testable import Core

final class ExtensionCatalogClientTests: XCTestCase {
    private var tempDirectory: URL!
    private var tokens: [String] = []
    private let catalogURL = URL(string: "https://example.test/openclip-extensions/catalog.json")!

    override func setUp() async throws {
        try await super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExtensionCatalogClientTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        tokens = []
    }

    override func tearDown() async throws {
        for token in tokens {
            StoreCatalogURLProtocol.unregister(token)
        }
        tokens.removeAll()
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try await super.tearDown()
    }

    private func makeSession(_ handler: @escaping StoreCatalogURLProtocol.Handler) -> (token: String, session: URLSession) {
        let token = StoreCatalogURLProtocol.register(handler)
        tokens.append(token)
        return (token, StoreCatalogURLProtocol.makeSession(token: token))
    }

    private func makeClient(
        session: URLSession,
        baseURL: URL? = nil,
        cacheDirectory: URL? = nil
    ) -> ExtensionCatalogClient {
        ExtensionCatalogClient(
            baseURL: baseURL ?? catalogURL,
            cacheDirectory: cacheDirectory ?? tempDirectory,
            session: session
        )
    }

    private func modifiedSchemaVersion(_ data: Data, to version: Int) throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["schemaVersion"] = version
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func qrcodeItemAndDetails() throws -> (item: ExtensionItem, data: Data) {
        let catalog = try StoreCatalogFixtures.catalog()
        let item = try XCTUnwrap(catalog.extensions.first { $0.id == "com.openclip.qrcode" })
        let detailsData = try StoreCatalogFixtures.detailsData(id: "com.openclip.qrcode")
        return (item, detailsData)
    }

    func testDefaultConfiguration() {
        let client = ExtensionCatalogClient()
        XCTAssertEqual(
            client.baseURL.absoluteString,
            "https://ganeshmshetty.github.io/openclip-extensions/catalog.json"
        )
        XCTAssertEqual(client.cacheDirectory, Constants.storeCacheDirectory)
        XCTAssertTrue(Constants.storeCacheDirectory.path.hasSuffix(".openclip/cache/store"))
    }

    func testInitial200StoresCatalogAndETag() async throws {
        let catalogData = try StoreCatalogFixtures.catalogData()
        let (token, session) = makeSession { _ in
            StoreCatalogURLProtocol.StubResponse(
                statusCode: 200,
                headers: ["ETag": "\"catalog-v1\"", "Content-Type": "application/json"],
                body: catalogData
            )
        }
        let client = makeClient(session: session)

        let result = try await client.fetchCatalog()

        XCTAssertEqual(result.source, .network)
        XCTAssertEqual(result.etag, "\"catalog-v1\"")
        XCTAssertEqual(result.value.extensions.count, 5)
        let requests = StoreCatalogURLProtocol.requests(for: token)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].url, catalogURL)
        XCTAssertNil(requests[0].value(forHTTPHeaderField: "If-None-Match"))

        let cached = await client.cachedCatalog()
        XCTAssertEqual(cached, result.value)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: tempDirectory.appendingPathComponent("catalog.json").path
        ))
    }

    func test304ReusesCachedCatalogAcrossClientInstances() async throws {
        let catalogData = try StoreCatalogFixtures.catalogData()
        let (token, session) = makeSession { request in
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"catalog-v1\"" {
                return StoreCatalogURLProtocol.StubResponse(
                    statusCode: 304,
                    headers: ["ETag": "\"catalog-v1\""]
                )
            }
            return StoreCatalogURLProtocol.StubResponse(
                statusCode: 200,
                headers: ["ETag": "\"catalog-v1\""],
                body: catalogData
            )
        }

        let firstClient = makeClient(session: session)
        let first = try await firstClient.fetchCatalog()
        XCTAssertEqual(first.source, .network)

        let secondClient = makeClient(session: session)
        let second = try await secondClient.fetchCatalog()

        XCTAssertEqual(second.source, .cache)
        XCTAssertEqual(second.value, first.value)
        XCTAssertEqual(second.etag, "\"catalog-v1\"")
        let requests = StoreCatalogURLProtocol.requests(for: token)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "If-None-Match"), "\"catalog-v1\"")
    }

    func test200UpdateReplacesCacheAndETag() async throws {
        let catalog = try StoreCatalogFixtures.catalog()
        let originalData = try StoreCatalogFixtures.catalogData()
        let updated = StoreCatalog(
            schemaVersion: 1,
            generatedAt: "2026-12-31T00:00:00Z",
            featured: catalog.featured,
            extensions: catalog.extensions
        )
        let updatedData = try JSONEncoder().encode(updated)
        let callCount = StoreCatalogLockedBox(0)
        let (token, session) = makeSession { request in
            let call = callCount.withLock { count -> Int in
                count += 1
                return count
            }
            switch call {
            case 1:
                return StoreCatalogURLProtocol.StubResponse(
                    statusCode: 200,
                    headers: ["ETag": "\"v1\""],
                    body: originalData
                )
            case 2:
                return StoreCatalogURLProtocol.StubResponse(
                    statusCode: 200,
                    headers: ["ETag": "\"v2\""],
                    body: updatedData
                )
            default:
                if request.value(forHTTPHeaderField: "If-None-Match") == "\"v2\"" {
                    return StoreCatalogURLProtocol.StubResponse(
                        statusCode: 304,
                        headers: ["ETag": "\"v2\""]
                    )
                }
                return StoreCatalogURLProtocol.StubResponse(
                    statusCode: 200,
                    headers: ["ETag": "\"v2\""],
                    body: updatedData
                )
            }
        }
        let client = makeClient(session: session)

        let first = try await client.fetchCatalog()
        XCTAssertEqual(first.source, .network)
        let second = try await client.fetchCatalog()
        XCTAssertEqual(second.source, .network)
        XCTAssertEqual(second.etag, "\"v2\"")
        XCTAssertEqual(second.value.generatedAt, "2026-12-31T00:00:00Z")

        let cached = await client.cachedCatalog()
        XCTAssertEqual(cached, updated)

        let reloadedClient = makeClient(session: session)
        let third = try await reloadedClient.fetchCatalog()
        XCTAssertEqual(third.source, .cache)
        XCTAssertEqual(third.value, updated)
        XCTAssertEqual(third.etag, "\"v2\"")

        let requests = StoreCatalogURLProtocol.requests(for: token)
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "If-None-Match"), "\"v2\"")
    }

    func testNetworkErrorAndHTTPErrorWithCacheReturnStaleCache() async throws {
        let catalogData = try StoreCatalogFixtures.catalogData()
        let (token, session) = makeSession { _ in
            StoreCatalogURLProtocol.StubResponse(
                statusCode: 200,
                headers: ["ETag": "\"v1\""],
                body: catalogData
            )
        }
        let client = makeClient(session: session)
        let first = try await client.fetchCatalog()

        StoreCatalogURLProtocol.setHandler(token) { _ in
            throw URLError(.notConnectedToInternet)
        }
        let staleNetwork = try await client.fetchCatalog()
        XCTAssertEqual(staleNetwork.source, .staleCache)
        XCTAssertEqual(staleNetwork.value, first.value)
        XCTAssertEqual(staleNetwork.etag, "\"v1\"")

        StoreCatalogURLProtocol.setHandler(token) { _ in
            StoreCatalogURLProtocol.StubResponse(statusCode: 503, body: Data("unavailable".utf8))
        }
        let staleHTTP = try await client.fetchCatalog()
        XCTAssertEqual(staleHTTP.source, .staleCache)
        XCTAssertEqual(staleHTTP.value, first.value)

        let requests = StoreCatalogURLProtocol.requests(for: token)
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
    }

    func testMalformedResponseFallsBackWithoutWipingValidCache() async throws {
        let catalogData = try StoreCatalogFixtures.catalogData()
        let (token, session) = makeSession { _ in
            StoreCatalogURLProtocol.StubResponse(
                statusCode: 200,
                headers: ["ETag": "\"v1\""],
                body: catalogData
            )
        }
        let client = makeClient(session: session)
        let first = try await client.fetchCatalog()

        StoreCatalogURLProtocol.setHandler(token) { _ in
            StoreCatalogURLProtocol.StubResponse(
                statusCode: 200,
                headers: ["ETag": "\"v2\""],
                body: Data("{not valid json".utf8)
            )
        }
        let stale = try await client.fetchCatalog()
        XCTAssertEqual(stale.source, .staleCache)
        XCTAssertEqual(stale.value, first.value)
        let cachedAfter = await client.cachedCatalog()
        XCTAssertEqual(cachedAfter, first.value)

        StoreCatalogURLProtocol.setHandler(token) { request in
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"" {
                return StoreCatalogURLProtocol.StubResponse(
                    statusCode: 304,
                    headers: ["ETag": "\"v1\""]
                )
            }
            return StoreCatalogURLProtocol.StubResponse(
                statusCode: 200,
                headers: ["ETag": "\"unexpected\""],
                body: catalogData
            )
        }
        let revalidated = try await client.fetchCatalog()
        XCTAssertEqual(revalidated.source, .cache)

        let requests = StoreCatalogURLProtocol.requests(for: token)
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
    }

    func testNetworkFailureWithoutCacheThrowsClearError() async throws {
        let (token, session) = makeSession { _ in
            throw URLError(.notConnectedToInternet)
        }
        let client = makeClient(session: session)

        do {
            _ = try await client.fetchCatalog()
            XCTFail("Expected network failure without a cache")
        } catch let error as ExtensionCatalogError {
            guard case .networkFailure(let url, let reason) = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
            XCTAssertEqual(url, catalogURL)
            XCTAssertFalse(reason.isEmpty)
            XCTAssertTrue(error.localizedDescription.contains("Extension store request failed"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let cached = await client.cachedCatalog()
        XCTAssertNil(cached)
        XCTAssertEqual(StoreCatalogURLProtocol.requests(for: token).count, 1)
    }

    func testEmptyCatalogResponseIsRejectedWithoutWritingCache() async throws {
        let empty = StoreCatalog(schemaVersion: 1, generatedAt: "2026-12-30T06:06:23Z", featured: [], extensions: [])
        let data = try JSONEncoder().encode(empty)
        let (_, session) = makeSession { _ in
            StoreCatalogURLProtocol.StubResponse(
                statusCode: 200,
                headers: ["ETag": "\"empty\""],
                body: data
            )
        }
        let client = makeClient(session: session)

        do {
            _ = try await client.fetchCatalog()
            XCTFail("Expected empty catalog rejection")
        } catch let error as ExtensionCatalogError {
            XCTAssertEqual(error, .emptyCatalog)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let cached = await client.cachedCatalog()
        XCTAssertNil(cached)
    }

    func testSchemaVersionRejectionForCatalogAndDetails() async throws {
        let badCatalog = try modifiedSchemaVersion(try StoreCatalogFixtures.catalogData(), to: 2)
        let (_, catalogSession) = makeSession { _ in
            StoreCatalogURLProtocol.StubResponse(
                statusCode: 200,
                headers: ["ETag": "\"bad-catalog\""],
                body: badCatalog
            )
        }
        let catalogClient = makeClient(session: catalogSession)
        do {
            _ = try await catalogClient.fetchCatalog()
            XCTFail("Expected schema rejection")
        } catch let error as ExtensionCatalogError {
            XCTAssertEqual(error, .unsupportedSchemaVersion(found: 2, supported: 1))
            XCTAssertTrue(error.localizedDescription.contains("schema version 2"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let (item, _) = try qrcodeItemAndDetails()
        let badDetails = try modifiedSchemaVersion(try StoreCatalogFixtures.detailsData(id: item.id), to: 3)
        let (_, detailsSession) = makeSession { _ in
            StoreCatalogURLProtocol.StubResponse(
                statusCode: 200,
                headers: ["ETag": "\"bad-details\""],
                body: badDetails
            )
        }
        let detailsClient = makeClient(session: detailsSession)
        do {
            _ = try await detailsClient.fetchDetails(for: item)
            XCTFail("Expected details schema rejection")
        } catch let error as ExtensionCatalogError {
            XCTAssertEqual(error, .unsupportedSchemaVersion(found: 3, supported: 1))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let cachedCatalog = await catalogClient.cachedCatalog()
        XCTAssertNil(cachedCatalog)
        let cachedDetails = await detailsClient.cachedDetails(for: item)
        XCTAssertNil(cachedDetails)
    }

    func testDetailsRelativeURLResolutionCachingAndOfflineFallback() async throws {
        let (item, detailsData) = try qrcodeItemAndDetails()
        let expectedURL = URL(string: "https://example.test/openclip-extensions/details/com.openclip.qrcode.json")!
        let (token, session) = makeSession { request in
            guard request.url == expectedURL else {
                throw URLError(.badURL)
            }
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"qr-v1\"" {
                return StoreCatalogURLProtocol.StubResponse(
                    statusCode: 304,
                    headers: ["ETag": "\"qr-v1\""]
                )
            }
            return StoreCatalogURLProtocol.StubResponse(
                statusCode: 200,
                headers: ["ETag": "\"qr-v1\""],
                body: detailsData
            )
        }
        let client = makeClient(session: session)

        let first = try await client.fetchDetails(for: item)
        XCTAssertEqual(first.source, .network)
        XCTAssertEqual(first.etag, "\"qr-v1\"")
        XCTAssertEqual(first.value.id, "com.openclip.qrcode")
        XCTAssertEqual(first.value.options.count, 2)
        XCTAssertEqual(first.value.requirements?.requiresSelection, true)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: tempDirectory.appendingPathComponent("details/com.openclip.qrcode.json").path
        ))

        let cached = await client.cachedDetails(forID: item.id)
        XCTAssertEqual(cached, first.value)
        let cachedViaItem = await client.cachedDetails(for: item)
        XCTAssertEqual(cachedViaItem, first.value)

        let newClient = makeClient(session: session)
        let revalidated = try await newClient.fetchDetails(for: item)
        XCTAssertEqual(revalidated.source, .cache)
        XCTAssertEqual(revalidated.value, first.value)

        StoreCatalogURLProtocol.setHandler(token) { _ in
            throw URLError(.notConnectedToInternet)
        }
        let stale = try await client.fetchDetails(for: item)
        XCTAssertEqual(stale.source, .staleCache)
        XCTAssertEqual(stale.value, first.value)
        XCTAssertEqual(stale.etag, "\"qr-v1\"")

        let requests = StoreCatalogURLProtocol.requests(for: token)
        XCTAssertEqual(requests.count, 3)
        XCTAssertTrue(requests.allSatisfy { $0.url == expectedURL })
        XCTAssertNil(requests[0].value(forHTTPHeaderField: "If-None-Match"))
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "If-None-Match"), "\"qr-v1\"")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "If-None-Match"), "\"qr-v1\"")
    }

    func testFetchDetailsUsesExplicitCatalogBaseURL() async throws {
        let (item, detailsData) = try qrcodeItemAndDetails()
        let overrideCatalogURL = URL(string: "https://override.example/ext/catalog.json")!
        let expectedURL = URL(string: "https://override.example/ext/details/com.openclip.qrcode.json")!
        let (token, session) = makeSession { request in
            guard request.url == expectedURL else {
                throw URLError(.badURL)
            }
            return StoreCatalogURLProtocol.StubResponse(
                statusCode: 200,
                headers: ["ETag": "\"override\""],
                body: detailsData
            )
        }
        let client = makeClient(session: session)

        let result = try await client.fetchDetails(for: item, catalogBaseURL: overrideCatalogURL)

        XCTAssertEqual(result.source, .network)
        XCTAssertEqual(StoreCatalogURLProtocol.requests(for: token).first?.url, expectedURL)
    }

    func testFetchDetailsRejectsMissingOrInvalidDetailsPathWithoutNetworking() async throws {
        let (token, session) = makeSession { _ in
            StoreCatalogURLProtocol.StubResponse(statusCode: 200)
        }
        let client = makeClient(session: session)

        let missing = ExtensionItem(
            id: "com.example.nodetails",
            name: "No Details",
            description: "",
            author: "",
            icon: "",
            downloadCount: 0,
            downloadURL: ""
        )
        do {
            _ = try await client.fetchDetails(for: missing)
            XCTFail("Expected missing details path error")
        } catch let error as ExtensionCatalogError {
            XCTAssertEqual(error, .missingDetailsPath(id: "com.example.nodetails"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let invalid = ExtensionItem(
            id: "com.example.invalid",
            name: "Invalid",
            description: "",
            author: "",
            icon: "",
            downloadCount: 0,
            downloadURL: "",
            details: "file:///tmp/details.json"
        )
        do {
            _ = try await client.fetchDetails(for: invalid)
            XCTFail("Expected invalid details path error")
        } catch let error as ExtensionCatalogError {
            XCTAssertEqual(
                error,
                .invalidDetailsPath(id: "com.example.invalid", path: "file:///tmp/details.json")
            )
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertTrue(StoreCatalogURLProtocol.requests(for: token).isEmpty)
    }

    func test304WithoutCacheThrowsCacheUnavailable() async throws {
        let (_, session) = makeSession { _ in
            StoreCatalogURLProtocol.StubResponse(statusCode: 304)
        }
        let client = makeClient(session: session)

        do {
            _ = try await client.fetchCatalog()
            XCTFail("Expected cache unavailable error")
        } catch let error as ExtensionCatalogError {
            guard case .cacheUnavailable = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
            XCTAssertTrue(error.localizedDescription.contains("no valid cached document"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
