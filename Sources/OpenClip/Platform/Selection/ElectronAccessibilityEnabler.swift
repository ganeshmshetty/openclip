import AppKit
import ApplicationServices
import Core

/// Chrome requests basic accessibility on an application role read. Electron needs an explicit set.
@MainActor
internal final class ElectronAccessibilityEnabler {
    typealias AXOperation = @Sendable (pid_t) -> AXError

    static let shared = ElectronAccessibilityEnabler()
    nonisolated static let attribute = "AXManualAccessibility"

    private let isElectron: @MainActor (NSRunningApplication) -> Bool
    private let setter: AXOperation
    private let roleReader: AXOperation
    /// Keyed by pid and launch date so a recycled pid is not mistaken for an earlier process.
    private var decided: Set<String> = []

    init(
        isElectron: @escaping @MainActor (NSRunningApplication) -> Bool = { ElectronAccessibilityEnabler.isElectronApp(bundleURL: $0.bundleURL) },
        setter: @escaping AXOperation = ElectronAccessibilityEnabler.setManualAccessibility,
        roleReader: @escaping AXOperation = ElectronAccessibilityEnabler.readApplicationRole
    ) {
        self.isElectron = isElectron
        self.setter = setter
        self.roleReader = roleReader
    }

    /// Requests accessibility once per process and lets the next request retry a failed operation.
    @discardableResult
    func enableIfNeeded(for app: NSRunningApplication?) -> Task<Void, Never>? {
        guard let app, app.processIdentifier > 0,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let key = Self.key(for: app)
        guard decided.insert(key).inserted else { return nil }
        let pid = app.processIdentifier
        let bundleID = app.bundleIdentifier ?? "unknown"
        let isChrome = DefaultAppRules.matches(pattern: "com.google.Chrome.*", bundleID: bundleID)
            && BrowserDetector.isBrowser(bundleIdentifier: bundleID)
        guard isChrome || isElectron(app) else { return nil }
        let operation = isChrome ? roleReader : setter
        let action = isChrome ? "AXRole read" : "\(Self.attribute) set"
        return Task.detached(priority: .utility) { [weak self] in
            let error = operation(pid)
            Log.selection.debug("monitor: \(action, privacy: .public) for \(bundleID, privacy: .public) result=\(error.rawValue, privacy: .public)")
            guard error != .success else { return }
            await self?.forget(key)
        }
    }

    private func forget(_ key: String) {
        decided.remove(key)
    }

    private static func key(for app: NSRunningApplication) -> String {
        "\(app.processIdentifier)-\(app.launchDate?.timeIntervalSince1970 ?? 0)"
    }

    nonisolated static func isElectronApp(bundleURL: URL?) -> Bool {
        guard let bundleURL else { return false }
        let fileManager = FileManager.default
        let contents = bundleURL.appendingPathComponent("Contents")
        let framework = contents.appendingPathComponent("Frameworks/Electron Framework.framework")
        if fileManager.fileExists(atPath: framework.path) { return true }
        // Electron forks may rename the framework (the Codex app ships "Codex Framework.framework").
        // Every Electron build also keeps its app source under Resources, as an archive or a
        // directory; Chrome and native apps do not. Setting AXManualAccessibility on a false
        // positive is harmless — apps without the attribute ignore it.
        let resources = contents.appendingPathComponent("Resources")
        return fileManager.fileExists(atPath: resources.appendingPathComponent("app.asar").path)
            || fileManager.fileExists(atPath: resources.appendingPathComponent("app").path)
    }

    nonisolated static func readApplicationRole(pid: pid_t) -> AXError {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, Float(Constants.axReadTimeout))
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
    }

    nonisolated static func setManualAccessibility(pid: pid_t) -> AXError {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, Float(Constants.axReadTimeout))
        return AXUIElementSetAttributeValue(element, attribute as CFString, kCFBooleanTrue)
    }
}
