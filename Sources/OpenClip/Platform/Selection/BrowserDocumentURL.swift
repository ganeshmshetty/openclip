// BrowserDocumentURL.swift
// OpenClip
//
// Reads the page URL of the frontmost browser window through Accessibility.
import AppKit
import ApplicationServices
import Core
import Foundation
import OpenSelectionCore
import os

internal final class BrowserDocumentURL: Sendable {
    static let shared = BrowserDocumentURL()

    private static let cacheLifetime: TimeInterval = 1
    private let cache = OSAllocatedUnfairLock<[pid_t: (url: URL?, at: Date)]>(initialState: [:])
    private let runner: BoundedAXRunner
    private let timeout: TimeInterval
    private let maxConcurrent: Int

    init(timeout: TimeInterval = 0.5, maxConcurrent: Int = 4) {
        self.timeout = timeout
        self.maxConcurrent = maxConcurrent
        self.runner = BoundedAXRunner(label: "com.openclip.ax-browser-url", maxConcurrent: maxConcurrent)
    }

    func focusedDocumentURL(
        for app: NSRunningApplication,
        now: Date = Date(),
        timeout: TimeInterval? = nil,
        maxConcurrent: Int? = nil,
        ignoreCache: Bool = false,
        read: (@Sendable (NSRunningApplication) -> URL?)? = nil
    ) async -> URL? {
        let pid = app.processIdentifier
        if !ignoreCache,
           let entry = cache.withLock({ $0[pid] }),
           now.timeIntervalSince(entry.at) < Self.cacheLifetime {
            return entry.url
        }
        guard pid > 0, !Task.isCancelled else { return nil }
        let bundleID = app.bundleIdentifier
        guard BrowserClassifier.isBrowser(bundleIdentifier: bundleID) else {
            cache.withLock { $0[pid] = (nil, now) }
            return nil
        }

        let resolvedTimeout = timeout ?? self.timeout
        let resolvedMaxConcurrent = maxConcurrent ?? self.maxConcurrent
        let appBox = AppBox(app: app)
        let url: URL? = await runner.run(
            timeout: resolvedTimeout,
            maxConcurrent: resolvedMaxConcurrent,
            fallback: nil,
            work: { deadline in
                if let read {
                    return read(appBox.app)
                }
                return Self.read(pid: pid, bundleID: bundleID, deadline: deadline)
            }
        )
        guard !Task.isCancelled else { return nil }
        cache.withLock { $0[pid] = (url, now) }
        return url
    }

    func cachedDocumentURL(for app: NSRunningApplication, now: Date = Date()) -> URL?? {
        guard BrowserClassifier.isBrowser(bundleIdentifier: app.bundleIdentifier) else {
            return .some(nil)
        }
        let pid = app.processIdentifier
        if let entry = cache.withLock({ $0[pid] }), now.timeIntervalSince(entry.at) < Self.cacheLifetime {
            return .some(entry.url)
        }
        return .none
    }

    func clearCache() {
        cache.withLock { $0.removeAll() }
    }

    private static func read(pid: pid_t, bundleID: String?, deadline: ContinuousClock.Instant) -> URL? {
        guard BrowserClassifier.isBrowser(bundleIdentifier: bundleID), AXIsProcessTrusted() else { return nil }
        let application = AXUIElementCreateApplication(pid)
        guard let window = BoundedAXRunner.elementAttribute(
            kAXFocusedWindowAttribute,
            of: application,
            deadline: deadline
        ) else { return nil }
        guard let document = BoundedAXRunner.attribute(
            kAXDocumentAttribute,
            of: window,
            deadline: deadline
        ) as? String,
              let url = URL(string: document), url.scheme != nil else { return nil }
        return url
    }
}

private struct AppBox: @unchecked Sendable {
    let app: NSRunningApplication
}
