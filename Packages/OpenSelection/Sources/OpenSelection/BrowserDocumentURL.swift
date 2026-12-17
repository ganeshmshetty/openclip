// BrowserDocumentURL.swift
// OpenSelection
//
// Reads the page URL of the frontmost browser window through Accessibility. The focused window's
// AXDocument attribute is what Safari and the Chromium browsers expose for the active tab, so no
// Apple Events permission is needed on top of the Accessibility grant OpenSelection already uses.
import AppKit
import ApplicationServices
import Foundation
import os

public enum BrowserDocumentURL: Sendable {
    /// One gesture can read the URL twice (hold, then mouse-up). A short cache keeps that to one AX
    /// round trip without leaving a stale page in place after a tab switch.
    private static let cacheLifetime: TimeInterval = 1
    private static let cache = OSAllocatedUnfairLock<[pid_t: (url: URL?, at: Date)]>(initialState: [:])
    private static let runner = AXDeadlineRunner(label: "com.openselection.ax-browser-url")

    public static func focusedDocumentURL(
        for app: NSRunningApplication,
        now: Date = Date(),
        timeout: TimeInterval = SelectionConfiguration.default.axReadTimeout,
        maxConcurrent: Int = SelectionConfiguration.default.axMaxConcurrentInspects,
        ignoreCache: Bool = false,
        read: (@Sendable (NSRunningApplication) -> URL?)? = nil
    ) async -> URL? {
        let pid = app.processIdentifier
        if !ignoreCache,
           let entry = cache.withLock({ $0[pid] }),
           now.timeIntervalSince(entry.at) < cacheLifetime {
            return entry.url
        }
        guard pid > 0, !Task.isCancelled else { return nil }
        let bundleID = app.bundleIdentifier
        guard AppMatching.isBrowser(bundleID) else {
            cache.withLock { $0[pid] = (nil, now) }
            return nil
        }

        let url: URL? = await runner.run(
            timeout: timeout,
            maxConcurrent: maxConcurrent,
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

    /// Non-blocking cache peek for synchronous callers; `.none` means cache miss, `.some(url)` is a cached result.
    public static func cachedDocumentURL(for app: NSRunningApplication, now: Date = Date()) -> URL?? {
        guard AppMatching.isBrowser(app.bundleIdentifier) else {
            return .some(nil)
        }
        let pid = app.processIdentifier
        if let entry = cache.withLock({ $0[pid] }), now.timeIntervalSince(entry.at) < cacheLifetime {
            return .some(entry.url)
        }
        return .none
    }

    /// Non-blocking cache lookup for synchronous AppKit callers (e.g. menu validation);
    /// triggers a background refresh on cache miss without performing AX IPC on the main actor.
    public static func focusedDocumentURL(for app: NSRunningApplication, now: Date = Date()) -> URL? {
        let pid = app.processIdentifier
        if let entry = cache.withLock({ $0[pid] }), now.timeIntervalSince(entry.at) < cacheLifetime {
            return entry.url
        }
        Task.detached(priority: .userInitiated) {
            _ = await focusedDocumentURL(for: app, now: now)
        }
        return nil
    }

    public static func clearCache() {
        cache.withLock { $0.removeAll() }
    }

    private static func read(pid: pid_t, bundleID: String?, deadline: Date) -> URL? {
        guard AppMatching.isBrowser(bundleID), AXIsProcessTrusted() else { return nil }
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
