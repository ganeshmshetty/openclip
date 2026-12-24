// SystemRegionSelector.swift
// OpenClip
//
// Delegates interactive region selection to Apple's screencapture tool. The system process owns
// the crosshair, the non-activating overlay, the event grab, multi-display geometry, and Space
// behavior, so OpenClip never has to manipulate the cursor or take the mouse itself.
import AppKit
import Core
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

    private var activeTask: Task<ShellProcessRunner.Output, Error>?

    /// Returns nil when the user cancels (the system tool exits zero without writing a file).
    func select() async throws -> Selection? {
        try Task.checkCancellation()

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-capture-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }

        let task = Task {
            try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
                executableURL: URL(fileURLWithPath: "/usr/sbin/screencapture"),
                arguments: ["-i", "-x", "-t", "png", url.path],
                environment: ProcessInfo.processInfo.environment,
                stdinText: nil,
                timeout: nil,
                throwsOnNonZeroExit: false
            ))
        }
        self.activeTask = task
        defer { self.activeTask = nil }

        let output = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        let errorMessage = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)

        guard output.terminationStatus == 0 else {
            throw SelectionError.systemFailed(status: output.terminationStatus, message: errorMessage)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            guard errorMessage.isEmpty else {
                throw SelectionError.systemFailed(status: output.terminationStatus, message: errorMessage)
            }
            return nil
        }
        guard let image = await Self.loadImageAsync(url) else {
            throw SelectionError.unreadableImage
        }
        return Selection(image: image, releasePoint: NSEvent.mouseLocation)
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
    }

    private nonisolated static func loadImageAsync(_ url: URL) async -> CGImage? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: loadImage(url))
            }
        }
    }

    /// Eagerly decodes the PNG into an owned `CGImage` so the temp file can be removed as soon as
    /// the selection returns, without a second full-size RGBA bitmap redraw.
    nonisolated static func loadImage(_ url: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(
                  source,
                  0,
                  [
                      kCGImageSourceShouldCache: true,
                      kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary
              ) else { return nil }
        return image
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
