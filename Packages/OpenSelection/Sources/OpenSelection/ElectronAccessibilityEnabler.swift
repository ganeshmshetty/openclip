// ElectronAccessibilityEnabler.swift
// OpenSelection
//
// Requests Electron web-content AX trees once per process via AXManualAccessibility.
internal import AppKit
internal import ApplicationServices
internal import Foundation

@MainActor
internal final class ElectronAccessibilityEnabler {
    typealias Setter = @Sendable (pid_t) -> AXError

    nonisolated static let attribute = "AXManualAccessibility"

    private let isElectron: @MainActor (NSRunningApplication) -> Bool
    private let setter: Setter
    private let diagnostics: (any DiagnosticSink)?
    private var decided: Set<String> = []

    init(
        axTimeout: TimeInterval = InternalConfiguration.default.axReadTimeout,
        diagnostics: (any DiagnosticSink)? = nil,
        isElectron: @escaping @MainActor (NSRunningApplication) -> Bool = {
            ElectronAccessibilityEnabler.isElectronApp(bundleURL: $0.bundleURL)
        },
        setter: Setter? = nil
    ) {
        self.diagnostics = diagnostics
        self.isElectron = isElectron
        self.setter = setter ?? { pid in
            ElectronAccessibilityEnabler.setManualAccessibility(pid: pid, timeout: axTimeout)
        }
    }

    func enableIfNeeded(for app: NSRunningApplication?) {
        guard let app, app.processIdentifier > 0,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let key = Self.key(for: app)
        guard decided.insert(key).inserted, isElectron(app) else { return }
        let pid = app.processIdentifier
        let bundleID = app.bundleIdentifier
        let setter = self.setter
        let diagnostics = self.diagnostics
        Task.detached(priority: .utility) { [weak self] in
            let error = setter(pid)
            SelectionTrace.emit(
                to: diagnostics,
                .debug,
                .ax,
                "manual accessibility set",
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

    nonisolated static func setManualAccessibility(
        pid: pid_t,
        timeout: TimeInterval = InternalConfiguration.default.axReadTimeout
    ) -> AXError {
        let element = AXUIElementCreateApplication(pid)
        AXDeadlineRunner.applyTimeout(to: element, timeout: timeout)
        return AXUIElementSetAttributeValue(element, attribute as CFString, kCFBooleanTrue)
    }
}
