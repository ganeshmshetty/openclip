// ElectronAccessibilityEnabler.swift
// OpenSelection
//
// Requests web-content AX trees once per process: AXManualAccessibility for Electron and
// AXEnhancedUserInterface for Chromium browsers.
internal import AppKit
internal import ApplicationServices
internal import Foundation
internal import OpenSelectionCore

@MainActor
internal final class ElectronAccessibilityEnabler {
    enum ActivationTarget: String, Sendable, Equatable {
        case manual = "AXManualAccessibility"
        case enhanced = "AXEnhancedUserInterface"
    }

    typealias TargetResolver = @Sendable (URL?) -> ActivationTarget?
    typealias Setter = @Sendable (pid_t, ActivationTarget) -> AXError

    private struct CachedTarget {
        let target: ActivationTarget?
    }

    private let targetResolver: TargetResolver
    private let setter: Setter
    private let diagnostics: (any DiagnosticSink)?
    private var decided: Set<String> = []
    private var targetCache: [URL?: CachedTarget] = [:]

    init(
        axTimeout: TimeInterval = InternalConfiguration.default.axReadTimeout,
        diagnostics: (any DiagnosticSink)? = nil,
        targetResolver: @escaping TargetResolver = {
            ElectronAccessibilityEnabler.activationTarget(bundleURL: $0)
        },
        setter: Setter? = nil
    ) {
        self.diagnostics = diagnostics
        self.targetResolver = targetResolver
        self.setter = setter ?? { pid, target in
            ElectronAccessibilityEnabler.setAccessibility(pid: pid, attribute: target.rawValue, timeout: axTimeout)
        }
    }

    func enableIfNeeded(for app: NSRunningApplication?) {
        guard let app, app.processIdentifier > 0,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let key = Self.key(for: app)
        guard decided.insert(key).inserted else { return }
        let pid = app.processIdentifier
        let bundleURL = app.bundleURL
        let browserBundleID = app.bundleIdentifier
        let cached = targetCache[bundleURL]
        let targetResolver = self.targetResolver
        let setter = self.setter
        let diagnostics = self.diagnostics
        Task.detached(priority: .utility) { [weak self] in
            let target: ActivationTarget?
            if let cached {
                target = cached.target
            } else {
                target = targetResolver(bundleURL)
                await self?.cacheTarget(target, for: bundleURL)
            }
            guard let target else { return }
            let error = setter(pid, target)
            SelectionTrace.emit(
                to: diagnostics,
                .debug,
                .ax,
                "accessibility opt-in set",
                fields: [
                    "bundleID": browserBundleID.map(FieldValue.privateToken) ?? .sentinel(.unknown),
                    "attribute": .privateToken(target.rawValue),
                    "result": .int(Int64(error.rawValue))
                ]
            )
            guard error != .success else { return }
            guard error != .attributeUnsupported, error != .notImplemented else { return }
            await self?.forget(key)
        }
    }

    private func cacheTarget(_ target: ActivationTarget?, for bundleURL: URL?) {
        targetCache[bundleURL] = CachedTarget(target: target)
    }

    private func forget(_ key: String) {
        decided.remove(key)
    }

    private static func key(for app: NSRunningApplication) -> String {
        "\(app.processIdentifier)-\(app.launchDate?.timeIntervalSince1970 ?? 0)"
    }

    nonisolated static func activationTarget(bundleURL: URL?) -> ActivationTarget? {
        guard let bundleURL else { return nil }
        switch RuntimeClassifier.family(forBundleURL: bundleURL) {
        case .electron: return .manual
        case .chromium: return .enhanced
        default: return nil
        }
    }

    nonisolated static func setAccessibility(
        pid: pid_t,
        attribute: String,
        timeout: TimeInterval = InternalConfiguration.default.axReadTimeout
    ) -> AXError {
        let element = AXUIElementCreateApplication(pid)
        AXDeadlineRunner.applyTimeout(to: element, timeout: timeout)
        return AXUIElementSetAttributeValue(element, attribute as CFString, kCFBooleanTrue)
    }
}
