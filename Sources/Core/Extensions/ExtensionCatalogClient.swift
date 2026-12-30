// ExtensionCatalogClient.swift
// OpenClip
//
// Fetches and caches the static extension store artifacts (catalog.json and per-extension
// details JSON) with conditional GETs, atomic on-disk cache entries, and stale-cache fallback.
// Pure Core — no AppKit/SwiftUI.
import Foundation

public enum StoreFetchSource: String, Sendable, Codable, Equatable {
    /// The response came from a fresh 2xx network body.
    case network
    /// A 304 Not Modified revalidated the cached document; content came from the disk cache.
    case cache
    /// The network request or response failed, so a previously cached document was served.
    case staleCache
}

public struct StoreFetchResult<Value: Sendable>: Sendable {
    public let value: Value
    public let source: StoreFetchSource
    public let etag: String?

    public init(value: Value, source: StoreFetchSource, etag: String? = nil) {
        self.value = value
        self.source = source
        self.etag = etag
    }
}

extension StoreFetchResult: Equatable where Value: Equatable {}

/// Seam for store catalog consumers (Store UI, onboarding, updates, details) so tests can
/// inject catalogs and failures without touching the network or disk.
public protocol ExtensionCatalogFetching: Sendable {
    func fetchCatalog() async throws -> StoreFetchResult<StoreCatalog>
    func cachedCatalog() async -> StoreCatalog?
    func fetchDetails(for item: ExtensionItem, catalogBaseURL: URL?) async throws -> StoreFetchResult<ExtensionDetails>
    func cachedDetails(forID id: String) async -> ExtensionDetails?
}

extension ExtensionCatalogFetching {
    public func fetchDetails(for item: ExtensionItem) async throws -> StoreFetchResult<ExtensionDetails> {
        try await fetchDetails(for: item, catalogBaseURL: nil)
    }

    public func cachedDetails(for item: ExtensionItem) async -> ExtensionDetails? {
        await cachedDetails(forID: item.id)
    }
}

public actor ExtensionCatalogClient {
    public static let defaultCatalogURL = URL(string: "https://ganeshmshetty.github.io/openclip-extensions/catalog.json")!
    public static let shared = ExtensionCatalogClient()

    public nonisolated let baseURL: URL
    public nonisolated let cacheDirectory: URL
    private let session: URLSession
    private static let catalogCacheFileName = "catalog.json"
    private static let detailsCacheDirectoryName = "details"

    public init(
        baseURL: URL = ExtensionCatalogClient.defaultCatalogURL,
        cacheDirectory: URL = Constants.storeCacheDirectory,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.cacheDirectory = cacheDirectory
        self.session = session
    }

    /// Conditional GET of the catalog. A 304 or failed/malformed response falls back to the
    /// on-disk cache when it is valid; throws when no usable cache exists.
    public func fetchCatalog() async throws -> StoreFetchResult<StoreCatalog> {
        let cacheFile = catalogCacheFile()
        return try await fetchDocument(url: baseURL, cacheFile: cacheFile, kind: .catalog) { data in
            try Self.decodeCatalog(data)
        }
    }

    /// Resolves `item.details` relative to `catalogBaseURL` (the catalog document URL,
    /// defaulting to `baseURL`) and fetches it with the same conditional-GET cache policy.
    public func fetchDetails(
        for item: ExtensionItem,
        catalogBaseURL: URL? = nil
    ) async throws -> StoreFetchResult<ExtensionDetails> {
        try await fetchDetails(forID: item.id, detailsPath: item.details, catalogBaseURL: catalogBaseURL)
    }

    public func fetchDetails(
        forID id: String,
        detailsPath: String?,
        catalogBaseURL: URL? = nil
    ) async throws -> StoreFetchResult<ExtensionDetails> {
        guard let rawPath = detailsPath?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPath.isEmpty else {
            throw ExtensionCatalogError.missingDetailsPath(id: id)
        }
        let base = catalogBaseURL ?? baseURL
        guard let resolved = URL(string: rawPath, relativeTo: base)?.absoluteURL,
              let scheme = resolved.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw ExtensionCatalogError.invalidDetailsPath(id: id, path: rawPath)
        }
        let cacheFile = detailsCacheFile(for: id)
        return try await fetchDocument(url: resolved, cacheFile: cacheFile, kind: .details(id: id)) { data in
            try Self.decodeDetails(data, id: id)
        }
    }

    public func cachedCatalog() -> StoreCatalog? {
        readCachedValue(at: catalogCacheFile(), decode: Self.decodeCatalog)?.value
    }

    public func cachedDetails(forID id: String) -> ExtensionDetails? {
        readCachedValue(at: detailsCacheFile(for: id)) { data in
            try Self.decodeDetails(data, id: id)
        }?.value
    }

    public func cachedDetails(for item: ExtensionItem) -> ExtensionDetails? {
        cachedDetails(forID: item.id)
    }

    public func clearCache() {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: catalogCacheFile())
        try? fileManager.removeItem(at: detailsCacheDirectory())
    }

    // MARK: - Fetching

    private enum CacheKind {
        case catalog
        case details(id: String)

        func invalidResponse(reason: String) -> ExtensionCatalogError {
            switch self {
            case .catalog:
                return .invalidCatalog(reason: reason)
            case .details(let id):
                return .invalidDetails(id: id, reason: reason)
            }
        }
    }

    private struct CacheEnvelope: Codable, Sendable {
        let etag: String?
        let body: Data
    }

    private struct CachedValue<Value> {
        let value: Value
        let etag: String?
    }

    private func fetchDocument<Value: Sendable>(
        url: URL,
        cacheFile: URL,
        kind: CacheKind,
        decode: (Data) throws -> Value
    ) async throws -> StoreFetchResult<Value> {
        let cached = readCachedValue(at: cacheFile, decode: decode)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let etag = cached?.etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        do {
            let (data, response) = try await session.data(for: request)
            if Task.isCancelled { throw CancellationError() }
            guard let http = response as? HTTPURLResponse else {
                throw kind.invalidResponse(reason: "Response was not HTTP.")
            }

            switch http.statusCode {
            case 304:
                guard let cached else {
                    throw ExtensionCatalogError.cacheUnavailable(
                        reason: "Server returned 304 Not Modified but no valid cached document is available."
                    )
                }
                return StoreFetchResult(
                    value: cached.value,
                    source: .cache,
                    etag: Self.etag(from: http) ?? cached.etag
                )

            case 200...299:
                let value: Value
                do {
                    value = try decode(data)
                } catch let error as ExtensionCatalogError {
                    throw error
                } catch {
                    throw kind.invalidResponse(reason: Self.describe(error))
                }
                let etag = Self.etag(from: http)
                do {
                    let envelope = CacheEnvelope(etag: etag, body: data)
                    try writeEnvelope(envelope, to: cacheFile)
                } catch {
                    Log.extensions.warning("Failed to persist extension store cache: \(error.localizedDescription)")
                }
                return StoreFetchResult(value: value, source: .network, etag: etag)

            default:
                throw ExtensionCatalogError.httpStatus(code: http.statusCode, url: url)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as ExtensionCatalogError {
            if let cached {
                return StoreFetchResult(value: cached.value, source: .staleCache, etag: cached.etag)
            }
            throw error
        } catch {
            if let cached {
                return StoreFetchResult(value: cached.value, source: .staleCache, etag: cached.etag)
            }
            throw ExtensionCatalogError.networkFailure(url: url, reason: error.localizedDescription)
        }
    }

    // MARK: - Decoding

    private static func decodeCatalog(_ data: Data) throws -> StoreCatalog {
        do {
            let catalog = try JSONDecoder().decode(StoreCatalog.self, from: data)
            guard !catalog.extensions.isEmpty else {
                throw ExtensionCatalogError.emptyCatalog
            }
            return catalog
        } catch let error as ExtensionCatalogError {
            throw error
        } catch {
            throw ExtensionCatalogError.invalidCatalog(reason: describe(error))
        }
    }

    private static func decodeDetails(_ data: Data, id: String) throws -> ExtensionDetails {
        do {
            return try JSONDecoder().decode(ExtensionDetails.self, from: data)
        } catch let error as ExtensionCatalogError {
            throw error
        } catch {
            throw ExtensionCatalogError.invalidDetails(id: id, reason: describe(error))
        }
    }

    private static func describe(_ error: Error) -> String {
        guard let decodingError = error as? DecodingError else {
            return error.localizedDescription
        }
        switch decodingError {
        case .keyNotFound(let key, let context):
            return "Missing key '\(key.stringValue)' at \(codingPath(context.codingPath))."
        case .typeMismatch(_, let context):
            return "Type mismatch at \(codingPath(context.codingPath)): \(context.debugDescription)"
        case .valueNotFound(_, let context):
            return "Missing value at \(codingPath(context.codingPath)): \(context.debugDescription)"
        case .dataCorrupted(let context):
            return "Corrupted data at \(codingPath(context.codingPath)): \(context.debugDescription)"
        @unknown default:
            return error.localizedDescription
        }
    }

    private static func codingPath(_ path: [CodingKey]) -> String {
        guard !path.isEmpty else { return "<root>" }
        return path.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
    }

    // MARK: - Disk cache

    private func catalogCacheFile() -> URL {
        cacheDirectory.appendingPathComponent(Self.catalogCacheFileName, isDirectory: false)
    }

    private func detailsCacheDirectory() -> URL {
        cacheDirectory.appendingPathComponent(Self.detailsCacheDirectoryName, isDirectory: true)
    }

    private func detailsCacheFile(for id: String) -> URL {
        detailsCacheDirectory()
            .appendingPathComponent("\(Self.safeCacheFileName(for: id)).json", isDirectory: false)
    }

    private func readCachedValue<Value>(
        at url: URL,
        decode: (Data) throws -> Value
    ) -> CachedValue<Value>? {
        guard let raw = try? Data(contentsOf: url),
              let envelope = try? JSONDecoder().decode(CacheEnvelope.self, from: raw),
              let value = try? decode(envelope.body) else {
            return nil
        }
        return CachedValue(value: value, etag: envelope.etag)
    }

    private func writeEnvelope(_ envelope: CacheEnvelope, to url: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(envelope)
        try data.write(to: url, options: .atomic)
    }

    private static func etag(from response: HTTPURLResponse) -> String? {
        guard let raw = response.value(forHTTPHeaderField: "ETag")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private static func safeCacheFileName(for id: String) -> String {
        let lowercased = id.lowercased()
        guard !lowercased.isEmpty else { return "_empty" }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(lowercased.utf8.count)
        for byte in lowercased.utf8 {
            let isSafe = (byte >= 97 && byte <= 122) // a-z
                || (byte >= 48 && byte <= 57)       // 0-9
                || byte == 46                        // .
                || byte == 45                        // -
                || byte == 95                        // _
            if isSafe {
                bytes.append(byte)
            } else {
                bytes.append(contentsOf: String(format: "%%%02X", byte).utf8)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

extension ExtensionCatalogClient: ExtensionCatalogFetching {}
