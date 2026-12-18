// BrowserDocumentURL.swift
// OpenSelection
//
// Reads the page URL of the frontmost browser window through Accessibility.
internal import AppKit
internal import ApplicationServices
internal import Foundation
internal import OpenSelectionCore
internal import os

internal final class BrowserDocumentURL: Sendable {
    private static let cacheLifetime: TimeInterval = 1
    private let cache = OSAllocatedUnfairLock<[pid_t: (url: URL?, at: Date)]>(initialState: [:])
    private let runner: AXDeadlineRunner
    private let timeout: TimeInterval
    private let maxConcurrent: Int

    init(
        timeout: TimeInterval = InternalConfiguration.default.axReadTimeout,
        maxConcurrent: Int = InternalConfiguration.default.axMaxConcurrentInspects
    ) {
        self.timeout = timeout
        self.maxConcurrent = maxConcurrent
        self.runner = AXDeadlineRunner(label: "com.openselection.ax-browser-url", maxConcurrent: maxConcurrent)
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
        guard AppRules.isBrowser(bundleID: bundleID) else {
            cache.withLock { $0[pid] = (nil, now) }
            return nil
        }

        let resolvedTimeout = timeout ?? self.timeout
        let resolvedMaxConcurrent = maxConcurrent ?? self.maxConcurrent
        let url: URL? = await runner.run(
            timeout: resolvedTimeout,
            maxConcurrent: resolvedMaxConcurrent,
            fallback: nil,
            work: { deadline in
                if let read {
                    return read(app)
                }
                return Self.read(pid: pid, bundleID: bundleID, deadline: deadline)
            }
        )
        guard !Task.isCancelled else { return nil }
        cache.withLock { $0[pid] = (url, now) }
        return url
    }

    func cachedDocumentURL(for app: NSRunningApplication, now: Date = Date()) -> URL?? {
        guard AppRules.isBrowser(bundleID: app.bundleIdentifier) else {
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
        guard AppRules.isBrowser(bundleID: bundleID), AXIsProcessTrusted() else { return nil }
        let application = AXUIElementCreateApplication(pid)
        guard let window = AXDeadlineRunner.elementAttribute(
            kAXFocusedWindowAttribute,
            of: application,
            deadline: deadline
        ) else { return nil }
        guard let document = AXDeadlineRunner.attribute(
            kAXDocumentAttribute,
            of: window,
            deadline: deadline
        ) as? String,
              let url = URL(string: document), url.scheme != nil else { return nil }
        return url
    }
}
