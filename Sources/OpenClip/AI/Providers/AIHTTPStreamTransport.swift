// AIHTTPStreamTransport.swift
// OpenClip
//
// Shared HTTP status validation, capped error-body reading, SSE parsing, and OpenAI delta
// decoding used by CloudAPIProvider and LocalLLMProvider.
import Core
import Foundation

/// Injectable HTTP streaming transport for cloud and local LLM providers.
public struct AIHTTPStreamTransport: Sendable {
    public enum SSELine: Equatable, Sendable {
        case data(String)
        case done
    }

    public struct Response: Sendable {
        public let statusCode: Int
        public let isHTTP: Bool
        private let readErrorBodyClosure: @Sendable (Int) async throws -> Data
        private let lineStreamClosure: @Sendable () -> AsyncThrowingStream<String, Error>

        public init(
            statusCode: Int,
            isHTTP: Bool = true,
            readErrorBody: @escaping @Sendable (Int) async throws -> Data,
            lines: @escaping @Sendable () -> AsyncThrowingStream<String, Error>
        ) {
            self.statusCode = statusCode
            self.isHTTP = isHTTP
            self.readErrorBodyClosure = readErrorBody
            self.lineStreamClosure = lines
        }

        public init(statusCode: Int, body: String, isHTTP: Bool = true) {
            let bodyData = Data(body.utf8)
            let splitLines = body.split(separator: "\n", omittingEmptySubsequences: false).map { line in
                line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
            }
            self.init(
                statusCode: statusCode,
                isHTTP: isHTTP,
                readErrorBody: { limit in Data(bodyData.prefix(max(0, limit))) },
                lines: {
                    AsyncThrowingStream { continuation in
                        for line in splitLines {
                            continuation.yield(line)
                        }
                        continuation.finish()
                    }
                }
            )
        }

        public func readErrorBody(limit: Int = AIHTTPStreamTransport.maxErrorBodyBytes) async throws -> Data {
            try await readErrorBodyClosure(limit)
        }

        public func lines() -> AsyncThrowingStream<String, Error> {
            lineStreamClosure()
        }
    }

    private final class AsyncBytesBox: @unchecked Sendable {
        let bytes: URLSession.AsyncBytes

        init(_ bytes: URLSession.AsyncBytes) {
            self.bytes = bytes
        }
    }

    public static let maxErrorBodyBytes = 1024

    private let loader: @Sendable (URLRequest) async throws -> Response

    public init(_ loader: @escaping @Sendable (URLRequest) async throws -> Response) {
        self.loader = loader
    }

    public func open(_ request: URLRequest) async throws -> Response {
        try await loader(request)
    }

    public static let live = AIHTTPStreamTransport { request in
        let (asyncBytes, urlResponse) = try await URLSession.shared.bytes(for: request)
        guard let http = urlResponse as? HTTPURLResponse else {
            return Response(statusCode: 0, body: "", isHTTP: false)
        }
        let box = AsyncBytesBox(asyncBytes)
        return Response(
            statusCode: http.statusCode,
            isHTTP: true,
            readErrorBody: { limit in
                var errorBytes = Data()
                for try await byte in box.bytes {
                    errorBytes.append(byte)
                    if errorBytes.count >= limit { break }
                }
                return errorBytes
            },
            lines: {
                AsyncThrowingStream { continuation in
                    let task = Task {
                        do {
                            for try await line in box.bytes.lines {
                                try Task.checkCancellation()
                                continuation.yield(line)
                            }
                            AIRequestSupport.finishStream(continuation)
                        } catch {
                            continuation.finish(throwing: error)
                        }
                    }
                    continuation.onTermination = { _ in
                        task.cancel()
                    }
                }
            }
        )
    }

    static func validateHTTP200(_ response: Response, logContext: String) async throws {
        guard response.isHTTP else {
            throw AIError.invalidResponse
        }
        guard response.statusCode == 200 else {
            let errorBytes = try await response.readErrorBody(limit: maxErrorBodyBytes)
            let httpError = AIRequestSupport.httpErrorMessage(status: response.statusCode, data: errorBytes)
            Log.ai.error("\(logContext) failed: \(httpError.localizedDescription)")
            throw httpError
        }
    }

    public static func parseSSELine(_ line: String) -> SSELine? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return nil }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
        if payload == "[DONE]" { return .done }
        return .data(payload)
    }

    public static func readSSEPayloads<Lines: AsyncSequence>(
        _ lines: Lines,
        isolation: isolated (any Actor)? = #isolation,
        onPayload: (String) throws -> Void
    ) async throws where Lines.Element == String {
        for try await line in lines {
            try Task.checkCancellation()
            guard let event = parseSSELine(line) else { continue }
            switch event {
            case .done:
                return
            case .data(let payload):
                try onPayload(payload)
            }
        }
    }

    private struct OpenAIStreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
            }
            let delta: Delta?
        }
        let choices: [Choice]?
    }

    public static func decodeOpenAIDelta(from payload: String, decoder: JSONDecoder = JSONDecoder()) -> String? {
        guard let chunkData = payload.data(using: .utf8),
              let decoded = try? decoder.decode(OpenAIStreamChunk.self, from: chunkData),
              let content = decoded.choices?.first?.delta?.content,
              !content.isEmpty else {
            return nil
        }
        return content
    }

    public static func readOpenAICompatibleStream<Lines: AsyncSequence>(
        _ lines: Lines,
        isolation: isolated (any Actor)? = #isolation,
        yieldText: (String) -> Void
    ) async throws where Lines.Element == String {
        let decoder = JSONDecoder()
        try await readSSEPayloads(lines, isolation: isolation) { payload in
            if let content = decodeOpenAIDelta(from: payload, decoder: decoder) {
                yieldText(content)
            }
        }
    }

    public static func makeStream(
        _ body: @escaping @Sendable (AsyncThrowingStream<String, Error>.Continuation) async throws -> Void
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await body(continuation)
                    AIRequestSupport.finishStream(continuation)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}
