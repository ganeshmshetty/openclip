// RuntimeClassifier.swift
// OpenSelectionCore
//
// Classifies an application's UI runtime family from bundle structure (Info.plist and
// framework/resource layout), with legacy known-ID hints only when no bundle is resolvable.
public import Foundation
internal import os

public enum RuntimeFamily: String, Sendable, Codable, Equatable {
    case electron
    case chromium
    case gecko
    case qt
    case flutter
    case other
}

public enum RuntimeClassifier {
    public typealias BundleURLResolver = @Sendable (String) -> URL?

    /// Offline fallback for callers that have not installed a platform bundle resolver (tests,
    /// diagnostics). Installed apps are classified from their bundle structure first.
    private static let legacyElectronHints: [String] = [
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.vscodium",
        "com.visualstudio.code.oss",
        "com.cursor.*",
        "com.exafunction.windsurf",
        "com.codeium.windsurf",
        "cn.trae.app",
        "com.byteplus.trae",
        "md.obsidian",
        "notion.id",
        "com.tinyspeck.slackmacgap",
        "com.hnc.Discord*",
        "com.linear*",
        "com.figma.Desktop",
        "com.postmanlabs.mac",
        "com.github.GitHubClient",
        "org.whispersystems.signal-desktop",
        "com.mattermost.Mattermost",
        "com.todesktop.*",
        "net.whatsapp.WhatsApp*",
        "com.spotify.client",
        "com.microsoft.teams*",
        "com.insomnia.app",
        "com.tencent.xinWeChat*",
        "com.tencent.WeChat*",
        "com.openai.codex"
    ]

    private static let cache = OSAllocatedUnfairLock<[String: RuntimeFamily]>(initialState: [:])
    private static let resolverStorage = OSAllocatedUnfairLock<BundleURLResolver?>(initialState: nil)

    public static func installBundleResolver(_ resolver: @escaping BundleURLResolver) {
        resolverStorage.withLock { $0 = resolver }
        cache.withLock { $0.removeAll(keepingCapacity: true) }
    }

    public static func invalidateCache() {
        cache.withLock { $0.removeAll(keepingCapacity: true) }
    }

    public static func family(forBundleIdentifier bundleIdentifier: String?) -> RuntimeFamily {
        guard let bundleIdentifier = normalized(bundleIdentifier) else { return .other }
        let key = bundleIdentifier.lowercased()
        if let cached = cache.withLock({ $0[key] }) { return cached }
        let resolver = resolverStorage.withLock({ $0 })
        let bundleURL = resolver?(bundleIdentifier)
        let resolved: RuntimeFamily
        if let bundleURL {
            resolved = family(forBundleURL: bundleURL)
        } else {
            resolved = legacyHint(for: bundleIdentifier) ?? .other
        }
        cache.withLock { $0[key] = resolved }
        return resolved
    }

    public static func family(forBundleURL bundleURL: URL) -> RuntimeFamily {
        let fileManager = FileManager.default
        let contents = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let info = infoDictionary(for: bundleURL)
        if isElectron(contents: contents, info: info, fileManager: fileManager) {
            return .electron
        }
        switch BrowserClassifier.engine(forBundleURL: bundleURL) {
        case .chromium: return .chromium
        case .gecko: return .gecko
        case .webKit, .other: break
        }
        if hasQtFramework(in: contents, fileManager: fileManager) {
            return .qt
        }
        if isFlutter(bundleURL: bundleURL, contents: contents, fileManager: fileManager) {
            return .flutter
        }
        return .other
    }

    public static func isMultiProcess(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier = normalized(bundleIdentifier) else { return false }
        if BrowserClassifier.isBrowser(bundleIdentifier: bundleIdentifier) { return true }
        let family = family(forBundleIdentifier: bundleIdentifier)
        return family == .electron || family == .chromium
    }

    private static func isElectron(
        contents: URL,
        info: [String: Any]?,
        fileManager: FileManager
    ) -> Bool {
        if info?["ElectronAsarIntegrity"] != nil { return true }
        if fileManager.fileExists(
            atPath: contents.appendingPathComponent("Frameworks/Electron Framework.framework").path
        ) {
            return true
        }
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        if fileManager.fileExists(atPath: resources.appendingPathComponent("app.asar").path) {
            return true
        }
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(
            atPath: resources.appendingPathComponent("app").path,
            isDirectory: &isDirectory
        ), isDirectory.boolValue {
            return true
        }
        return false
    }

    private static func hasQtFramework(in contents: URL, fileManager: FileManager) -> Bool {
        let frameworks = contents.appendingPathComponent("Frameworks", isDirectory: true)
        guard let entries = try? fileManager.contentsOfDirectory(atPath: frameworks.path) else {
            return false
        }
        return entries.contains { $0.hasPrefix("Qt") && $0.hasSuffix(".framework") }
    }

    private static func isFlutter(bundleURL: URL, contents: URL, fileManager: FileManager) -> Bool {
        let frameworks = contents.appendingPathComponent("Frameworks", isDirectory: true)
        if fileManager.fileExists(atPath: frameworks.appendingPathComponent("FlutterMacOS.framework").path)
            || fileManager.fileExists(atPath: frameworks.appendingPathComponent("Flutter.framework").path) {
            return true
        }
        return fileManager.fileExists(
            atPath: contents.appendingPathComponent("Resources/flutter_assets").path
        )
    }

    private static func legacyHint(for bundleIdentifier: String) -> RuntimeFamily? {
        AppCatalog.matchesAny(legacyElectronHints, bundleID: bundleIdentifier) ? .electron : nil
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
        resolverStorage.withLock { $0 = nil }
    }
}
