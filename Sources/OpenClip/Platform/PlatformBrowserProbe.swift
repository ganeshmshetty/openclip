// PlatformBrowserProbe.swift
// OpenClip
//
// Supplies Launch Services browser capabilities to OpenSelectionCore's pure classifier.
import AppKit
import Foundation
import OpenSelectionCore
import UniformTypeIdentifiers
import os

enum PlatformBrowserProbe {
    private static let capabilityCache = OSAllocatedUnfairLock<BrowserCapabilities?>(initialState: nil)

    static func install() {
        invalidateCapabilities()
        BrowserClassifier.installProbe(probe(bundleIdentifier:))
    }

    static func invalidateCapabilities() {
        capabilityCache.withLock { $0 = nil }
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
