// PlatformBrowserProbe.swift
// OpenClip
//
// Supplies Launch Services browser capabilities to OpenSelectionCore's pure classifier.
import AppKit
import Core
import Foundation
import OpenSelectionCore
import UniformTypeIdentifiers
import os

enum PlatformBrowserProbe {
    private final class ObserverToken: @unchecked Sendable {
        let value: NSObjectProtocol

        init(_ value: NSObjectProtocol) {
            self.value = value
        }
    }

    private static let capabilityCache = OSAllocatedUnfairLock<BrowserCapabilities?>(initialState: nil)
    private static let observer = OSAllocatedUnfairLock<ObserverToken?>(initialState: nil)

    static func install() {
        invalidateCapabilities()
        BrowserClassifier.installProbe(probe(bundleIdentifier:))
        RuntimeClassifier.installBundleResolver(resolveBundleURL(bundleIdentifier:))
        installObserverIfNeeded()
    }

    static func invalidateCapabilities() {
        capabilityCache.withLock { $0 = nil }
    }

    private static func installObserverIfNeeded() {
        let needsObserver = observer.withLock { token -> Bool in
            guard token == nil else { return false }
            return true
        }
        guard needsObserver else { return }
        let token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: nil
        ) { _ in
            invalidateCapabilities()
            BrowserClassifier.invalidateCache()
            RuntimeClassifier.invalidateCache()
            Task { @MainActor in
                RuleEngine.shared.invalidateResolutions()
            }
        }
        let wrapped = ObserverToken(token)
        observer.withLock { $0 = wrapped }
    }

    private static func resolveBundleURL(bundleIdentifier: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    private static func probe(bundleIdentifier: String) -> BrowserProbeResult? {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return nil
        }
        return BrowserProbeResult(bundleURL: appURL, capabilities: capabilities())
    }

    private static func capabilities() -> BrowserCapabilities {
        if let cached = capabilityCache.withLock({ $0 }) { return cached }
        let htmlViewers = LSCopyAllRoleHandlersForContentType(
            UTType.html.identifier as CFString,
            .viewer
        )?.takeRetainedValue() as? [String] ?? []
        let httpsURLs = NSWorkspace.shared.urlsForApplications(
            toOpen: URL(string: "https://example.com")!
        )
        let httpsHandlers = Set(httpsURLs.compactMap { Bundle(url: $0)?.bundleIdentifier })
        let snapshot = BrowserCapabilities(
            htmlViewerBundleIDs: Set(htmlViewers),
            httpsHandlerBundleIDs: httpsHandlers
        )
        capabilityCache.withLock { $0 = snapshot }
        return snapshot
    }
}
