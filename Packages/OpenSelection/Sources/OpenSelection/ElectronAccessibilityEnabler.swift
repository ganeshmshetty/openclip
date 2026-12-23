// ElectronAccessibilityEnabler.swift
// OpenSelection
//
// Requests Electron web-content AX trees once per process via AXManualAccessibility.
internal import AppKit
internal import ApplicationServices
internal import Foundation
internal import OpenSelectionCore

@MainActor
internal final class ElectronAccessibilityEnabler {
    typealias Setter = @Sendable (pid_t) -> AXError

    nonisolated static let attribute = "AXManualAccessibility"

    private let isElectron: @Sendable (URL?) -> Bool
    private let setter: Setter
    private let diagnostics: (any DiagnosticSink)?
    private var decided: Set<String> = []
    private var electronCache: [URL?: Bool] = [:]

    init(
        axTimeout: TimeInterval = InternalConfiguration.default.axReadTimeout,
        diagnostics: (any DiagnosticSink)? = nil,
        isElectron: @escaping @Sendable (URL?) -> Bool = {
            ElectronAccessibilityEnabler.isElectronApp(bundleURL: $0)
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
        guard decided.insert(key).inserted else { return }
        let pid = app.processIdentifier
        let bundleURL = app.bundleURL
        let bundleID = app.bundleIdentifier
        let cached = electronCache[bundleURL]
        let isElectron = self.isElectron
        let setter = self.setter
        let diagnostics = self.diagnostics
        Task.detached(priority: .utility) { [weak self] in
            let electron: Bool
            if let cached {
                electron = cached
            } else {
                electron = isElectron(bundleURL)
                await self?.cacheElectron(electron, for: bundleURL)
            }
            guard electron else { return }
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

    private func cacheElectron(_ electron: Bool, for bundleURL: URL?) {
        electronCache[bundleURL] = electron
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
        if fileManager.fileExists(atPath: resources.appendingPathComponent("app.asar").path)
            || fileManager.fileExists(atPath: resources.appendingPathComponent("app/package.json").path) {
            return true
        }
        return BrowserClassifier.engine(forBundleURL: bundleURL) == .chromium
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
