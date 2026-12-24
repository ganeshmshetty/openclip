// BrowserCatalog.swift
// OpenClip
//
// Discovers installed web browsers and macOS link routers from PlatformBrowserProbe's snapshot.
import AppKit
import Foundation
import OpenSelectionCore

public struct InstalledBrowser: Identifiable, Sendable, Equatable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public let name: String
    public let appURL: URL

    public init(bundleIdentifier: String, name: String, appURL: URL) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.appURL = appURL
    }
}

@MainActor
public enum BrowserCatalog {
    public static func discover(
        refresh: Bool = true,
        selfBundleID: String? = Bundle.main.bundleIdentifier
    ) -> [InstalledBrowser] {
        let snapshot = PlatformBrowserProbe.snapshot(refresh: refresh)
        let defaultAppURL = snapshot.defaultHTTPSHandlerURL

        var candidates = snapshot.httpsHandlerURLs
        if let defaultAppURL, !candidates.contains(defaultAppURL) {
            candidates.append(defaultAppURL)
        }

        var seenBundleIDs = Set<String>()
        var browsers: [InstalledBrowser] = []

        for candidateURL in candidates {
            guard let bundleID = PlatformBrowserProbe.bundleIdentifier(for: candidateURL),
                  bundleID != selfBundleID,
                  seenBundleIDs.insert(bundleID).inserted else {
                continue
            }

            let isEligible = snapshot.capabilities.htmlViewerBundleIDs.contains(bundleID.lowercased())
                || candidateURL == defaultAppURL
                || BrowserClassifier.isBrowser(bundleIdentifier: bundleID)
                || BrowserClassifier.isLinkRouter(bundleIdentifier: bundleID)
            guard isEligible else { continue }

            let canonicalURL = PlatformBrowserProbe.applicationURL(forBundleIdentifier: bundleID) ?? candidateURL
            let name = PlatformBrowserProbe.displayName(for: canonicalURL)
            browsers.append(InstalledBrowser(bundleIdentifier: bundleID, name: name, appURL: canonicalURL))
        }

        browsers.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return browsers
    }

    public static func menuIcon(for appURL: URL, size: CGFloat = 16) -> NSImage {
        let source = NSWorkspace.shared.icon(forFile: appURL.path)
        let targetSize = NSSize(width: size, height: size)
        let resized = NSImage(size: targetSize)
        resized.lockFocus()
        source.draw(
            in: NSRect(origin: .zero, size: targetSize),
            from: NSRect(origin: .zero, size: source.size),
            operation: .copy,
            fraction: 1.0
        )
        resized.unlockFocus()
        return resized
    }
}
