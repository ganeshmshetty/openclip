// BrowserDocumentURL.swift
// OpenClip
//
// Reads the page URL of the frontmost browser window through Accessibility. The focused window's
// AXDocument attribute is what Safari and the Chromium browsers expose for the active tab, so no
// Apple Events permission is needed on top of the Accessibility grant OpenClip already uses.
import AppKit
import ApplicationServices
import Core
import os

enum BrowserDocumentURL {
    /// One gesture can read the URL twice (hold, then mouse-up). A short cache keeps that to one AX
    /// round trip without leaving a stale page in place after a tab switch.
    private static let cacheLifetime: TimeInterval = 1
    private static let cache = OSAllocatedUnfairLock<[pid_t: (url: URL?, at: Date)]>(initialState: [:])
    private static let queue = DispatchQueue(
        label: "com.openclip.ax-browser-url",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static let inFlight = OSAllocatedUnfairLock(initialState: 0)

    static func focusedDocumentURL(
        for app: NSRunningApplication,
        now: Date = Date(),
        timeout: TimeInterval = SelectionConfiguration.default.axReadTimeout,
        ignoreCache: Bool = false,
        read: @escaping @Sendable (NSRunningApplication) -> URL? = { read($0) }
    ) async -> URL? {
        let pid = app.processIdentifier
        if !ignoreCache,
           let entry = cache.withLock({ $0[pid] }),
           now.timeIntervalSince(entry.at) < cacheLifetime {
            return entry.url
        }
        guard pid > 0, !Task.isCancelled else { return nil }
        guard BrowserDetector.isBrowser(bundleIdentifier: app.bundleIdentifier) else {
            cache.withLock { $0[pid] = (nil, now) }
            return nil
        }

        let acquired = inFlight.withLock { count in
            guard count < SelectionConfiguration.default.axMaxConcurrentInspects else { return false }
            count += 1
            return true
        }
        guard acquired else { return nil }

        let deadline = Date().addingTimeInterval(timeout)
        let url: URL? = await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (URL?) -> Void = { value in
                let won = resumed.withLock { settled in
                    guard !settled else { return false }
                    settled = true
                    return true
                }
                if won { continuation.resume(returning: value) }
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
                finish(nil)
            }
            queue.async {
                // Hold the permit until the worker exits so a hung browser cannot exhaust threads.
                defer { inFlight.withLock { $0 -= 1 } }
                let value = Date() < deadline ? read(app) : nil
                finish(Date() < deadline ? value : nil)
            }
        }
        guard !Task.isCancelled else { return nil }
        cache.withLock { $0[pid] = (url, now) }
        return url
    }

    /// Non-blocking cache peek for synchronous callers; `.none` means cache miss, `.some(url)` is a cached result.
    static func cachedDocumentURL(for app: NSRunningApplication, now: Date = Date()) -> URL?? {
        guard BrowserDetector.isBrowser(bundleIdentifier: app.bundleIdentifier) else {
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
    static func focusedDocumentURL(for app: NSRunningApplication, now: Date = Date()) -> URL? {
        let pid = app.processIdentifier
        if let entry = cache.withLock({ $0[pid] }), now.timeIntervalSince(entry.at) < cacheLifetime {
            return entry.url
        }
        Task.detached(priority: .userInitiated) {
            _ = await focusedDocumentURL(for: app, now: now)
        }
        return nil
    }

    static func clearCache() {
        cache.withLock { $0.removeAll() }
    }

    private static func read(_ app: NSRunningApplication) -> URL? {
        guard BrowserDetector.isBrowser(bundleIdentifier: app.bundleIdentifier),
              AXIsProcessTrusted() else { return nil }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, Float(SelectionConfiguration.default.axReadTimeout))
        guard let rawWindow = attribute(application, kAXFocusedWindowAttribute),
              CFGetTypeID(rawWindow) == AXUIElementGetTypeID() else { return nil }
        let window = rawWindow as! AXUIElement
        AXUIElementSetMessagingTimeout(window, Float(SelectionConfiguration.default.axReadTimeout))
        guard let document = attribute(window, kAXDocumentAttribute) as? String,
              let url = URL(string: document), url.scheme != nil else { return nil }
        return url
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
}
