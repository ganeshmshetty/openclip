// ElectronAccessibilityEnabler.swift
// OpenSelection
//
// Requests Chrome and Electron web-content AX trees once per process.
internal import AppKit
internal import ApplicationServices
internal import Foundation

/// Chrome requests basic accessibility on an application role read. Electron needs an explicit set.
@MainActor
internal final class ElectronAccessibilityEnabler {
    typealias AXOperation = @Sendable (pid_t) -> AXError

    nonisolated static let attribute = "AXManualAccessibility"
    private nonisolated static let chromeBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.dev",
        "com.google.Chrome.canary"
    ]

    private let isElectron: @MainActor (NSRunningApplication) -> Bool
    private let setter: AXOperation
    private let roleReader: AXOperation
    private let diagnostics: (any DiagnosticSink)?
    /// Keyed by pid and launch date so a recycled pid is not mistaken for an earlier process.
    private var decided: Set<String> = []

    init(
        axTimeout: TimeInterval = InternalConfiguration.default.axReadTimeout,
        diagnostics: (any DiagnosticSink)? = nil,
        isElectron: @escaping @MainActor (NSRunningApplication) -> Bool = {
            ElectronAccessibilityEnabler.isElectronApp(bundleURL: $0.bundleURL)
        },
        setter: AXOperation? = nil,
        roleReader: AXOperation? = nil
    ) {
        self.diagnostics = diagnostics
        self.isElectron = isElectron
        self.setter = setter ?? { pid in
            ElectronAccessibilityEnabler.setManualAccessibility(pid: pid, timeout: axTimeout)
        }
        self.roleReader = roleReader ?? { pid in
            ElectronAccessibilityEnabler.readApplicationRole(pid: pid, timeout: axTimeout)
        }
    }

    /// Requests accessibility once per process and lets the next request retry a failed operation.
    @discardableResult
    func enableIfNeeded(for app: NSRunningApplication?) -> Task<Void, Never>? {
        guard let app, app.processIdentifier > 0,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let key = Self.key(for: app)
        guard decided.insert(key).inserted else { return nil }
        let pid = app.processIdentifier
        let bundleID = app.bundleIdentifier
        let isChrome = Self.isChrome(bundleID: bundleID)
        guard isChrome || isElectron(app) else { return nil }
        let operation = isChrome ? roleReader : setter
        let action: LogMessage = isChrome ? "AXRole read" : "manual accessibility set"
        let diagnostics = self.diagnostics
        return Task.detached(priority: .utility) { [weak self] in
            let error = operation(pid)
            SelectionTrace.emit(
                to: diagnostics,
                .debug,
                .ax,
                action,
                fields: [
                    "bundleID": bundleID.map(FieldValue.privateToken) ?? .sentinel(.unknown),
                    "result": .int(Int64(error.rawValue))
                ]
            )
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

    nonisolated static func isChrome(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return chromeBundleIDs.contains(bundleID)
    }

    nonisolated static func isElectronApp(bundleURL: URL?) -> Bool {
        guard let bundleURL else { return false }
        let fileManager = FileManager.default
        let contents = bundleURL.appendingPathComponent("Contents")
        let framework = contents.appendingPathComponent("Frameworks/Electron Framework.framework")
        if fileManager.fileExists(atPath: framework.path) { return true }
        let resources = contents.appendingPathComponent("Resources")
        return fileManager.fileExists(atPath: resources.appendingPathComponent("app.asar").path)
            || fileManager.fileExists(atPath: resources.appendingPathComponent("app").path)
    }

    nonisolated static func readApplicationRole(
        pid: pid_t,
        timeout: TimeInterval = InternalConfiguration.default.axReadTimeout
    ) -> AXError {
        let element = AXUIElementCreateApplication(pid)
        AXDeadlineRunner.applyTimeout(to: element, timeout: timeout)
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
    }

    nonisolated static func setManualAccessibility(
        pid: pid_t,
        timeout: TimeInterval = InternalConfiguration.default.axReadTimeout
    ) -> AXError {
        let element = AXUIElementCreateApplication(pid)
        AXDeadlineRunner.applyTimeout(to: element, timeout: timeout)
        return AXUIElementSetAttributeValue(element, attribute as CFString, kCFBooleanTrue)
    }
}
