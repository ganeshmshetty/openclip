// SystemRegionSelector.swift
// OpenClip
//
// Delegates interactive region selection to Apple's screencapture tool. The system process owns
// the crosshair, the non-activating overlay, the event grab, multi-display geometry, and Space
// behavior, so OpenClip never has to manipulate the cursor or take the mouse itself.
import AppKit
import CoreGraphics
import ImageIO

/// Runs `/usr/sbin/screencapture -i` and returns the selected image.
@MainActor
final class SystemRegionSelector {
    struct Selection {
        let image: CGImage
        /// AppKit screen coordinates of the pointer when the selection finished.
        let releasePoint: CGPoint
    }

    enum SelectionError: Error, Equatable {
        case systemFailed(status: Int32, message: String)
        case unreadableImage
    }

    private var launchGate: ProcessLaunchGate?

    /// Returns nil when the user cancels (the system tool exits zero without writing a file).
    func select() async throws -> Selection? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-capture-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-x", "-t", "png", url.path]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        let stderrReader = StderrPipeReader(fileHandle: errorPipe.fileHandleForReading)
        stderrReader.start()

        let gate = ProcessLaunchGate()
        self.launchGate = gate
        defer { self.launchGate = nil }

        let status: Int32
        do {
            status = try await Self.run(process, gate: gate)
        } catch {
            try? errorPipe.fileHandleForWriting.close()
            _ = await stderrReader.finish()
            throw error
        }
        let errorMessage = await stderrReader.finish()

        guard status == 0 else {
            throw SelectionError.systemFailed(status: status, message: errorMessage)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            guard errorMessage.isEmpty else {
                throw SelectionError.systemFailed(status: status, message: errorMessage)
            }
            return nil
        }
        guard let image = await Self.loadImageAsync(url) else {
            throw SelectionError.unreadableImage
        }
        return Selection(image: image, releasePoint: NSEvent.mouseLocation)
    }

    func cancel() {
        launchGate?.cancel()
        launchGate = nil
    }

    nonisolated static func run(_ process: Process, gate: ProcessLaunchGate) async throws -> Int32 {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let resumeGate = ResumeGate(continuation)
                process.terminationHandler = { finished in
                    resumeGate.resume(returning: finished.terminationStatus)
                }
                if Task.isCancelled {
                    gate.cancel()
                    process.terminationHandler = nil
                    resumeGate.resume(throwing: CancellationError())
                    return
                }
                do {
                    guard try gate.launch(process) else {
                        process.terminationHandler = nil
                        resumeGate.resume(throwing: CancellationError())
                        return
                    }
                } catch {
                    process.terminationHandler = nil
                    resumeGate.resume(throwing: error)
                }
            }
        } onCancel: {
            gate.cancel()
        }
    }

    private nonisolated static func loadImageAsync(_ url: URL) async -> CGImage? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: loadImage(url))
            }
        }
    }

    /// `CGImageSourceCreateImageAtIndex` may decode lazily from the file. Copy the pixels into an
    /// owned bitmap so the temp file can be removed as soon as the selection returns.
    nonisolated static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        guard let context = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}

extension SystemRegionSelector.SelectionError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .systemFailed(let status, let message):
            return message.isEmpty ? "screencapture exited with status \(status)" : message
        case .unreadableImage:
            return "The selected image could not be read"
        }
    }
}

/// The process termination handler runs on a background queue; resume exactly once.
private final class ResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int32, Error>?

    init(_ continuation: CheckedContinuation<Int32, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: Int32) {
        let continuation = takeContinuation()
        continuation?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        let continuation = takeContinuation()
        continuation?.resume(throwing: error)
    }

    private func takeContinuation() -> CheckedContinuation<Int32, Error>? {
        lock.withLock {
            let continuation = self.continuation
            self.continuation = nil
            return continuation
        }
    }
}

/// Serializes `process.run()` against task/explicit cancellation so a pre-launch cancel cannot
/// leave an orphaned child process.
final class ProcessLaunchGate: @unchecked Sendable {
    private enum State {
        case pending
        case launched(Process)
        case cancelled
    }

    private let lock = NSLock()
    private var state: State = .pending

    func launch(_ process: Process) throws -> Bool {
        try lock.withLock {
            guard case .pending = state else { return false }
            try process.run()
            state = .launched(process)
            return true
        }
    }

    func cancel() {
        let running: Process? = lock.withLock {
            switch state {
            case .pending:
                state = .cancelled
                return nil
            case .launched(let process):
                state = .cancelled
                return process
            case .cancelled:
                return nil
            }
        }
        running?.terminate()
    }
}

/// Accumulates stderr via `readabilityHandler` and drains on a background queue.
final class StderrPipeReader: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    private var buffer = Data()
    private let eofGroup = DispatchGroup()
    private var isFinished = false

    init(fileHandle: FileHandle) {
        self.handle = fileHandle
    }

    func start() {
        eofGroup.enter()
        handle.readabilityHandler = { [weak self] fh in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard !self.isFinished else { return }
            let chunk = fh.availableData
            if chunk.isEmpty {
                self.isFinished = true
                self.handle.readabilityHandler = nil
                self.eofGroup.leave()
            } else {
                self.buffer.append(chunk)
            }
        }
    }

    func finish(grace: TimeInterval = 2.0) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                _ = self.eofGroup.wait(timeout: .now() + grace)
                let data: Data = self.lock.withLock {
                    if !self.isFinished {
                        self.isFinished = true
                        self.handle.readabilityHandler = nil
                        self.eofGroup.leave()
                        let tail = self.handle.availableData
                        if !tail.isEmpty {
                            self.buffer.append(tail)
                        }
                    }
                    try? self.handle.close()
                    return self.buffer
                }
                let text = String(decoding: data, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: text)
            }
        }
    }
}
