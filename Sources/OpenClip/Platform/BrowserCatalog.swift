// BrowserCatalog.swift
// OpenClip
//
// Discovers installed web browsers and macOS link routers capable of opening http(s) URLs.
import AppKit
import Core
import Foundation
import UniformTypeIdentifiers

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

public struct BrowserCatalogSnapshot: Sendable, Equatable {
    public let browsers: [InstalledBrowser]
    public let systemDefaultName: String?

    public init(browsers: [InstalledBrowser], systemDefaultName: String?) {
        self.browsers = browsers
        self.systemDefaultName = systemDefaultName
    }
}

@MainActor
public enum BrowserCatalog {
    /// Link-router utilities that may register http(s) without public.html when not currently system default.
    private static let knownRouterBundleIDs: Set<String> = [
        "com.sindresorhus.Velja",
        "net.kassien.Finicky",
        "com.choosyosx.Choosy",
        "com.browserosaurus"
    ]

    public static func discover(workspace: NSWorkspace = .shared) -> BrowserCatalogSnapshot {
        guard let httpsURL = URL(string: "https://") else {
            return BrowserCatalogSnapshot(browsers: [], systemDefaultName: nil)
        }

        let httpsApps = workspace.urlsForApplications(toOpen: httpsURL)
        let htmlApps = Set(workspace.urlsForApplications(toOpen: .html))
        let defaultAppURL = workspace.urlForApplication(toOpen: httpsURL)
        let selfBundleID = Bundle.main.bundleIdentifier

        var candidates = httpsApps
        if let defaultAppURL, !candidates.contains(defaultAppURL) {
            candidates.append(defaultAppURL)
        }

        var seenBundleIDs = Set<String>()
        var browsers: [InstalledBrowser] = []

        for candidateURL in candidates {
            guard let bundle = Bundle(url: candidateURL),
                  let bundleID = bundle.bundleIdentifier,
                  bundleID != selfBundleID,
                  seenBundleIDs.insert(bundleID).inserted else {
                continue
            }

            let isEligible = htmlApps.contains(candidateURL)
                || candidateURL == defaultAppURL
                || BrowserDetector.isBrowser(bundleIdentifier: bundleID)
                || isKnownLinkRouter(bundleID)
            guard isEligible else { continue }

            let canonicalURL = workspace.urlForApplication(withBundleIdentifier: bundleID) ?? candidateURL
            let name = displayName(for: canonicalURL)
            browsers.append(InstalledBrowser(bundleIdentifier: bundleID, name: name, appURL: canonicalURL))
        }

        browsers.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let systemDefaultName = defaultAppURL.map(displayName(for:))
        return BrowserCatalogSnapshot(browsers: browsers, systemDefaultName: systemDefaultName)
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

    static func isKnownLinkRouter(_ bundleIdentifier: String) -> Bool {
        knownRouterBundleIDs.contains(bundleIdentifier)
            || bundleIdentifier.hasPrefix("app.openin.")
    }

    private static func displayName(for appURL: URL) -> String {
        if let bundle = Bundle(url: appURL) {
            if let displayName = bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String, !displayName.isEmpty {
                return displayName
            }
            if let displayName = bundle.infoDictionary?["CFBundleDisplayName"] as? String, !displayName.isEmpty {
                return displayName
            }
            if let name = bundle.infoDictionary?["CFBundleName"] as? String, !name.isEmpty {
                return name
            }
        }
        return appURL.deletingPathExtension().lastPathComponent
    }
}
