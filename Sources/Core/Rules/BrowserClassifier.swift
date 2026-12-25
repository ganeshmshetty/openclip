// BrowserClassifier.swift
// OpenClip
//
// Classifies installed applications as web browsers from Launch Services capabilities and
// bundle structure, with a small allowlist of known engines as a fast path.
import Foundation
import OpenSelectionCore
import os

public enum BrowserEngine: String, Sendable, Codable, Equatable {
    case webKit
    case chromium
    case gecko
    case other
}

public struct BrowserIdentity: Sendable, Equatable {
    public let bundleIdentifier: String
    public let engine: BrowserEngine

    public init(bundleIdentifier: String, engine: BrowserEngine) {
        self.bundleIdentifier = bundleIdentifier
        self.engine = engine
    }
}

public struct BrowserCapabilities: Sendable, Equatable {
    public let htmlViewerBundleIDs: Set<String>
    public let httpsHandlerBundleIDs: Set<String>

    public init(htmlViewerBundleIDs: Set<String>, httpsHandlerBundleIDs: Set<String>) {
        self.htmlViewerBundleIDs = Set(htmlViewerBundleIDs.map { $0.lowercased() })
        self.httpsHandlerBundleIDs = Set(httpsHandlerBundleIDs.map { $0.lowercased() })
    }
}

public struct BrowserProbeResult: Sendable, Equatable {
    public let bundleURL: URL
    public let capabilities: BrowserCapabilities

    public init(bundleURL: URL, capabilities: BrowserCapabilities) {
        self.bundleURL = bundleURL
        self.capabilities = capabilities
    }
}

public enum BrowserClassifier {
    private struct BundleMetadata: Sendable, Equatable {
        let declaresBrowsingWeb: Bool
        let supportsAppleScript: Bool
        let hasChromiumVersion: Bool
    }

    private struct CachedEntry: Sendable {
        var identity: BrowserIdentity??
        var metadata: BundleMetadata?
    }

    private static let safariPatterns: [String] = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.kagi.kagimacOS"
    ]

    private static let chromiumPatterns: [String] = [
        "com.google.Chrome.*",
        "org.chromium.*",
        "com.brave.Browser.*",
        "com.microsoft.edgemac.*",
        "com.pushplaylabs.sidekick",
        "com.vivaldi.Vivaldi.*",
        "com.operasoftware.Opera",
        "com.operasoftware.OperaNext",
        "com.operasoftware.OperaDeveloper",
        "com.operasoftware.OperaGX",
        "com.sigmaos.sigmaos.macos",
        "com.quark.desktop",
        "net.imput.helium",
        "ai.perplexity.comet",
        "com.openai.atlas",
        "org.ecosia.browser"
    ]

    private static let geckoPatterns: [String] = [
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly",
        "net.waterfox.waterfox",
        "org.waterfoxproject.waterfox",
        "org.mozilla.librewolf",
        "io.gitlab.librewolf-community.librewolf",
        "app.zen-browser.zen",
        "org.torproject.torbrowser",
        "net.mullvad.mullvadbrowser",
        "one.ablaze.floorp",
        "com.ghostery.dawn"
    ]

    private static let arcPatterns: [String] = [
        "company.thebrowser.*"
    ]

    private static let otherBrowserPatterns: [String] = [
        "com.duckduckgo.macos.browser",
        "net.imput.SigmaOS",
        "dk.kildahl.cra.*"
    ]

    /// Link-router utilities that can claim http(s) without hosting browser page content.
    public static let linkRouterPatterns: [String] = [
        "com.sindresorhus.Velja",
        "net.kassien.Finicky",
        "com.choosyosx.Choosy",
        "com.browserosaurus",
        "app.openin.*"
    ]

    /// Apps that can claim http(s) and HTML handling without hosting browser page content.
    private static let nonBrowserPatterns: [String] = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.*",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "co.zeit.hyper",
        "com.github.wez.wezterm",
        "com.raphaelamorim.rio",
        "com.waveterm.terminal",
        "com.carnationsoftware.macwise",
        "com.hegenberg.BetterTouchTool"
    ] + linkRouterPatterns

    private static let lowercasedLinkRouterPatterns = linkRouterPatterns.map { $0.lowercased() }
    private static let lowercasedNonBrowserPatterns = nonBrowserPatterns.map { $0.lowercased() }

    private static let cache = OSAllocatedUnfairLock<[String: CachedEntry]>(initialState: [:])
    private static let probeStorage = OSAllocatedUnfairLock<(@Sendable (String) -> BrowserProbeResult?)?>(initialState: nil)

    /// Installs the host's Launch Services probe. Core stays AppKit-free; the application supplies
    /// the platform capability check at startup.
    public static func installProbe(_ probe: @escaping @Sendable (String) -> BrowserProbeResult?) {
        probeStorage.withLock { $0 = probe }
        cache.withLock { $0.removeAll(keepingCapacity: true) }
    }

    /// Returns the browser identity for `bundleIdentifier`, or `nil` when the app is not a browser.
    public static func identity(forBundleIdentifier bundleIdentifier: String?) -> BrowserIdentity? {
        guard let bundleIdentifier = normalized(bundleIdentifier) else { return nil }
        if let engine = staticEngine(for: bundleIdentifier) {
            return BrowserIdentity(bundleIdentifier: bundleIdentifier, engine: engine)
        }
        let key = bundleIdentifier.lowercased()
        if let cached = cache.withLock({ $0[key]?.identity }) {
            return cached
        }
        guard let probe = probeStorage.withLock({ $0 }),
              let result = probe(bundleIdentifier) else {
            cache.withLock { storage in
                var entry = storage[key] ?? CachedEntry()
                entry.identity = .some(nil)
                storage[key] = entry
            }
            return nil
        }
        let metadata = bundleMetadata(for: result.bundleURL)
        let identity = classify(
            bundleIdentifier: bundleIdentifier,
            bundleURL: result.bundleURL,
            capabilities: result.capabilities,
            metadata: metadata
        )
        cache.withLock { storage in
            var entry = storage[key] ?? CachedEntry()
            entry.identity = .some(identity)
            entry.metadata = metadata
            storage[key] = entry
        }
        return identity
    }

    public static func isBrowser(bundleIdentifier: String?) -> Bool {
        identity(forBundleIdentifier: bundleIdentifier) != nil
    }

    public static func isLinkRouter(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier = normalized(bundleIdentifier)?.lowercased() else { return false }
        return matchesAny(lowercasedLinkRouterPatterns, bundleID: bundleIdentifier)
    }

    public static func supportsAppleScript(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier = normalized(bundleIdentifier) else { return false }
        let key = bundleIdentifier.lowercased()
        if let metadata = cache.withLock({ $0[key]?.metadata }) {
            return metadata.supportsAppleScript
        }
        guard let probe = probeStorage.withLock({ $0 }),
              let result = probe(bundleIdentifier) else {
            return false
        }
        let metadata = bundleMetadata(for: result.bundleURL)
        cache.withLock { storage in
            var entry = storage[key] ?? CachedEntry()
            entry.metadata = metadata
            if entry.identity == nil {
                if let engine = staticEngine(for: bundleIdentifier) {
                    entry.identity = .some(BrowserIdentity(bundleIdentifier: bundleIdentifier, engine: engine))
                } else {
                    entry.identity = .some(classify(
                        bundleIdentifier: bundleIdentifier,
                        bundleURL: result.bundleURL,
                        capabilities: result.capabilities,
                        metadata: metadata
                    ))
                }
            }
            storage[key] = entry
        }
        return metadata.supportsAppleScript
    }

    public static func advertisesAppleScript(in info: [String: Any]) -> Bool {
        if let enabled = info["NSAppleScriptEnabled"] as? Bool, enabled { return true }
        if let enabled = info["NSAppleScriptEnabled"] as? String,
           enabled.caseInsensitiveCompare("YES") == .orderedSame {
            return true
        }
        if let definition = info["OSAScriptingDefinition"] as? String,
           !definition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }

    public static func engine(forBundleIdentifier bundleIdentifier: String?) -> BrowserEngine? {
        guard let bundleIdentifier = normalized(bundleIdentifier) else { return nil }
        if let engine = staticEngine(for: bundleIdentifier) { return engine }
        return identity(forBundleIdentifier: bundleIdentifier)?.engine
    }

    /// Narrow WebKit-family check used to preserve Safari/Orion's AX-first selection behavior.
    public static func isWebKitBrowser(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier = normalized(bundleIdentifier) else { return false }
        return matchesAny(safariPatterns, bundleID: bundleIdentifier)
    }

    /// Detects the browser engine from bundle layout. Firefox-family bundles ship `omni.ja` or
    /// `XUL`; Chromium-family bundles ship a framework with a 4-part version directory, while
    /// Electron bundles use `Versions/A`.
    public static func engine(forBundleURL bundleURL: URL) -> BrowserEngine {
        engine(forBundleURL: bundleURL, metadata: bundleMetadata(for: bundleURL))
    }

    /// Clears dynamic classification and cached bundle metadata.
    public static func invalidateCache() {
        cache.withLock { $0.removeAll(keepingCapacity: true) }
    }

    // MARK: - Classification

    static func classify(
        bundleIdentifier: String,
        bundleURL: URL,
        capabilities: BrowserCapabilities
    ) -> BrowserIdentity? {
        classify(
            bundleIdentifier: bundleIdentifier,
            bundleURL: bundleURL,
            capabilities: capabilities,
            metadata: bundleMetadata(for: bundleURL)
        )
    }

    private static func classify(
        bundleIdentifier: String,
        bundleURL: URL,
        capabilities: BrowserCapabilities,
        metadata: BundleMetadata
    ) -> BrowserIdentity? {
        let normalizedID = bundleIdentifier.lowercased()
        guard !matchesAny(lowercasedNonBrowserPatterns, bundleID: normalizedID) else { return nil }
        guard capabilities.httpsHandlerBundleIDs.contains(normalizedID) else { return nil }
        guard capabilities.htmlViewerBundleIDs.contains(normalizedID) || metadata.declaresBrowsingWeb else {
            return nil
        }
        return BrowserIdentity(
            bundleIdentifier: bundleIdentifier,
            engine: engine(forBundleURL: bundleURL, metadata: metadata)
        )
    }

    private static func matchesAny(_ patterns: [String], bundleID: String) -> Bool {
        patterns.contains { AppRules.matches(pattern: $0, bundleID: bundleID) }
    }

    private static func engine(forBundleURL bundleURL: URL, metadata: BundleMetadata) -> BrowserEngine {
        let contents = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: contents.appendingPathComponent("Resources/omni.ja").path)
            || fileManager.fileExists(atPath: contents.appendingPathComponent("MacOS/XUL").path) {
            return .gecko
        }
        if metadata.hasChromiumVersion {
            return .chromium
        }
        if hasChromiumFrameworkLayout(in: contents, fileManager: fileManager) {
            return .chromium
        }
        return .other
    }

    private static func hasChromiumFrameworkLayout(in contents: URL, fileManager: FileManager) -> Bool {
        let frameworks = contents.appendingPathComponent("Frameworks", isDirectory: true)
        guard let entries = try? fileManager.contentsOfDirectory(
            at: frameworks,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        for framework in entries where framework.pathExtension == "framework" {
            let versions = framework.appendingPathComponent("Versions", isDirectory: true)
            guard let versionNames = try? fileManager.contentsOfDirectory(atPath: versions.path) else {
                continue
            }
            if versionNames.contains(where: isFourPartVersion) {
                return true
            }
        }
        return false
    }

    private static func isFourPartVersion(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    private static func staticEngine(for bundleIdentifier: String) -> BrowserEngine? {
        if matchesAny(safariPatterns, bundleID: bundleIdentifier) { return .webKit }
        if matchesAny(chromiumPatterns, bundleID: bundleIdentifier) { return .chromium }
        if matchesAny(geckoPatterns, bundleID: bundleIdentifier) { return .gecko }
        if matchesAny(arcPatterns, bundleID: bundleIdentifier) { return .chromium }
        if matchesAny(otherBrowserPatterns, bundleID: bundleIdentifier) { return .other }
        return nil
    }

    private static func bundleMetadata(for bundleURL: URL) -> BundleMetadata {
        guard let info = infoDictionary(for: bundleURL) else {
            return BundleMetadata(declaresBrowsingWeb: false, supportsAppleScript: false, hasChromiumVersion: false)
        }
        let declaresBrowsingWeb = (info["NSUserActivityTypes"] as? [String])?
            .contains("NSUserActivityTypeBrowsingWeb") ?? false
        return BundleMetadata(
            declaresBrowsingWeb: declaresBrowsingWeb,
            supportsAppleScript: advertisesAppleScript(in: info),
            hasChromiumVersion: info["Chromium version"] is String
        )
    }

    private static func infoDictionary(for bundleURL: URL) -> [String: Any]? {
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL) else { return nil }
        return try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ) as? [String: Any]
    }

    private static func normalized(_ bundleIdentifier: String?) -> String? {
        guard let trimmed = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    // MARK: - Testing

    static func resetCacheForTesting() {
        cache.withLock { $0.removeAll(keepingCapacity: true) }
        probeStorage.withLock { $0 = nil }
    }

    static func setCachedIdentityForTesting(_ identity: BrowserIdentity?, for bundleIdentifier: String) {
        cache.withLock { storage in
            var entry = storage[bundleIdentifier.lowercased()] ?? CachedEntry()
            entry.identity = .some(identity)
            storage[bundleIdentifier.lowercased()] = entry
        }
    }

    static func removeCachedIdentityForTesting(_ bundleIdentifier: String) {
        _ = cache.withLock { $0.removeValue(forKey: bundleIdentifier.lowercased()) }
    }
}
