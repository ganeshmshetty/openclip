// StoreCatalogTestSupport.swift
// OpenClipTests
//
// Fixture loading and a per-token URLProtocol stub for store catalog client tests.
import Foundation
@testable import Core

enum StoreCatalogFixtures {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Store", isDirectory: true)

    static func data(_ relativePath: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(relativePath))
    }

    static func catalogData() throws -> Data {
        try data("catalog.json")
    }

    static func catalog() throws -> StoreCatalog {
        try JSONDecoder().decode(StoreCatalog.self, from: catalogData())
    }

    static func detailsData(id: String) throws -> Data {
        try data("details/\(id.lowercased()).json")
    }

    static func details(id: String) throws -> ExtensionDetails {
        try JSONDecoder().decode(ExtensionDetails.self, from: detailsData(id: id))
    }
}

final class StoreCatalogLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }

    var current: Value {
        withLock { $0 }
    }
}

final class StoreCatalogURLProtocol: URLProtocol {
    struct StubResponse: Sendable {
        var statusCode: Int
        var headers: [String: String]
        var body: Data

        init(statusCode: Int = 200, headers: [String: String] = [:], body: Data = Data()) {
            self.statusCode = statusCode
            self.headers = headers
            self.body = body
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> StubResponse

    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    nonisolated(unsafe) private static var recordedRequests: [String: [URLRequest]] = [:]
    private static let lock = NSLock()
    static let tokenHeader = "X-Store-Test-Token"

    static func register(_ handler: @escaping Handler) -> String {
        let token = UUID().uuidString
        lock.lock()
        handlers[token] = handler
        recordedRequests[token] = []
        lock.unlock()
        return token
    }

    static func setHandler(_ token: String, _ handler: @escaping Handler) {
        lock.lock()
        handlers[token] = handler
        lock.unlock()
    }

    static func unregister(_ token: String) {
        lock.lock()
        handlers.removeValue(forKey: token)
        recordedRequests.removeValue(forKey: token)
        lock.unlock()
    }

    static func requests(for token: String) -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests[token] ?? []
    }

    static func makeSession(token: String) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StoreCatalogURLProtocol.self]
        configuration.httpAdditionalHeaders = [tokenHeader: token]
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let token = request.value(forHTTPHeaderField: Self.tokenHeader) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let handler: Handler? = {
            Self.lock.lock()
            defer { Self.lock.unlock() }
            Self.recordedRequests[token, default: []].append(request)
            return Self.handlers[token]
        }()
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        do {
            let stub = try handler(request)
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: stub.statusCode,
                      httpVersion: "HTTP/1.1",
                      headerFields: stub.headers
                  ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !stub.body.isEmpty {
                client?.urlProtocol(self, didLoad: stub.body)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
