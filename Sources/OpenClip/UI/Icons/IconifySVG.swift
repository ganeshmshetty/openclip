// IconifySVG.swift
// OpenClip
//
// Downloads, caches, and renders Iconify SVG icons as tintable template images.

import SwiftUI
import AppKit
import Core
import SDWebImage
import SDWebImageSVGCoder

// MARK: - Iconify SVG Renderer (Decodes SVG & sets template=true for pure white vector rendering)

struct IconifySVGView: View {
    let iconId: String

    private enum LoadState {
        case loading
        case loaded(NSImage)
        case failed
    }
    @State private var state: LoadState = .loading

    var body: some View {
        Group {
            switch state {
            case .loaded(let img):
                Image(nsImage: img)
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
            case .loading:
                Color.primary.opacity(0.1)
                    .overlay(ProgressView().controlSize(.mini))
            case .failed:
                // Never spin forever; the fetch is retried the next time the view appears.
                Image(systemName: "questionmark.square")
                    .resizable()
                    .scaledToFit()
                    .opacity(0.5)
            }
        }
        .task(id: iconId) {
            let box = await IconifySVGLoader.shared.image(for: iconId)
            guard !Task.isCancelled else { return }
            if let box {
                state = .loaded(box.image)
            } else {
                state = .failed
            }
        }
    }
}

// MARK: - Iconify SVG Loader

/// `NSImage` is not Sendable; the box is fully decoded before it crosses to the main actor.
struct IconImageBox: @unchecked Sendable {
    let image: NSImage
}

/// Loads Iconify SVGs with bounded concurrency, a per-request timeout, and retries with backoff.
/// Successes are cached for the session; failures only for `IconifyFetchPolicy.failureCooldown`.
actor IconifySVGLoader {
    static let shared = IconifySVGLoader()

    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let fetch: Fetch

    init(fetch: @escaping Fetch = { try await URLSession.shared.data(for: $0) }) {
        self.fetch = fetch
    }

    private enum Attempt {
        case loaded(IconImageBox)
        case retry
        case giveUp
    }

    private static let imageCacheLimit = 256
    private static let failureCacheLimit = 128

    private var images: [String: IconImageBox] = [:]
    private var imageOrder: [String] = []
    private var failures: [String: Date] = [:]
    private var failureOrder: [String] = []
    private var inFlight: [String: Task<IconImageBox?, Never>] = [:]
    private var activeRequests = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func storeImage(_ box: IconImageBox, for iconId: String) {
        if images[iconId] == nil {
            imageOrder.append(iconId)
        }
        images[iconId] = box
        while imageOrder.count > Self.imageCacheLimit {
            let oldest = imageOrder.removeFirst()
            images.removeValue(forKey: oldest)
        }
    }

    private func storeFailure(for iconId: String) {
        if failures[iconId] == nil {
            failureOrder.append(iconId)
        }
        failures[iconId] = Date()
        while failureOrder.count > Self.failureCacheLimit {
            let oldest = failureOrder.removeFirst()
            failures.removeValue(forKey: oldest)
        }
    }

    func image(for iconId: String) async -> IconImageBox? {
        if let cached = images[iconId] { return cached }
        if let failedAt = failures[iconId],
           IconifyFetchPolicy.isCoolingDown(failedAt: failedAt, now: Date()) {
            return nil
        }
        if let running = inFlight[iconId] { return await running.value }
        guard let url = IconifyFetchPolicy.svgURL(for: iconId) else { return nil }

        // Unstructured so a grid cell scrolling away does not cancel a fetch other cells may be awaiting.
        let task = Task { await self.load(iconId: iconId, url: url) }
        inFlight[iconId] = task
        let result = await task.value
        inFlight[iconId] = nil
        if let result {
            storeImage(result, for: iconId)
            failures.removeValue(forKey: iconId)
            failureOrder.removeAll { $0 == iconId }
        } else {
            storeFailure(for: iconId)
        }
        return result
    }

    private func load(iconId: String, url: URL) async -> IconImageBox? {
        for attempt in 0..<IconifyFetchPolicy.maxAttempts {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: IconifyFetchPolicy.backoffNanoseconds(beforeAttempt: attempt))
            }
            // The slot is held only for the request itself, never across a backoff sleep.
            await acquireSlot()
            let outcome = await fetchOnce(iconId: iconId, url: url)
            releaseSlot()
            switch outcome {
            case .loaded(let box):
                return box
            case .retry:
                continue
            case .giveUp:
                return nil
            }
        }
        Log.icons.debug("Giving up on icon '\(iconId, privacy: .public)' after repeated failures")
        return nil
    }

    private func fetchOnce(iconId: String, url: URL) async -> Attempt {
        let request = URLRequest(url: url, timeoutInterval: IconifyFetchPolicy.requestTimeout)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await fetch(request)
        } catch {
            Log.icons.debug("Failed to download icon '\(iconId, privacy: .public)': \(error.localizedDescription, privacy: .public)")
            return IconifyFetchPolicy.shouldRetry(urlErrorCode: (error as? URLError)?.code) ? .retry : .giveUp
        }
        if let http = response as? HTTPURLResponse {
            switch IconifyFetchPolicy.outcome(forStatusCode: http.statusCode) {
            case .success:
                break
            case .retry:
                return .retry
            case .giveUp:
                return .giveUp
            }
        }
        guard let decoded = SDImageSVGCoder.shared.decodedImage(with: data, options: nil) else {
            Log.icons.debug("Could not decode SVG for icon '\(iconId, privacy: .public)'")
            return .giveUp
        }
        // Template image: rendered as a tintable vector mask.
        decoded.isTemplate = true
        return .loaded(IconImageBox(image: decoded))
    }

    private func acquireSlot() async {
        if activeRequests < IconifyFetchPolicy.maxConcurrentRequests {
            activeRequests += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Hands a freed slot straight to the oldest waiter, so `activeRequests` stays at the cap while any wait.
    private func releaseSlot() {
        if waiters.isEmpty {
            activeRequests -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}
